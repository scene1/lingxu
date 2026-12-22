import SwiftUI
import Carbon
import ServiceManagement

enum Mode { case open, folded, all }
struct Layout {
    static func widths(_ mode: Mode, _ wide: CGFloat) -> (CGFloat, CGFloat) {
        let space = min(12000,max(1000,wide * 2))
        return (mode == .folded ? space : 17, mode == .all ? 20 : space)
    }
    static func valid(_ control: CGFloat, _ divider: CGFloat, _ extra: CGFloat?) -> Bool {
        divider < control && (extra.map { $0 < divider } ?? true)
    }
}
let smoke = CommandLine.arguments.contains("--smoke")
let prefs = smoke ? UserDefaults(suiteName:"local.shilan.test."+UUID().uuidString)! : UserDefaults.standard

final class Manager: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    @Published var mode = Mode.all
    @Published var delay = prefs.integer(forKey:"delay")
    @Published var expansion = prefs.integer(forKey:"Expansion25") {didSet{prefs.set(expansion,forKey:"Expansion25")}}
    @Published var extra = prefs.bool(forKey:"extra")
    @Published var launch = false
    @Published var notice = ""
    let keys = Hotkeys()
    @Published var style = prefs.integer(forKey:"style")
    @Published var pins = prefs.dictionary(forKey:"PinnedApps") as? [String:String] ?? [:] {didSet{syncPinTimer()}}
    private var pinMonitoring=false
    private var pinTimer:Timer?
    private func syncPinTimer(){
        guard pinMonitoring,!pins.isEmpty else{pinTimer?.invalidate();pinTimer=nil;return}
        guard pinTimer==nil else{return}
        pinTimer=Timer.scheduledTimer(withTimeInterval:3,repeats:true){[weak self] _ in self?.updatePins()}
        pinTimer?.tolerance=0.3
    }
    var badges = [String:NSStatusItem]()
    var pinnedEntries = [String:Entry]()
    @Published var chosen:CGWindowID?
    @Published var layoutItems:[Entry] = []
    @Published var page = 0
    @Published var moving = false
    @Published var report = ""
    @Published var foreign = false
    @Published var loadingLayout = false
    var revision = 0
    let dragToken = UUID().uuidString
    var scanning = false
    var lastScan = Date.distantPast
    let tools = ToolBox()
    let clips = HistoryStore()
    let switches = QuickStore()
    let quick = NSPopover()
    var dragMonitor:Any?
    var currentScope = DrawerScope.all
    let drawer = IconDrawer()
    var control: NSStatusItem!
    var divider: NSStatusItem!
    var deep: NSStatusItem?
    var window: NSWindow?
    var timer: Timer?

    var holding = false
    var hint: String { mode == .folded ? "已折叠" : (extra && mode == .all ? "全部显示" : "已展开") }
    func make(_ name:String,_ image:String, _ title:String, _ width:CGFloat) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength:width)
        let saved = smoke ? "Preview"+name : name
        let offset = ["Switch":120,"Divider":180,"Reserve":240,"Probe":210][name]!
        UserDefaults.standard.register(defaults:["NSStatusItem Preferred Position "+saved:offset])
        item.autosaveName = saved
        item.button?.image = NSImage(systemSymbolName:image,accessibilityDescription:title)
        item.button?.toolTip = title
        item.button?.target = self
        item.button?.action = #selector(click(_:))
        item.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        return item
    }
    func makeDeep() {
        deep = make("Reserve","pause","双线左边仅在全部显示时可见",20)
    }
    func applicationDidFinishLaunching(_ n:Notification) {
        if CommandLine.arguments.contains("--read-test"){testEssentials();exit(0)}
        if CommandLine.arguments.contains("--snip-test"){checkSnip();return}
        control = make("Switch","chevron.left","灵序",48)
        control.button?.title = "  ▾"
        control.button?.imagePosition = .imageLeading
        divider = make("Divider","line.vertical","点击查看折叠区，按住 ⌘ 拖动分隔线",17)
        if divider.button?.image == nil {divider.button?.title = "│"}
        if extra {makeDeep()}
        var event = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(),{_,event,_ in
            var hot = EventHotKeyID()
            guard let event,GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&hot) == noErr else {return OSStatus(eventNotHandledErr)}
            if hot.signature == 0x4C584350 {
                let id=hot.id
                DispatchQueue.main.async {manager.clips.panel?.shortcut(id)}
                return noErr
            }
            guard hot.signature == 0x534c414e,let choice = KeyAction(rawValue:Int(hot.id)) else {return OSStatus(eventNotHandledErr)}
            DispatchQueue.main.async {manager.keys.handle(choice)}
            return noErr
        },1,&event,nil,nil)
        if !smoke && !CommandLine.arguments.contains("--tool-test"){keys.start()}
        NotificationCenter.default.addObserver(self,selector:#selector(screenChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        apply(.all)
        if CommandLine.arguments.contains("--own-test") {
            let panel = NSPanel(contentRect:NSRect(x:200,y:100,width:44,height:33),styleMask:.borderless,backing:.buffered,defer:false)
            let image = NSImageView(frame:NSRect(x:0,y:0,width:44,height:33))
            image.image = NSImage(systemSymbolName:"star.fill",accessibilityDescription:nil)
            panel.contentView = image
            panel.orderFrontRegardless()
            panel.setFrameOrigin(NSPoint(x:-4800,y:100))
            DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
                let id=CGWindowID(panel.windowNumber)
                let result=describePins([id],1) as? [[String:Any]]
                precondition(result?.count==1 && result?.first?["kCGWindowNumber"] as? UInt32 == id)
                print("PASS targeted window lookup")
                func elapsed(_ run:()->Void) -> Double {
                    let start=ProcessInfo.processInfo.systemUptime
                    for _ in 0..<20 {autoreleasepool{run()}}
                    return (ProcessInfo.processInfo.systemUptime-start)*50
                }
                let full=elapsed{_ = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]]}
                let one=elapsed{_ = describePins([id],1) as? [[String:Any]]}
                print("window lookup ms, full vs targeted",full,one)
                let cg = menuImage(id)
                print("test window",panel.frame,"valid",cg.map(hasContent) ?? false)
                exit(cg.map(hasContent) == true ? 0 : 1)
            }
            return
        }
        if !smoke {
            DispatchQueue.main.asyncAfter(deadline:.now()+1.2){
                prefs.set("pid=\(getpid()) capture=\(CGPreflightScreenCaptureAccess()) ax=\(AXIsProcessTrusted())",forKey:"IconCheck")
                if CommandLine.arguments.contains("--show-icons"){self.showDrawer()}
            }
        }
        if CommandLine.arguments.contains("--tool-test"){toolTest();return}
        if smoke {testUI();return}
        tools.start()
        clips.start()
        Updates.shared.start()
        if CommandLine.arguments.contains("--enable-history") {
            clips.recording = true
            if keys.chosen[.history] == nil {keys.change(.history,KeyCombo(kVK_Space,optionKey))}
        }
        prefs.set("recording=\(clips.recording) shortcut=\(keys.label(.history)) registered=\(keys.chosen[.history] != nil && !keys.failed.contains(.history))",forKey:"HistoryStartup")
        if prefs.bool(forKey:"Notch25"){switches.cover(true)}
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching:.leftMouseUp){ [weak self] event in
            guard let self, !self.moving, event.modifierFlags.contains(.command) || NSScreen.screens.contains(where:{NSEvent.mouseLocation.y >= $0.frame.maxY-50}) else{return}
            if self.window?.isVisible == true && self.page == 0 {self.refreshLayout()}
            self.schedule()
        }
        if CommandLine.arguments.contains("--snip-keys") {
            keys.preset(reassign:true)
            openKeys()
            return
        }
        if CommandLine.arguments.contains("--keys"){openKeys();return}
        if CommandLine.arguments.contains("--tools"){openTools();return}
        if CommandLine.arguments.contains("--verify-move") {
            let test = make("Probe","star","灵序临时测试",24)
            test.button?.action = nil
            Task { @MainActor in
                try? await Task.sleep(nanoseconds:850_000_000)
                if let original = self.anchor(test),let separator = self.anchor(self.divider),let switcher = self.anchor(self.control) {
                    let target:Zone = self.zone(original) == .visible ? .folded : .visible
                    let success = await self.shift(original,target)
                    let actual = self.anchor(test)?.rect.midX ?? -1
                    prefs.set("ok=\(success) from=\(original.rect.midX) to=\(actual) line=\(separator.rect.midX) switch=\(switcher.rect.midX)",forKey:"MoveTest")
                } else {prefs.set("no anchor",forKey:"MoveTest")}
                NSStatusBar.system.removeStatusItem(test)
                self.settings()
            }
            return
        }
        pinMonitoring=true;syncPinTimer()
        if !prefs.bool(forKey:"ready") {settings()}
        else { DispatchQueue.main.asyncAfter(deadline:.now()+0.7){if self.window?.isVisible != true {self.apply(.folded)}} }
    }
    @objc func screenChanged(){clips.reposition();if prefs.bool(forKey:"Notch25") {switches.cover(true)};(tools.captureWindow?.contentView as? SnipView)?.finish(.cancel);apply(.all)}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {settings();return true}
    func apply(_ new:Mode) {
        timer?.invalidate()
        if new != .all && mode == .all {
            guard let x = control.button?.window?.frame.midX, let y = divider.button?.window?.frame.midX,
                  Layout.valid(x,y,deep?.button?.window?.frame.midX) else {
                notice = "请按住 ⌘ 拖动，让单线位于主按钮左侧，双线位于单线左侧。"
                if !smoke && window?.isVisible != true {settings()}
                return
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4){self.updatePins()}
        mode = new
        let sizes = Layout.widths(mode,NSScreen.screens.map{$0.frame.width}.max() ?? 2000)
        divider.length = sizes.0
        divider.button?.imagePosition = new == .folded ? .imageTrailing : .imageOnly
        divider.button?.alignment = new == .folded ? .right : .center
        deep?.length = sizes.1
        let symbols = [["chevron.left","chevron.right"],["ellipsis.circle","minus.circle"],["rectangle.compress.vertical","rectangle.expand.vertical"]]
        control.button?.image = NSImage(systemSymbolName:symbols[style][mode == .folded ? 0:1],accessibilityDescription:"灵序") ?? NSImage(systemSymbolName:"ellipsis",accessibilityDescription:"灵序")
        control.button?.toolTip = "灵序 · "+hint+"  ｜  箭头展开或折叠顶部，▾ 查看全部，⇧ 点击快捷开关，右键设置"
        if new != .all {notice = ""}
        schedule()
    }
    func schedule() {
        timer?.invalidate()
        guard !quick.isShown,!drawer.isShown,!holding,mode != .folded,delay > 0,window?.isVisible != true else {return}
        timer = Timer.scheduledTimer(withTimeInterval:Double(delay),repeats:false){ [weak self] _ in
            guard let self else {return}
            let mouse = NSEvent.mouseLocation
            if NSScreen.screens.contains(where:{$0.frame.contains(mouse) && mouse.y > $0.frame.maxY - 40}) {self.schedule()}
            else {self.apply(.folded)}
        }
    }
    @objc func toggle(){
        if mode != .folded {
            drawer.performClose(nil)
            apply(.folded)
            return
        }
        apply(expansion == 2 ? .open : .all)
        if expansion == 0 {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.38){
                if self.mode == .all && !self.quick.isShown {
                    if !self.drawer.isShown {self.showDrawer()}
                    if smoke {print("opened",self.drawer.isShown,self.expansion)}
                }
            }
        }
    }
    @objc func reveal(){apply(.all)}
    func pressMain(_ x:CGFloat, width:CGFloat) {
        if x >= width - 20 {
            showDrawer(.all)
        } else {
            drawer.performClose(nil)
            apply(mode == .all ? .folded : .all)
        }
    }
    @objc func click(_ sender:NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            func add(_ title:String,_ action:Selector) {
                let i = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
                i.target = self
            }
            add("快捷开关    ⇧ 点击",#selector(openQuick))
            add("效率工具…",#selector(openTools))
            add("全局快捷键…",#selector(openKeys))
            add("框选与标注"+keys.suffix(.snip),#selector(snip))
            add("屏幕取色…",#selector(pickColor))
            add("剪贴板历史"+keys.suffix(.history),#selector(openHistory))
            add("剪贴板设置…",#selector(clipSettings))
            add("剪贴板贴图"+keys.suffix(.paste),#selector(pasteImage))
            if tools.lastClosed != nil {
                add("恢复最近关闭的贴图",#selector(reopenPin))
                add("销毁已关闭贴图",#selector(discardPin))
            }
            add("直接截取主屏"+keys.suffix(.full),#selector(fullShot))
            add("显示或隐藏全部贴图"+keys.suffix(.hide),#selector(hidePhotos))
            add("切换贴图鼠标穿透"+keys.suffix(.pass),#selector(passPhotos))
            add("刘海面板"+keys.suffix(.island),#selector(island))
            menu.addItem(.separator())
            add("图标布局…",#selector(openPins))
            add("查看全部图标"+keys.suffix(.drawer),#selector(listHidden))
            add("用独立浮窗查看图标",#selector(openGrid))
            add((mode == .folded ? "展开图标":"折叠图标")+keys.suffix(.bar),#selector(toggle))

            add(holding ? "恢复自动折叠":"暂停自动折叠",#selector(pause))
            menu.addItem(.separator())
            add("灵序设置…",#selector(settings))
            add("退出并恢复图标",#selector(quit))
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.minY),in:sender)
        } else if e?.modifierFlags.contains(.option) == true {reveal()}
        else if e?.modifierFlags.contains(.shift) == true {openQuick()}
        else if sender === divider.button {showDrawer(.folded)}
        else if sender === control.button {
            let x = sender.convert(sender.window?.convertPoint(fromScreen:NSEvent.mouseLocation) ?? .zero,from:nil).x
            pressMain(x,width:sender.bounds.width)
        }
        else {toggle()}
    }
    @objc func pause(){holding.toggle();schedule()}
    @objc func quit(){NSApp.terminate(nil)}
    func applicationWillTerminate(_ n:Notification){clips.flush();switches.restore();keys.stop(); keys.release(); divider?.length = 17; deep?.length = 20}
    func changeExtra(_ enabled:Bool) {
        reveal()
        extra = enabled
        prefs.set(enabled,forKey:"extra")
        if enabled {makeDeep()} else if let item = deep {NSStatusBar.system.removeStatusItem(item);deep = nil}
    }
    func login(_ on:Bool) {
        do {
            if on {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
            notice = SMAppService.mainApp.status == .requiresApproval ? "请在系统设置的登录项中允许灵序。":""
        } catch {notice = "请先将灵序移至应用程序，再尝试设置登录项。"}
        launch = SMAppService.mainApp.status == .enabled
    }
    func windowDidResignKey(_ n:Notification){keys.stop()}
    @objc func openKeys(){drawer.performClose(nil);settings();page=3}
    @objc func fullShot(){tools.shoot(true)}
    @objc func reopenPin(){tools.reopen()}
    @objc func discardPin(){if let old=tools.lastClosed {tools.destroy(old)}}
    @objc func hidePhotos(){tools.togglePhotos()}
    @objc func passPhotos(){tools.togglePass()}
    @objc func snip(){tools.shoot()}
    @objc func pasteImage(){tools.clipboard()}
    @objc func island(){tools.toggleTop()}
    @objc func openTools(){drawer.performClose(nil);settings();page=1}
    @objc func settings(){
        page = 0; if !CommandLine.arguments.contains("--tool-test"){refreshLayout()}
        reveal()
        launch = SMAppService.mainApp.status == .enabled
        if window == nil {
            let w = NSWindow(contentRect:NSRect(x:0,y:0,width:858,height:644),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
            w.title = "灵序"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView:PanelSettings(m:self))
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n:Notification){DispatchQueue.main.async{self.schedule()}}
    func finish(){
        apply(.folded)
        if mode == .folded { prefs.set(true,forKey:"ready");window?.close() }
    }
    func testUI(){
        let probe = make("Probe","star","测试",24)
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5){
            func pos(_ item:NSStatusItem)->CGFloat {item.button!.window!.frame.midX}
            self.switches.cover(true)
            for w in self.switches.covers {
                print("notch",w.frame,w.level.rawValue,w.isVisible)
                precondition(NSScreen.screens.contains{abs($0.frame.maxY-w.frame.maxY)<1} && w.ignoresMouseEvents && w.isVisible && w.level.rawValue < 25)
            }
            self.switches.cover(false)
            precondition(self.switches.covers.isEmpty)
            let old = pos(probe)
            let offset = pos(self.divider)-old
            let span = pos(self.control)-old
            print("screen",NSScreen.screens.map{$0.frame})
            print("positions",pos(self.control),pos(self.divider),old,"hotkey",self.keys.label(.bar))
            self.layoutItems = (0..<14).map { i in
                let names = ["邮件","日历","音乐","时钟","备忘录","翻译","下载","专注模式","网络","蓝牙","声音","天气","提醒","电池"]
                let icons = ["envelope","calendar","music.note","clock","note","globe","arrow.down.circle","moon","wifi","bluetooth","speaker.wave.2","cloud","bell","battery.75"]
                let x = pos(self.divider)+(i<5 ? 50 : -50)
                return Entry(id:UInt32(100+i),rect:CGRect(x:x,y:0,width:36,height:33),name:names[i],icon:NSImage(systemSymbolName:icons[i],accessibilityDescription:nil))
            }
            self.chosen = 100
            let view = NSHostingView(rootView:PanelSettings(m:self))
            view.frame = NSRect(origin:.zero,size:view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments.last!))
            let buttonWidth = self.control.button!.bounds.width
            self.pressMain(12,width:buttonWidth)
            precondition(!self.drawer.isShown && self.mode == .folded)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.65){
                print("folded",self.mode,pos(self.control),pos(self.divider),pos(probe),self.divider.length)
                print("hidden count",self.entries().count)
                let test = Entry(id:123,rect:CGRect(x:-4000,y:0,width:40,height:32),name:"临时测试",icon:probe.button!.image,pid:getpid(),sourceID:"local.shilan.test",rawTitle:"test")
                precondition(self.confirmation(.current,name:test.name).buttons.map{$0.title} == ["取消","退出应用"])
                self.setPinned(test,true)
                precondition(self.pins.count == 1 && self.badges.count == 1)
                self.click(self.divider.button!)
                precondition(self.drawer.isShown && self.currentScope == .folded)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.45){
                    self.pressMain(buttonWidth-8,width:buttonWidth)
                    precondition(self.drawer.isShown && self.currentScope == .all && self.mode == .folded)
                    print("PASS divider folded, triangle all")
                    print("popover",self.drawer.isShown,self.drawer.contentSize,self.drawer.contentViewController!.view.frame.size)
                    print("pinned",pos(self.badges.values.first!))
                    self.setPinned(test,false)
                    precondition(self.pins.isEmpty && self.badges.isEmpty)
                    self.drawer.performClose(nil)
                }
                let folded = self.mode == .folded && self.divider.length > 500
                DispatchQueue.main.asyncAfter(deadline:.now()+1.1){self.pressMain(12,width:buttonWidth)}
                DispatchQueue.main.asyncAfter(deadline:.now()+2.25){
                    print("expanded",self.mode,self.drawer.isShown)
                    precondition(self.mode == .all && !self.drawer.isShown && pos(probe)>0 && (self.deep?.length ?? 20)==20)
                    print("restored",pos(probe),self.divider.length,pos(self.divider),pos(self.control))
                    exit(folded && self.divider.length == 17 && abs(pos(self.divider)-pos(probe)-offset)<3 && abs(pos(self.control)-pos(probe)-span)<3 ? 0:1)
                }
            }
        }
    }
}
if CommandLine.arguments.contains("--test"){
    testPlacement()
    precondition(KeyAction.original[.history] == nil && KeyAction.history.rawValue == 9)
    precondition(Zone.allCases.filter{DrawerScope.folded.includes($0)} == [.folded])
    precondition(Zone.allCases.allSatisfy{DrawerScope.all.includes($0)})
    precondition(Layout.valid(100,80,60) && !Layout.valid(80,100,nil) && !Layout.valid(100,80,90))
    precondition(Layout.widths(.all,1440) == (17,20))
    precondition(Layout.widths(.open,1440) == (17,2880))
    precondition(Layout.widths(.folded,1440) == (2880,2880))
    let screen = CGRect(x:0,y:0,width:1512,height:982)
    let row = CGRect(x:1200,y:0,width:48,height:33)
    precondition(Entry.hidden(row.offsetBy(dx:-3000,dy:0),row:row,screens:[screen]))
    precondition(!Entry.hidden(row,row:row,screens:[screen]))
    precondition(!Entry.hidden(row.offsetBy(dx:-3000,dy:100),row:row,screens:[screen]))
    let ctx = CGContext(data:nil,width:48,height:32,bitsPerComponent:8,bytesPerRow:192,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    precondition(!hasContent(ctx.makeImage()!))
    ctx.fill(CGRect(x:10,y:10,width:9,height:9))
    precondition(hasContent(ctx.makeImage()!))
    let test = Entry(id:123,rect:CGRect(x:-4040,y:0,width:40,height:32),name:"test",pid:1234)
    var sample = test
    sample.sourceID = "local.example"
    sample.rawTitle = "meter"
    precondition(sample.key == "local.example|meter" && sample.quitTarget == nil)
    if CommandLine.arguments.contains("--events") {
        let paste=Insertion.pasteShortcut()
        precondition(paste.map{$0.getIntegerValueField(.keyboardEventKeycode)} == [55,9,9,55])
        precondition(paste.map{$0.flags.contains(.maskCommand)} == [true,true,true,false])
        precondition(paste[1].type == .keyDown && paste[2].type == .keyUp)
        print("PASS paste event sequence")
        for right in [true,false] {
        let pair = mousePair(test,right:right)
        precondition(pair.count == 2 && pair[0].type == (right ? .rightMouseDown:.leftMouseDown))
        precondition(pair[1].type == (right ? .rightMouseUp:.leftMouseUp))
        precondition(pair[0].getIntegerValueField(.mouseEventWindowUnderMousePointer) == 123)
    }
    }
    precondition(KeyCombo.read(122,[])?.label == "F1")
    precondition(KeyCombo.read(99,[.shift])?.label == "⇧F3")
    precondition(KeyCombo.read(0,[]) == nil)
    precondition(KeyCombo.read(0,[.command,.option])?.label == "⌥⌘A")
    print("PASS")
    exit(0)
}
let app = NSApplication.shared
let manager = Manager()
app.delegate = manager
app.setActivationPolicy(.accessory)
app.run()
