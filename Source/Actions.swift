import Cocoa

enum PressMode:String {
    case normal, menu, left, right, session
}

func axPoint(_ e:AXUIElement) -> CGPoint? {
    var p = CGPoint.zero
    guard let v = axValue(e,"AXPosition"),CFGetTypeID(v)==AXValueGetTypeID(),
          AXValueGetValue(v as! AXValue,.cgPoint,&p) else {return nil}
    var size = CGSize.zero
    if let s = axValue(e,"AXSize"),CFGetTypeID(s)==AXValueGetTypeID(),
       AXValueGetValue(s as! AXValue,.cgSize,&size) {
        p.x += size.width/2; p.y += size.height/2
    }
    return p
}
func actions(_ e:AXUIElement) -> [String] {
    var list:CFArray?
    AXUIElementCopyActionNames(e,&list)
    return list as? [String] ?? []
}
func matchExtras(_ items:[Entry],supplementAt rowY:CGFloat? = nil)->[Entry] {
    var output = items
    let apps = NSWorkspace.shared.runningApplications.filter{$0.processIdentifier != getpid()}
    for app in apps {
        if Task.isCancelled {break}
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax,0.1)
        guard let menu = axValue(ax,"AXExtrasMenuBar"), CFGetTypeID(menu) == AXUIElementGetTypeID(),
              let children = axValue(menu as! AXUIElement,"AXChildren") as? [AXUIElement] else {continue}
        for child in children {
            let descendants = (axValue(child,"AXChildren") as? [AXUIElement] ?? []).filter {
                (axValue($0,"AXRole") as? String) != "AXMenu"
            }
            for e in descendants + [child] {
                let ops = actions(e)
                guard ops.contains("AXPress") || ops.contains("AXShowMenu") else {continue}
                let desc = (axValue(e,"AXDescription") as? String) ?? ""
                let identifier = (axValue(e,"AXIdentifier") as? String) ?? ""
                let p = axPoint(e) ?? axPoint(child)
                let indices = output.indices.filter { i in
                    if let p,output[i].rect.insetBy(dx:-0.5,dy:-1).contains(p) {return true}
                    return false
                }
                let named = items.indices.filter { i in
                    !items[i].rawTitle.isEmpty && !items[i].rawTitle.hasPrefix("Item-") &&
                    [identifier,desc].contains(items[i].rawTitle)
                }
                if indices.isEmpty,named.isEmpty,let rowY,let p,abs(p.y-rowY)<=12,
                   !output.contains(where:{abs($0.rect.midX-p.x)<5}),
                   let raw=axValue(e,"AXSize") ?? axValue(child,"AXSize"),CFGetTypeID(raw)==AXValueGetTypeID() {
                    var size=CGSize.zero
                    var pid:pid_t=0
                    guard AXValueGetValue(raw as! AXValue,.cgSize,&size),size.width>=5,size.width<450,size.height>=8,size.height<=60,
                          AXUIElementGetPid(e,&pid) == .success,pid==app.processIdentifier else{continue}
                    var id=UInt32.max-UInt32(output.count)
                    while output.contains(where:{$0.id==id}){id-=1}
                    let rect=CGRect(x:p.x-size.width/2,y:p.y-size.height/2,width:size.width,height:size.height)
                    output.append(Entry(id:id,rect:rect,name:desc,icon:app.icon,element:e,pid:pid,owner:app,sourceID:app.bundleIdentifier,axID:identifier,axOnly:true))
                    break
                }
                guard let i = indices.count == 1 ? indices.first : (named.count == 1 ? named.first : nil),
                      output[i].element == nil else {continue}
                output[i].element = e
                output[i].axID = identifier
                var pid:pid_t = 0
                if indices.count == 1 && AXUIElementGetPid(e,&pid) == .success && pid == app.processIdentifier {
                    output[i].owner = app
                }
                output[i].name = desc.isEmpty ? app.localizedName ?? output[i].name : desc
                if !output[i].captured {output[i].icon = app.icon ?? output[i].icon}
                break
            }
        }
    }
    return output
}

func mousePair(_ item:Entry,right:Bool) -> [CGEvent] {
    let source = CGEventSource(stateID:.hidSystemState)
    let point = CGPoint(x:item.rect.midX,y:item.rect.midY)
    let types:[CGEventType] = right ? [.rightMouseDown,.rightMouseUp] : [.leftMouseDown,.leftMouseUp]
    return types.compactMap { type in
        guard let event = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:point,mouseButton:right ? .right:.left) else {return nil}
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState,value:1)
        event.setIntegerValueField(.eventTargetUnixProcessID,value:Int64(item.pid))
        for field in [CGEventField.mouseEventWindowUnderMousePointer,.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,CGEventField(rawValue:51)!] {
            event.setIntegerValueField(field,value:Int64(item.id))
        }
        return event
    }
}

extension Manager {
    func operate(_ item:Entry,_ kind:PressMode = .normal){
        drawer.performClose(nil)
        timer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.22){
            guard AXIsProcessTrusted() else {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                return
            }
            if item.axOnly {
                defer {self.schedule()}
                guard let element=item.element,let owner=item.owner,!owner.isTerminated else{return}
                let ops=actions(element)
                let menu=(kind == .right || kind == .menu || !ops.contains("AXPress")) && ops.contains("AXShowMenu")
                if AXUIElementPerformAction(element,(menu ? "AXShowMenu":"AXPress") as CFString) != .success {NSSound.beep()}
                return
            }
            guard let current = self.entries(all:true).first(where:{$0.id == item.id && $0.pid == item.pid}) else {
                NSSound.beep();prefs.set("stale",forKey:"LastAction");return
            }
            defer { DispatchQueue.main.asyncAfter(deadline:.now()+1.5){self.schedule()} }
            if (kind == .normal || kind == .menu),let e = item.element {
                let ops = actions(e)
                let op = (kind == .menu || !ops.contains("AXPress")) && ops.contains("AXShowMenu") ? "AXShowMenu" : "AXPress"
                AXUIElementSetMessagingTimeout(e,0.6)
                let result = AXUIElementPerformAction(e,op as CFString)
                prefs.set("\(op) \(result.rawValue)",forKey:"LastAction")
                if result == .success || result == .cannotComplete {return}
            }
            let pair = mousePair(current,right:kind == .right || kind == .menu)
            guard pair.count == 2 else {NSSound.beep();return}
            let session = kind == .session || kind == .normal
            for event in pair {
                if session {event.post(tap:.cgSessionEventTap)}
                else {event.postToPid(current.pid)}
            }
            prefs.set("sent \(kind.rawValue)",forKey:"LastAction")
        }
    }
}
