import UniformTypeIdentifiers
import SwiftUI
import IOBluetooth
import CoreBluetooth

private final class NotchPanel:NSPanel {
    override func constrainFrameRect(_ frameRect:NSRect,to screen:NSScreen?) -> NSRect {frameRect}
}

final class QuickStore: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published var states = [Int:Bool]()
    @Published var message = ""
    @Published var minutes = max(1,prefs.object(forKey:"SaverMinutes") as? Int ?? 5)
    @Published var devices = [IOBluetoothDevice]()
    @Published var busy = false
    @Published var finderMissing = false
    var radio:CBCentralManager?
    var covers = [NSWindow]()
    var hidden = [NSRunningApplication]()
    var pods:IOBluetoothDevice? {devices.first{$0.addressString == prefs.string(forKey:"Headset")} ?? devices.first}
    let saver = "com.apple.screensaver" as CFString
    func script(_ s:String)->Bool? {
        var error:NSDictionary?
        let result = NSAppleScript(source:s)?.executeAndReturnError(&error)
        if error != nil {return nil}
        return result?.booleanValue
    }
    func connectRadio(){
        if radio == nil {radio = CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])}
        else {settings(10)}
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager){refresh()}
    func settings(_ id:Int){
        let pane = [6:"Displays-Settings",9:"BluetoothSettings",10:"BluetoothSettings",3:"Sound-Settings",5:"Lock-Screen-Settings"][id] ?? "Desktop-Settings"
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple."+pane+".extension")!)
    }
    func refresh(){
        var s = [Int:Bool]()
        func bool(_ domain:String,_ key:String)->Bool{
            let value = UserDefaults.standard.persistentDomain(forName:domain)?[key]
            return (value as? NSNumber)?.boolValue ?? (value as? NSString)?.boolValue ?? false
        }
        finderMissing = !NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.finder").contains{!$0.isTerminated}
        s[0] = !bool("com.apple.finder","CreateDesktop") && UserDefaults.standard.persistentDomain(forName:"com.apple.finder")?["CreateDesktop"] != nil
        s[1] = NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        s[2] = covers.contains{$0.isVisible}
        s[3] = script("output muted of (get volume settings)")
        s[4] = manager.tools.awake
        CFPreferencesSynchronize(saver,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
        let seconds = (CFPreferencesCopyValue("idleTime" as CFString,saver,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost) as? NSNumber)?.intValue
        if let seconds, seconds > 0 {minutes = max(1,seconds/60)}
        s[5] = (seconds ?? 0)>0
        let night = nightMode(-1)
        if night >= 0 {s[6] = night == 1}
        s[7] = bool("com.apple.dock","autohide")
        s[8] = UserDefaults.standard.bool(forKey:"_HIHideMenuBar")
        if CBManager.authorization == .allowedAlways {
            let power = radioPower(-1)
            if power >= 0 {s[10] = power == 1}
            devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).filter{
                ($0.name ?? "").localizedCaseInsensitiveContains("pods") || $0.deviceClassMajor == 4
            }
            s[9] = pods?.isConnected()
        }
        s[11] = bool("com.apple.finder","AppleShowAllFiles")
        hidden.removeAll{$0.isTerminated || !$0.isHidden}
        s[12] = !hidden.isEmpty
        states = s
    }
    func confirm(_ title:String,_ detail:String)->Bool{
        let a = NSAlert()
        a.messageText = title;a.informativeText = detail
        a.addButton(withTitle:"取消");a.addButton(withTitle:"继续")
        return a.runModal() == .alertSecondButtonReturn
    }
    func restore(){for app in hidden where app.isHidden {_ = app.unhide()};hidden.removeAll()}
    func cover(_ enabled:Bool){
        prefs.set(enabled,forKey:"Notch25")
        covers.forEach{$0.orderOut(nil)};covers.removeAll()
        guard enabled else{return}
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            let h = max(screen.safeAreaInsets.top,NSStatusBar.system.thickness,screen.frame.maxY-screen.visibleFrame.maxY > 45 ? 0 : screen.frame.maxY-screen.visibleFrame.maxY)
            let w = NotchPanel(contentRect:NSRect(x:screen.frame.minX,y:screen.frame.maxY-h,width:screen.frame.width,height:h),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            w.backgroundColor = .black;w.ignoresMouseEvents = true;w.hasShadow = false
            w.level = NSWindow.Level(rawValue:NSWindow.Level.mainMenu.rawValue-1)
            w.collectionBehavior = [.canJoinAllSpaces,.stationary,.ignoresCycle]
            w.hidesOnDeactivate = false
            w.setFrame(NSRect(x:screen.frame.minX,y:screen.frame.maxY-h,width:screen.frame.width,height:h),display:true)
            w.orderFrontRegardless();covers.append(w)
            // Composite only around the camera, above menu material and under status items.
            guard let left = screen.auxiliaryTopLeftArea,let right = screen.auxiliaryTopRightArea,right.minX > left.maxX else {continue}
            let pad = min(120,h*3)
            let rect = NSRect(x:left.maxX-pad,y:screen.frame.maxY-h,width:right.minX-left.maxX+2*pad,height:h)
            let cap = NotchPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            cap.isOpaque = false;cap.backgroundColor = .clear;cap.hasShadow = false
            cap.ignoresMouseEvents = true;cap.hidesOnDeactivate = false
            cap.collectionBehavior = [.canJoinAllSpaces,.stationary,.ignoresCycle]
            cap.level = .mainMenu
            let gradient = CAGradientLayer()
            gradient.colors = [NSColor.clear.cgColor,NSColor.black.cgColor,NSColor.black.cgColor,NSColor.clear.cgColor]
            let edge = NSNumber(value:Double((pad-12)/rect.width))
            gradient.locations = [0,edge,NSNumber(value:1-edge.doubleValue),1]
            gradient.startPoint = CGPoint(x:0,y:0.5);gradient.endPoint = CGPoint(x:1,y:0.5)
            let view = NSView(frame:NSRect(origin:.zero,size:rect.size))
            view.layer = gradient;view.wantsLayer = true;cap.contentView = view
            cap.setFrame(rect,display:true);cap.orderFrontRegardless();covers.append(cap)
        }
    }
    func change(_ i:Int,_ on:Bool){
        guard !busy else{return}
        message = ""
        let b = on ? "true":"false"
        switch i {
        case 0,11:
            guard confirm("重新启动访达？","请先等文件复制或移动结束。此操作会刷新访达窗口。") else{return}
            let key = i == 0 ? "CreateDesktop":"AppleShowAllFiles"
            busy = true
            message = "正在重新启动访达…"
            Task { @MainActor in
                let error = await FinderControl.set(key,i == 0 ? !on:on)
                self.message = error ?? ""
                self.check(i,on)
            }
            return
        case 1,7,8:
            let cmd = [1:"appearance preferences to set dark mode",7:"dock preferences to set autohide",8:"dock preferences to set autohide menu bar"][i]!
            if script("tell application \"System Events\" to tell "+cmd+" to "+b) == nil {message = "请检查自动化权限或系统设置"}
        case 2:
            cover(on)
            if on && covers.isEmpty {message = "未检测到刘海屏";cover(false)}
        case 3:_ = script("set volume output muted "+b)
        case 4:if on != manager.tools.awake {manager.tools.keepAwake()}
        case 5:
            prefs.set(minutes,forKey:"SaverMinutes")
            CFPreferencesSetValue("idleTime" as CFString,NSNumber(value:on ? minutes*60:0),saver,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
            CFPreferencesSynchronize(saver,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
        case 6:_ = nightMode(on ? 1:0)
        case 9:
            guard let dev = pods else {settings(i);return}
            busy = true
            DispatchQueue.global().async {
                _ = on ? dev.openConnection():dev.closeConnection()
                DispatchQueue.main.async {self.check(i,on)}
            }
            return
        case 10:
            guard on || confirm("关闭蓝牙？","蓝牙键盘、鼠标和耳机会断开连接。") else{return}
            _ = radioPower(on ? 1:0)
        case 12:
            if on {
                hidden = NSWorkspace.shared.runningApplications.filter{$0.activationPolicy == .regular && $0 != .current && !$0.isHidden && $0.bundleIdentifier != "com.apple.finder" && $0.hide()}
            } else {restore()}
        default:return
        }
        busy = true
        DispatchQueue.main.asyncAfter(deadline:.now()+0.85){self.check(i,on)}
    }
    func check(_ i:Int,_ on:Bool){
        busy = false;refresh()
        if states[i] != on && message.isEmpty {message = QuickView.names[i]+"未生效，请检查系统设置"}
    }
}

struct QuickView:View {
    @ObservedObject var store:QuickStore
    @ObservedObject var box:ToolBox
    let compact:Bool
    static let names = ["隐藏桌面图标","深色模式","隐藏刘海","静音","防止自动息屏","屏幕保护","夜览","自动隐藏程序坞","自动隐藏菜单栏","AirPods","蓝牙","显示隐藏文件","隐藏其他应用"]
    let icons = ["desktopcomputer","circle.lefthalf.filled","laptopcomputer","speaker.slash","lock.open","display","moon.stars","dock.rectangle","menubar.rectangle","airpods","antenna.radiowaves.left.and.right","eye","macwindow"]
    let tips = ["重启访达后生效","需要自动化授权","按内屏摄像头宽度遮罩","当前音频输出","退出灵序时解除","闲置后启动","调节显示屏色温","需要自动化授权","桌面模式","已配对的耳机","管理无线设备","重启访达后生效","再次点击恢复，保留访达"]
    var body:some View{
        VStack(spacing:10){
            HStack{
                Text("快捷开关").font(.title2.bold())
                Spacer()
                Button{store.refresh()} label:{Image(systemName:"arrow.clockwise")}.buttonStyle(.plain)
                if compact {Button("全部图标"){manager.quick.performClose(nil);DispatchQueue.main.async{manager.showDrawer()}};Button("设置"){manager.quick.performClose(nil);manager.settings();manager.page=4}}
            }
            ShortcutGrid(box:box)
            ScrollView {
                VStack(spacing:0){
                    ForEach(0..<13,id:\.self){ i in
                        row(i)
                        if i != 12 {Divider().padding(.leading,38)}
                    }
                }.padding(.horizontal,12).background(.background,in:RoundedRectangle(cornerRadius:14))
            }
            HStack{
                Text(store.message.isEmpty ? "⇧ 点击灵序主按钮快速打开" : store.message).font(.caption).foregroundStyle(store.message.isEmpty ? Color.secondary:.orange)
                Spacer()
                Button("系统设置"){NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))}.buttonStyle(.link)
            }
        }.padding(compact ? 15:0).tint(Color(red:0.02,green:0.5,blue:0.47))
        .onAppear{store.refresh()}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in if !store.busy {store.refresh()}}
    }
    func row(_ i:Int)->some View{
        HStack(spacing:10){
            Image(systemName:icons[i]).font(.system(size:16)).frame(width:22).foregroundStyle(store.states[i] == true ? Color.accentColor:.secondary)
            Text(Self.names[i])
            if i == 5 {
                Menu("\(store.minutes) 分钟"){
                    ForEach([1,3,5,10,15,20,30,60],id:\.self){ n in Button("\(n) 分钟"){store.minutes=n;store.change(5,true)}}
                }.fixedSize()
            } else if i == 9,let pods = store.pods {
                Menu(pods.name ?? "耳机"){
                    ForEach(store.devices,id:\.self){ d in Button(d.name ?? "耳机"){prefs.set(d.addressString,forKey:"Headset");store.refresh()} }
                }.frame(maxWidth:120)
            } else if !compact {Text(tips[i]).foregroundStyle(.secondary).font(.callout)}
            Spacer()
            if i == 0 && store.finderMissing {
                Button("启动访达"){
                    store.busy = true
                    Task { @MainActor in
                        store.message = await FinderControl.launch() ? "" : "启动访达失败"
                        store.busy = false
                        store.refresh()
                    }
                }
            } else if let value = store.states[i] {
                Toggle(Self.names[i],isOn:Binding(get:{i == 4 ? box.awake:value},set:{store.change(i,$0)})).labelsHidden().toggleStyle(.switch).controlSize(.small)
            } else if (i == 9 || i == 10) && CBManager.authorization == .notDetermined {
                Button("允许蓝牙…"){store.connectRadio()}
            } else {Button(i == 9 ? "选择设备…":"系统设置…"){store.settings(i)}}
        }.frame(height:compact ? 39:38).help(tips[i]).disabled(store.busy)
    }
}
extension Manager {
    @objc func openQuick(){
        drawer.performClose(nil)
        if quick.isShown {quick.performClose(nil);return}
        guard let b = control.button else{return}
        timer?.invalidate()
        quick.behavior = .transient
        quick.delegate = self
        let height = min(730,(b.window?.screen?.visibleFrame.height ?? 700)-36)
        quick.contentViewController = NSHostingController(rootView:QuickView(store:switches,box:tools,compact:true).frame(width:342,height:height))
        quick.contentSize = NSSize(width:342,height:height)
        quick.show(relativeTo:b.bounds,of:b,preferredEdge:.minY)
    }
}

struct ShortcutGrid:View {
    @ObservedObject var box:ToolBox
    @AppStorage("QuickApps25") var saved = ""
    var urls:[URL] {saved.split(separator:"\n").compactMap{URL(string:String($0))}.filter{$0.isFileURL}}
    func save(_ list:[URL]){saved = list.prefix(6).map(\.absoluteString).joined(separator:"\n")}
    func add(){
        manager.quick.performClose(nil)
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath:"/Applications")
        p.allowedContentTypes = [.applicationBundle]
        p.allowsMultipleSelection = true
        p.prompt = "加入快捷启动"
        p.message = "最多保留 6 个应用，右键图标可移除"
        NSApp.activate(ignoringOtherApps:true)
        p.begin{response in
            if response == .OK {save(urls+p.urls.filter{!urls.contains($0)})}
        }
    }
    func run(_ i:Int){
        manager.quick.performClose(nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.16){
            switch i {
            case 0:box.shoot()
            case 1:box.clipboard()
            case 2:box.toggleTop()
            case 3:box.media(16)
            case 5:manager.openHistory()
            case 4:NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Library/CoreServices/ScreenSaverEngine.app"))
            default:break
            }
        }
    }
    var body:some View{
        VStack(spacing:7){
            HStack(spacing:5){
                ForEach([0,1,5,2,3,4],id:\.self){i in
                    Button{run(i)}label:{
                        VStack(spacing:4){
                            Image(systemName:["viewfinder","pin","rectangle.topthird.inset.filled","playpause","display","clipboard"][i]).font(.system(size:15)).frame(height:18)
                            Text(["截图","贴图","刘海","播放","屏保","历史"][i]).font(.caption)
                        }.frame(maxWidth:.infinity).padding(.vertical,7).background(.teal.opacity(0.09),in:RoundedRectangle(cornerRadius:10))
                    }.buttonStyle(.plain)
                }
            }
            HStack(spacing:10){
                ForEach(urls,id:\.self){url in
                    Button{manager.quick.performClose(nil);NSWorkspace.shared.open(url)}label:{
                        Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().frame(width:31,height:31)
                    }.buttonStyle(.plain).help(url.deletingPathExtension().lastPathComponent).contextMenu{
                        Button("从快捷启动移除"){save(urls.filter{$0 != url})}
                    }
                }
                if urls.count < 6 {
                    Button{add()}label:{
                        HStack{Image(systemName:"plus.circle");if urls.isEmpty {Text("添加常用应用")}}
                    }.buttonStyle(.link)
                }
                Spacer()
            }.frame(height:32)
        }
    }
}
