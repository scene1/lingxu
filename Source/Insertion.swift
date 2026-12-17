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
    static func capture(_ pid:pid_t)->InputAnchor? {
        guard let field=Insertion.focused(pid),
              let window=element(field,"AXWindow") ?? element(AXUIElementCreateApplication(pid),"AXFocusedWindow"),
              axValue(field,"AXSubrole") as? String != "AXSecureTextField" else{return nil}
        let role=axValue(field,"AXRole") as? String ?? ""
        let range=selection(field)
        guard range != nil || ["AXTextField","AXTextArea","AXComboBox","AXSearchField","AXWebArea","AXDocument"].contains(role) else{return nil}
        return InputAnchor(pid:pid,field:field,window:window,range:range)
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
