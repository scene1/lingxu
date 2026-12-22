import SwiftUI

extension Entry {
    var key: String? {
        guard let bundle = owner?.bundleIdentifier ?? sourceID else {return nil}
        let suffix = rawTitle.isEmpty ? axID : rawTitle
        return bundle + "|" + suffix
    }
    var quitTarget:NSRunningApplication? {
        guard let app = owner, let id = app.bundleIdentifier,
              !id.hasPrefix("com.apple."), app != .current, !app.isTerminated,
              let url = app.bundleURL, url.pathExtension == "app",
              !url.path.hasPrefix("/System/"), !url.path.contains(".app/Contents/"),
              app.activationPolicy != .prohibited else { return nil }
        return app
    }
}
extension Manager {
    func confirmation(_ app:NSRunningApplication, name:String)->NSAlert {
        let alert = NSAlert()
        alert.icon = app.icon
        alert.messageText = "退出「\(name)」？"
        alert.informativeText = "这会关闭该应用的所有窗口和菜单栏图标。请先保存工作。"
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"退出应用")
        return alert
    }
    func requestQuit(_ item:Entry) {
        drawer.performClose(nil)
        guard let app = item.quitTarget,let name = app.localizedName else {NSSound.beep();return}
        let alert = confirmation(app,name:name)
        NSApp.activate(ignoringOtherApps:true)
        guard alert.runModal() == .alertSecondButtonReturn, !app.isTerminated,
              item.quitTarget == app else {return}
        if !app.terminate() {
            let warning = NSAlert()
            warning.messageText = "应用没有接受退出请求，请从应用菜单退出。"
            warning.runModal()
        }
    }
    func setPinned(_ item:Entry,_ on:Bool) {
        guard let key = item.key else {return}
        if on {pins[key] = item.owner?.localizedName ?? item.name; pinnedEntries[key] = item}
        else {unpin(key);return}
        prefs.set(pins,forKey:"PinnedApps")
        updatePins()
    }
    func unpin(_ key:String) {
        pins.removeValue(forKey:key)
        prefs.set(pins,forKey:"PinnedApps")
        pinnedEntries[key] = nil
        if let status = badges.removeValue(forKey:key) { NSStatusBar.system.removeStatusItem(status) }
    }
    // Query only known windows. Rediscover on launch, replacement or identity change.
    func hiddenPins() -> [Entry] {
        let known = pins.keys.compactMap { pinnedEntries[$0] }
        guard known.count == pins.count, !known.isEmpty,
              let frame = control.button?.window?.frame, let top = NSScreen.screens.first?.frame.maxY else {return entries()}
        let ids = known.map { $0.id }
        guard let descriptions = describePins(ids,ids.count) as? [[String:Any]],
              descriptions.count == ids.count else {return entries()}
        let screens = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {return nil}
            return CGDisplayBounds(number.uint32Value)
        }
        let row = CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height)
        var hidden = [Entry]()
        for var item in known {
            guard let d = descriptions.first(where:{$0["kCGWindowNumber"] as? UInt32 == item.id}),
                  d["kCGWindowOwnerPID"] as? Int32 == item.pid,
                  d["kCGWindowLayer"] as? Int == 25,
                  (d["kCGWindowName"] as? String ?? "") == item.rawTitle,
                  let bounds = d["kCGWindowBounds"] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation:bounds) else {return entries()}
            if Entry.hidden(rect,row:row,screens:screens) {
                item.rect = rect
                hidden.append(item)
            }
        }
        return hidden
    }
    func updatePins(){
        guard !pins.isEmpty,!scanning else {return}
        let hidden = smoke ? Array(pinnedEntries.values) : hiddenPins()
        var matches = [String:Entry]()
        for key in pins.keys {
            guard let old=pinnedEntries[key] else{continue}
            matches[key]=hidden.first{$0.id==old.id && $0.pid==old.pid && $0.rawTitle==old.rawTitle}
        }
        for key in Array(badges.keys) where matches[key]==nil {
            if let bar = badges.removeValue(forKey:key){ NSStatusBar.system.removeStatusItem(bar) }
        }
        let known = Set(matches.values.map(\.id))
        if matches.count < pins.count && hidden.contains(where:{!known.contains($0.id)}) && Date().timeIntervalSince(lastScan)>12 && AXIsProcessTrusted() {
            lastScan = Date()
            scanning = true
            Task { @MainActor in
                let resolved = await Task.detached {matchExtras(hidden)}.value
                for key in pins.keys {
                    let found = resolved.filter{$0.key == key}
                    if found.count == 1 {pinnedEntries[key] = found[0]}
                }
                scanning = false
                updatePins()
            }
        }
        for key in pins.keys.sorted() {
            guard var row = pinnedEntries[key], let current = matches[key] else {continue}
            if !smoke,CGPreflightScreenCaptureAccess(),let image = menuImage(current.id),hasContent(image) {
                row.icon = NSImage(cgImage:image,size:current.rect.size)
                row.captured = true
                pinnedEntries[key] = row
            }
            let bar:NSStatusItem
            if let existing = badges[key] {bar = existing}
            else {
                bar = NSStatusBar.system.statusItem(withLength:26)
                let name = "Pinned."+key
                UserDefaults.standard.register(defaults:["NSStatusItem Preferred Position "+name:100])
                bar.autosaveName = name
                bar.button?.target = self
                bar.button?.action = #selector(badgeAction(_:))
                bar.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
                badges[key] = bar
            }
            if let icon = row.icon?.copy() as? NSImage {
                let ratio = icon.size.width/max(1,icon.size.height)
                icon.size = NSSize(width:min(58,24*ratio),height:min(24,58/max(0.1,ratio)))
                bar.length = max(24,icon.size.width)
                bar.button?.image = icon
            } else {bar.button?.image = NSImage(systemSymbolName:"pin.fill",accessibilityDescription:row.name)}
            bar.button?.toolTip = row.name + " · 右键管理常驻"
        }
    }
    @objc func badgeAction(_ sender:NSStatusBarButton) {
        guard let key = badges.first(where:{$0.value.button === sender})?.key,let row = pinnedEntries[key] else {return}
        if NSApp.currentEvent?.type == .rightMouseUp {management(row)}
        else {operate(row)}
    }
    func management(_ item:Entry) {
        let menu = NSMenu()
        func add(_ title:String,_ tag:Int,_ enabled:Bool = true){
            let action = NSMenuItem(title:title,action:#selector(manageChoice(_:)),keyEquivalent:"")
            action.tag = tag;action.target = self;action.representedObject = item
            action.isEnabled = enabled;menu.addItem(action)
        }
        menu.autoenablesItems = false
        add(item.owner?.localizedName ?? item.name,0,false)
        menu.addItem(.separator())
        add("打开应用菜单",1)
        add("模拟右键",2)
        add("移到始终显示",3)
        add("图标布局…",4)
        menu.addItem(.separator())
        add("退出「"+item.display+"」…",5,item.quitTarget != nil)
        menu.popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil)
    }
    @objc func manageChoice(_ choice:NSMenuItem){
        guard let item = choice.representedObject as? Entry else {return}
        DispatchQueue.main.async {
            switch choice.tag {
            case 1:self.operate(item,.menu)
            case 2:self.operate(item,.right)
            case 3:self.relocate(item,.visible)
            case 4:self.selectItem(item)
            case 5:self.requestQuit(item)
            default:break
            }
        }
    }
    @objc func openPins(){drawer.performClose(nil);settings()}
}
