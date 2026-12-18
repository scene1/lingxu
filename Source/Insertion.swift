import Cocoa

enum Insertion {
    static func focused(_ pid:pid_t)->AXUIElement? {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.18)
        guard let raw=axValue(app,"AXFocusedUIElement"),CFGetTypeID(raw)==AXUIElementGetTypeID() else{return nil}
        let field=raw as! AXUIElement
        var owner:pid_t=0
        guard AXUIElementGetPid(field,&owner) == .success,owner==pid else{return nil}
        return field
    }

    enum Result {case inserted, fallback, uncertain}
    static func insert(_ text:String,field:AXUIElement)->Result {
        let role=axValue(field,"AXRole") as? String ?? ""
        guard ["AXTextField","AXTextArea","AXComboBox","AXSearchField"].contains(role),
              axValue(field,"AXSubrole") as? String != "AXSecureTextField" else{return .fallback}
        var writable:DarwinBoolean=false
        let attr=kAXSelectedTextAttribute as CFString
        guard AXUIElementIsAttributeSettable(field,attr,&writable) == .success,writable.boolValue else{return .fallback}
        // Replace only the selection, never assign the entire document value.
        let result=AXUIElementSetAttributeValue(field,attr,text as CFString)
        if result == .success {return .inserted}
        if result == .cannotComplete {return .uncertain}
        return .fallback
    }
}

// Keep only accessibility references and a numeric range. Never read a field's text.
struct InputAnchor {
    let pid:pid_t
    let field:AXUIElement
    let window:AXUIElement
    let range:CFRange?
    static func element(_ obj:AXUIElement,_ attribute:String)->AXUIElement? {
        guard let value=axValue(obj,attribute),CFGetTypeID(value)==AXUIElementGetTypeID() else{return nil}
        return (value as! AXUIElement)
    }
    static func selection(_ obj:AXUIElement)->CFRange? {
        guard let value=axValue(obj,"AXSelectedTextRange"),CFGetTypeID(value)==AXValueGetTypeID() else{return nil}
        var r=CFRange()
        return AXValueGetValue(value as! AXValue,.cfRange,&r) && r.location>=0 ? r:nil
    }
    static func originalCapture(_ pid:pid_t)->InputAnchor? {
        guard let field=Insertion.focused(pid),
              let window=element(field,"AXWindow") ?? element(AXUIElementCreateApplication(pid),"AXFocusedWindow"),
              axValue(field,"AXSubrole") as? String != "AXSecureTextField" else{return nil}
        let role=axValue(field,"AXRole") as? String ?? ""
        let range=selection(field)
        guard range != nil || ["AXTextField","AXTextArea","AXComboBox","AXSearchField","AXWebArea","AXDocument"].contains(role) else{return nil}
        return InputAnchor(pid:pid,field:field,window:window,range:range)
    }
    static func capture(_ pid:pid_t)->InputAnchor? {
        if let original=originalCapture(pid){return original}
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.18)
        let active=element(app,"AXFocusedWindow")
        func inspect(_ candidate:AXUIElement?)->InputAnchor? {
            guard var field=candidate else{return nil}
            for _ in 0..<4 {
                var owner:pid_t=0
                guard AXUIElementGetPid(field,&owner) == .success,owner==pid,
                      axValue(field,"AXSubrole") as? String != "AXSecureTextField" else{return nil}
                guard let child=element(field,"AXFocusedUIElement"),!CFEqual(child,field) else{break}
                field=child
            }
            var owner:pid_t=0
            guard AXUIElementGetPid(field,&owner) == .success,owner==pid,
                  axValue(field,"AXSubrole") as? String != "AXSecureTextField",
                  let window=element(field,"AXWindow") ?? active,
                  active.map({CFEqual($0,window)}) ?? true else{return nil}
            let role=axValue(field,"AXRole") as? String ?? ""
            let range=selection(field)
            let editable=axValue(field,"AXEditable") as? Bool == true
            let custom=["AXGroup","AXScrollArea","AXUnknown"].contains(role) &&
                (axValue(field,"AXFocused") as? Bool == true) && !CFEqual(window,field)
            guard range != nil || editable || custom || ["AXTextField","AXTextArea","AXComboBox","AXSearchField","AXWebArea","AXDocument"].contains(role) else{return nil}
            return InputAnchor(pid:pid,field:field,window:window,range:range)
        }
        if let result=inspect(Insertion.focused(pid)){return result}
        if let active,let result=inspect(element(active,"AXFocusedUIElement")){return result}
        let system=AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system,0.15)
        return inspect(element(system,"AXFocusedUIElement"))
    }
    static func prepare(_ app:NSRunningApplication)->InputAnchor? {
        let pid=app.processIdentifier
        if let result=capture(pid){return result}
        // Chromium exposes its accessibility tree on demand.
        let root=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.15)
        for name in ["AXManualAccessibility","AXEnhancedUserInterface"] {
            var writable:DarwinBoolean=false
            if AXUIElementIsAttributeSettable(root,name as CFString,&writable) == .success && writable.boolValue {
                _=AXUIElementSetAttributeValue(root,name as CFString,kCFBooleanTrue)
                break
            }
        }
        guard NSWorkspace.shared.frontmostApplication==app else{return nil}
        return capture(pid)
    }
    func matches()->Bool {
        guard let current=Self.capture(pid),CFEqual(field,current.field),CFEqual(window,current.window) else{return false}
        if let range {
            return current.range?.location==range.location && current.range?.length==range.length
        }
        return true
    }
    func restore(){
        guard let now=Insertion.focused(pid),!CFEqual(now,field) else{return}
        // Do not raise another app or change the selection inside any field.
        if let w=Self.element(field,"AXWindow"), CFEqual(w,window) {
            _ = AXUIElementPerformAction(window,kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(field,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        }
    }
}

// For editors that don't publish an accessible text element, remember only
// window identity. Never use this fallback after a precise anchor has changed.
struct PasteWindow {
    let pid:pid_t
    let number:CGWindowID?
    let focused:AXUIElement?
    static func capture(_ pid:pid_t)->Self? {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.15)
        if let field=Insertion.focused(pid),axValue(field,"AXSubrole") as? String == "AXSecureTextField" {return nil}
        let window=InputAnchor.element(app,"AXFocusedWindow")
        let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
        let id=list?.first(where:{row in
            guard row["kCGWindowOwnerPID"] as? Int32 == pid,row["kCGWindowLayer"] as? Int == 0,
                  let bounds=row["kCGWindowBounds"] as? NSDictionary,let rect=CGRect(dictionaryRepresentation:bounds) else{return false}
            return rect.width>30 && rect.height>20 && (row["kCGWindowAlpha"] as? Double ?? 1)>0
        })?["kCGWindowNumber"] as? CGWindowID
        guard id != nil || window != nil else{return nil}
        return Self(pid:pid,number:id,focused:window)
    }
    func matches()->Bool {
        guard let now=Self.capture(pid) else{return false}
        if let number,now.number != number {return false}
        if let focused {
            guard let next=now.focused,CFEqual(focused,next) else{return false}
        }
        return true
    }
}

extension Insertion {
    // Resolve the standard Paste item only. Never invoke a modified paste command.
    static func pasteMenuItem(_ pid:pid_t)->AXUIElement? {
        let root=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.15)
        guard let bar=InputAnchor.element(root,"AXMenuBar") else{return nil}
        func children(_ node:AXUIElement)->[AXUIElement] {
            axValue(node,"AXChildren") as? [AXUIElement] ?? []
        }
        for menu in children(bar) {
            guard let title=axValue(menu,"AXTitle") as? String,
                  ["编辑","編輯","Edit","Bearbeiten","Édition","Edición","編集"].contains(title),
                  let popup=children(menu).first else{continue}
            for item in children(popup) {
                guard let title=axValue(item,"AXTitle") as? String,
                      ["粘贴","黏贴","貼上","貼り付け","ペースト","Paste","Einfügen","Coller","Pegar"].contains(title),
                      axValue(item,"AXEnabled") as? Bool == true,
                      (axValue(item,"AXMenuItemCmdChar") as? String)?.lowercased()=="v",
                      (axValue(item,"AXMenuItemCmdModifiers") as? NSNumber)?.intValue==0,
                      actions(item).contains("AXPress") else{continue}
                return item
            }
        }
        return nil
    }
    static func pasteShortcut()->[CGEvent] {
        guard let source=CGEventSource(stateID:.combinedSessionState) else{return []}
        let sequence:[(CGKeyCode,Bool)] = [(55,true),(9,true),(9,false),(55,false)]
        var events=[CGEvent]()
        for (key,pressed) in sequence {
            guard let e=CGEvent(keyboardEventSource:source,virtualKey:key,keyDown:pressed) else{return []}
            e.flags = key==55 && !pressed ? [] : .maskCommand
            events.append(e)
        }
        return events
    }
}
