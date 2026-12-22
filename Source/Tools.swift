import SwiftUI
import Carbon
import UniformTypeIdentifiers
import IOKit.pwr_mgt

final class ToolBox:NSObject,ObservableObject,NSWindowDelegate {
    @Published var hover = prefs.bool(forKey:"hover") {didSet{prefs.set(hover,forKey:"hover");syncHover()}}
    @Published var pinAfter = (prefs.object(forKey:"pinAfter") as? Bool) ?? true {didSet{prefs.set(pinAfter,forKey:"pinAfter")}}
    @Published var files:[URL] = []
    @Published var photos:[PinWindow] = []
    @Published var lastClosed:PinWindow?
    var closeStamp = -1
    @Published var awake = false
    @Published var message = ""

    var power:IOPMAssertionID = 0
    var top:NSPanel?
    var captureWindow:FreezePanel?
    var shooting = false

    var overSince:Date?
    var leftSince:Date?
    var fixed = false
    private var hoverTimer:Timer?
    func start(){syncHover()}
    private func syncHover(){
        guard hover || (top?.isVisible == true && !fixed) else {
            hoverTimer?.invalidate();hoverTimer=nil;overSince=nil;leftSince=nil
            return
        }
        guard hoverTimer==nil else{return}
        hoverTimer=Timer.scheduledTimer(withTimeInterval:0.18,repeats:true){[weak self] _ in
            self?.track()
            if self?.hover==false {self?.syncHover()}
        }
        hoverTimer?.tolerance=0.025
    }
    func track(){
        guard hover || top?.isVisible == true else {return}
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where:{$0.frame.contains(p)}) else {return}
        let zone = abs(p.x-screen.frame.midX)<95 && p.y>screen.frame.maxY-max(7,screen.safeAreaInsets.top)
        if top?.isVisible == true {
            if zone || top!.frame.insetBy(dx:-12,dy:-12).contains(p) || NSEvent.pressedMouseButtons != 0 {leftSince=nil}
            else if !fixed {
                if leftSince == nil {leftSince=Date()}
                if Date().timeIntervalSince(leftSince!)>0.7 {top?.orderOut(nil)}
            }
        } else if hover && zone && !shooting {
            if overSince == nil {overSince = Date()}
            if Date().timeIntervalSince(overSince!)>0.32 {present(screen,false)}
        } else {overSince=nil}
    }
    func present(_ screen:NSScreen,_ manual:Bool){
        fixed = manual
        leftSince=nil
        let w = top ?? NSPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        w.level = .popUpMenu
        w.hidesOnDeactivate = false
        w.isOpaque = false;w.backgroundColor = .clear;w.hasShadow = true
        w.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        w.contentView = NSHostingView(rootView:Island(box:self))
        let height:CGFloat = 230
        let inset = max(screen.safeAreaInsets.top,NSStatusBar.system.thickness)
        w.setFrame(CGRect(x:screen.frame.midX-235,y:screen.frame.maxY-inset-height,width:470,height:height),display:true)
        top=w
        w.orderFrontRegardless()
    }
    func toggleTop(){
        if top?.isVisible == true {top?.orderOut(nil);return}
        if let s = NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main {present(s,true)}
    }
    func windowWillClose(_ n:Notification){photos.removeAll{$0 === n.object as? NSWindow}}
    func feedback(_ text:String){
        message = text
        if !smoke && manager.window?.isVisible != true {
            let alert = NSAlert();alert.messageText=text;alert.runModal()
        }
    }
    func keepAwake(){
        if awake {
            if IOPMAssertionRelease(power) == kIOReturnSuccess {awake=false}
        } else {
            let code = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"灵序防止空闲息屏" as CFString,&power)
            if code == kIOReturnSuccess {awake=true} else {feedback("无法开启防息屏。")}
        }
    }
    func appearance(){
        var error:NSDictionary?
        let script = NSAppleScript(source:"tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
        script?.executeAndReturnError(&error)
        if error != nil {feedback("未能切换外观，请在系统设置的自动化中允许灵序控制 System Events。")}
        else {message=""}
    }
    func media(_ key:Int){
        guard AXIsProcessTrusted() else {_ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary);return}
        for value in [0xA00,0xB00] {
            let e = NSEvent.otherEvent(with:.systemDefined,location:.zero,modifierFlags:NSEvent.ModifierFlags(rawValue:UInt(value)),timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:0,context:nil,subtype:8,data1:(key<<16)|value,data2:-1)
            e?.cgEvent?.post(tap:.cghidEventTap)
        }
    }
    func add(_ url:URL){
        guard url.isFileURL,!files.contains(url) else {return}
        files.append(url)
    }
    func choose(){
        let p = NSOpenPanel()
        p.canChooseDirectories = true;p.allowsMultipleSelection=true
        if p.runModal() == .OK {p.urls.forEach(add)}
    }
    func share(){
        let valid = files.filter{FileManager.default.fileExists(atPath:$0.path)}
        guard !valid.isEmpty,let service = NSSharingService(named:.sendViaAirDrop),service.canPerform(withItems:valid) else {feedback("AirDrop 不可用或暂存文件已移走。");return}
        service.perform(withItems:valid)
    }
}

struct ShelfView:View {
    @ObservedObject var box:ToolBox
    @State var target = false
    var body:some View {
        VStack(spacing:6){
            HStack{
                Label("文件暂存  \(box.files.count)",systemImage:"tray").bold()
                Spacer()
                Button("添加"){box.choose()}
                Button("AirDrop"){box.share()}.disabled(box.files.isEmpty)
                Button("清空"){box.files.removeAll()}.disabled(box.files.isEmpty)
            }.controlSize(.small)
            ZStack {
                RoundedRectangle(cornerRadius:12).fill(.primary.opacity(0.06))
                if box.files.isEmpty {Text("拖入文件或文件夹 · 仅保留引用").foregroundStyle(.secondary)}
                else {
                    ScrollView(.horizontal,showsIndicators:false){
                        HStack(spacing:10){
                            ForEach(box.files,id:\.self){url in
                                HStack(spacing:6){
                                    Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().frame(width:33,height:33)
                                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).frame(maxWidth:105)
                                    Button {box.files.removeAll{$0==url}} label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain)
                                }.padding(7).background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:8))
                                    .onDrag {NSItemProvider(object:url as NSURL)}
                                    .onTapGesture(count:2){NSWorkspace.shared.activateFileViewerSelecting([url])}
                                    .help(url.path)
                            }
                        }.padding(.horizontal,8)
                    }
                }
            }.frame(height:65).overlay(RoundedRectangle(cornerRadius:12).stroke(target ? Color.teal : .secondary.opacity(0.4),style:StrokeStyle(lineWidth:1,dash:[4])))
        }.onDrop(of:[UTType.fileURL],isTargeted:$target){providers in
            for p in providers {
                p.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier){data,_ in
                    guard let data,let url = URL(dataRepresentation:data,relativeTo:nil),url.isFileURL else {return}
                    DispatchQueue.main.async{box.add(url)}
                }
            }
            return !providers.isEmpty
        }
    }
}
struct Player:View {
    @ObservedObject var box:ToolBox
    var body:some View {
        HStack(spacing:15){
            ForEach([18,16,17,7,1,0],id:\.self){key in
                Button{box.media(key)}label:{
                    Image(systemName:[18:"backward.fill",16:"playpause.fill",17:"forward.fill",7:"speaker.slash.fill",1:"speaker.minus.fill",0:"speaker.plus.fill"][key]!).frame(width:21,height:23)
                }.help([18:"上一首",16:"播放或暂停",17:"下一首",7:"静音",1:"减小音量",0:"增大音量"][key]!)
            }
        }.buttonStyle(.plain)
    }
}
struct Island:View {
    @ObservedObject var box:ToolBox
    var body:some View {
        VStack(spacing:13){
            HStack{
                Image(systemName:"waveform").foregroundStyle(.mint)
                Text(Date.now,format:.dateTime.month().day().weekday()).bold()
                Spacer()
                Button {box.shoot()} label:{Image(systemName:"camera.viewfinder")}.help("截图")
                Button {manager.openHistory()} label:{Image(systemName:"clipboard")}.help("剪贴板历史")
                Button {box.clipboard()} label:{Image(systemName:"pin")}.help("贴图")
                Button {box.keepAwake()} label:{Image(systemName:box.awake ? "sun.max.fill":"sun.max")}.foregroundStyle(box.awake ? .orange:.white).help("防息屏")
                Button {box.top?.orderOut(nil)} label:{Image(systemName:"xmark.circle.fill")}
            }.buttonStyle(.plain)
            Player(box:box)
            ShelfView(box:box)
        }.padding(.horizontal,21).frame(width:470,height:230).background(.black,in:RoundedRectangle(cornerRadius:26)).environment(\.colorScheme,.dark)
    }
}
struct ToolPage:View {
    @ObservedObject var keys:Hotkeys
    @ObservedObject var box:ToolBox
    @Environment(\.colorScheme) var scheme
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{Text("效率工具").font(.title2.bold());Spacer();Button("修改快捷键…"){manager.page=3};Button("刘海面板"+keys.suffix(.island)){box.toggleTop()}.buttonStyle(.borderedProminent)}
            VStack(alignment:.leading,spacing:13){
                Label("截图与贴图",systemImage:"viewfinder").font(.headline)
                HStack{
                    Button("框选与标注"+keys.suffix(.snip)){box.shoot()}
                    Button("直接截取主屏"+keys.suffix(.full)){box.shoot(true)}
                    Button("剪贴板贴图"+keys.suffix(.paste)){box.clipboard()}
                    Spacer()
                    Text("\(box.photos.count) 张置顶").foregroundStyle(.secondary)
                }
                HStack{
                    Button("显示或隐藏贴图"+keys.suffix(.hide)){box.togglePhotos()}
                    Button("鼠标穿透"+keys.suffix(.pass)){box.togglePass()}
                }.disabled(box.photos.isEmpty)
                if box.lastClosed != nil {
                    HStack{
                        Button("恢复最近关闭"){box.reopen()}
                        Button("销毁已关闭贴图"){if let old=box.lastClosed {box.destroy(old)}}
                    }
                }
                Toggle("主屏截图后直接置顶（关闭时复制）",isOn:$box.pinAfter)
                Text("贴图上按空格标注，双击或 Esc 关闭，⇧Esc 销毁，滚轮缩放。").font(.callout).foregroundStyle(.secondary)
            }.panelStyle()
            VStack(alignment:.leading,spacing:12){
                HStack{Label("刘海与媒体",systemImage:"waveform").font(.headline);Spacer();Toggle("顶部悬停展开",isOn:$box.hover)}
                HStack{Player(box:box);Spacer();Text("控制当前播放器").foregroundStyle(.secondary)}
                ShelfView(box:box)
            }.panelStyle()
            VStack(alignment:.leading,spacing:12){
                Label("快捷开关",systemImage:"switch.2").font(.headline)
                HStack{
                    Button(box.awake ? "关闭防息屏":"开启防息屏"){box.keepAwake()}
                    Button(scheme == .dark ? "切换到浅色":"切换到深色"){box.appearance()}
                    Button("切换静音"){box.media(7)}
                    Spacer()
                    Button("快捷面板"){manager.page=4}
                    Button("显示设置"){NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Displays-Settings.extension")!)}
                }
                Text("防息屏在灵序退出时解除。切换外观首次使用需允许自动化。").font(.callout).foregroundStyle(.secondary)
            }.panelStyle()
            if !keys.failed.isEmpty {Text("部分按键被占用，请前往全局快捷键调整。").foregroundStyle(.orange)}
            if !box.message.isEmpty {Text(box.message).font(.callout).foregroundStyle(.orange)}
        }.toggleStyle(.switch).controlSize(.regular)
    }
}
extension View{
    func panelStyle()->some View{
        self.frame(maxWidth:.infinity,alignment:.leading).padding(16).background(.background,in:RoundedRectangle(cornerRadius:15))
    }
}
extension Manager {
    func toolTest(){
        let dir = URL(fileURLWithPath:CommandLine.arguments.last!)
        func snapshot<V:View>(_ v:V,_ file:String) {
            let view = NSHostingView(rootView:v)
            view.frame = NSRect(origin:.zero,size:view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try! rep.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(file+".png"))
        }
        let samples = ["Safari","Mail","Calendar","Notes","Music","Maps","Photos","Reminders","Calculator","Preview"].enumerated().map{ i,name in
            let path = name == "Safari" ? "/Applications/Safari.app" : "/System/Applications/"+name+".app"
            return Entry(id:UInt32(i+1),rect:.zero,name:FileManager.default.displayName(atPath:path),icon:NSWorkspace.shared.icon(forFile:path))
        }
        for allowed in [false,true] {
            let preview = Drawer(m:self,rows:samples,capture:allowed,ax:true,loading:false)
            snapshot(preview.background(Color(nsColor:.windowBackgroundColor)),allowed ? "彩色图标":"授权前")
        }
        let testBoard = NSPasteboard.withUniqueName()
        testBoard.setString("https://example.org", forType:.string)
        precondition(DeskClip.read(testBoard)?.kind == .link)
        testBoard.setString("1",forType:NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        precondition(DeskClip.read(testBoard) == nil)
        let testText = DeskClip(kind:.text,text:"示例文本")
        precondition(testText.write(testBoard) && DeskClip.read(testBoard)?.text == testText.text)
        testBoard.releaseGlobally()
        testHistory()
        page = 5
        clips.demo()
        snapshot(PanelSettings(m:self),"剪贴板")
        snapshot(HistoryView(store:clips).frame(width:970,height:328),"历史面板示例")
        clips.listMode=true
        snapshot(HistoryView(store:clips).frame(width:970,height:494),"列表视图示例")
        clips.listMode=false
        clips.compact=true
        snapshot(HistoryView(store:clips).frame(width:370,height:550),"窄版列表")
        snapshot(HistoryView(store:clips).frame(width:320,height:328),"最小尺寸")
        clips.compact=false
        clips.items = []
        page = 4
        switches.refresh()
        snapshot(PanelSettings(m:self),"快捷开关")
        snapshot(QuickView(store:switches,box:tools,compact:true).frame(width:342,height:730).background(Color(nsColor:.windowBackgroundColor)),"开关面板")
        page = 3
        snapshot(PanelSettings(m:self),"全局快捷键")
        page = 1
        snapshot(PanelSettings(m:self),"效率工具")
        snapshot(Island(box:tools),"刘海面板")
        let image = NSImage(size:NSSize(width:400,height:240),flipped:false){r in NSColor.white.setFill();r.fill();return true}
        let model = Photo(image)
        model.marks = [Mark(tool:.arrow,color:.red,points:[CGPoint(x:0.1,y:0.1),CGPoint(x:0.8,y:0.8)])]
        let output = model.render()
        precondition(hasContent(output.cgImage(forProposedRect:nil,context:nil,hints:nil)!))
        tools.pin(output)
        precondition(tools.photos.count == 1)
        tools.togglePhotos()
        precondition(!tools.photos[0].isVisible)
        tools.togglePhotos()
        precondition(tools.photos[0].isVisible)
        tools.togglePass();precondition(tools.photos[0].ignoresMouseEvents)
        tools.togglePass();precondition(!tools.photos[0].ignoresMouseEvents)
        testPinLifecycle(tools)
        tools.photos.first?.close()
        precondition(tools.photos.isEmpty)
        tools.add(dir);tools.add(dir)
        precondition(tools.files.count == 1)
        tools.toggleTop()
        precondition(tools.top?.isVisible == true)
        tools.toggleTop()
        testBindings()
        print("PASS annotation • pin • close • shelf • island")
        let receiver=NSWindow(contentRect:NSRect(x:200,y:450,width:340,height:100),styleMask:[.titled],backing:.buffered,defer:false)
        receiver.title="灵序 · 临时输入测试"
        let editor=NSTextView(frame:receiver.contentView!.bounds)
        editor.string="前后"
        receiver.contentView=editor
        NSApp.activate(ignoringOtherApps:true)
        receiver.makeKeyAndOrderFront(nil)
        receiver.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location:1,length:0))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
            let field=InputAnchor.capture(getpid())
            print("local focus",field != nil)
            self.testHistoryClicks(receiver,editor,field,PasteWindow.capture(getpid()))
        }
    }
    func testHistoryClicks(_ receiver:NSWindow,_ editor:NSTextView,_ field:InputAnchor?,_ windowBeforePanel:PasteWindow?,list:Bool=false,narrow:Bool=false){
        let model=HistoryStore()
        model.demo()
        // Include an image row so both the star and the pin button are hit-tested.
        model.items[0].png=NSImage(systemSymbolName:"star",accessibilityDescription:nil)?.tiffRepresentation
        model.listMode=list
        model.compact=narrow
        let testHeight:CGFloat=narrow ? 550:(list ? 494:328)
        var actions=[(UUID,Bool)]()
        let panel=HistoryPanel(contentRect:NSRect(x:30,y:max(80,(NSScreen.main?.visibleFrame.minY ?? 0)+10),width:narrow ? 370:970,height:testHeight),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.sizeStore=model
        panel.closeOnBlur=false
        let testHost=NSHostingView(rootView:HistoryView(store:model,testAction:{actions.append(($0,$1))}))
        testHost.sizingOptions=[]
        panel.contentView=testHost
        let border=BorderCursor(frame:testHost.bounds)
        border.autoresizingMask=[.width,.height]
        testHost.addSubview(border)
        panel.makeKeyAndOrderFront(nil)
        func click(_ count:Int,_ x:CGFloat){
            for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let e=NSEvent.mouseEvent(with:type,location:NSPoint(x:narrow ? 165:x,y:narrow ? (x==315 ? 379:322):(list ? (x==315 ? 323:276):148)),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:count,clickCount:count,pressure:1)!
                NSApp.sendEvent(e)
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
            if !list {
                let original=panel.frame
                let start=NSPoint(x:85,y:original.height-31)
                func mouse(_ type:NSEvent.EventType,_ at:NSPoint,_ clicks:Int){
                    let e=NSEvent.mouseEvent(with:type,location:at,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:clicks,pressure:1)!
                    NSApp.sendEvent(e)
                }
                mouse(.leftMouseDown,start,1)
                mouse(.leftMouseDragged,NSPoint(x:start.x+55,y:start.y+42),1)
                mouse(.leftMouseUp,start,1)
                print("drag",original,panel.frame,model.spot)
                guard model.spot == .custom, panel.frame != original else{exit(1)}
                mouse(.leftMouseDown,start,2)
                mouse(.leftMouseUp,start,2)
                guard model.spot == .bottom else{exit(1)}
                panel.setFrame(original,display:true)
                print("PASS title drag and double click reset")
                mouse(.leftMouseDown,NSPoint(x:965,y:323),1)
                mouse(.leftMouseDragged,NSPoint(x:365,y:545),1)
                panel.contentView?.layoutSubtreeIfNeeded()
                mouse(.leftMouseUp,NSPoint(x:365,y:545),1)
                print("compact",panel.frame,model.compact)
                guard model.compact, model.savedSize == CGSize(width:370,height:550),
                    let area=panel.screen?.visibleFrame,model.frameForHistory(area).size==panel.frame.size else{exit(1)}
                mouse(.leftMouseDown,NSPoint(x:365,y:545),1)
                mouse(.leftMouseDragged,NSPoint(x:965,y:323),1)
                mouse(.leftMouseUp,NSPoint(x:965,y:323),1)
                guard !model.compact, panel.frame==original else{exit(1)}
                panel.contentView?.layoutSubtreeIfNeeded()
                model.panel=panel
                model.toggleRight()
                print("dock test",model.spot,panel.frame,model.compact)
                guard panel.frame.maxX == area.maxX-8,model.compact,panel.frame.width==370 else{exit(1)}
                model.toggleRight()
                print("dock test",model.spot,panel.frame,model.compact)
                guard model.spot == .custom,panel.frame==original else{exit(1)}
                panel.contentView?.layoutSubtreeIfNeeded()
                model.panel=nil
                print("PASS right dock and return")
                print("PASS resize narrow, remember, restore wide")
            }
            // Wait for SwiftUI to finish replacing the compact list before hit testing.
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3){verifyClicks()}
        }
        func verifyClicks(_ attempts:Int = 12){
            // A nonactivating panel may still be waiting for the test window's focus.
            guard panel.isKeyWindow else {
                guard attempts>0 else {print("test panel failed to acquire focus");exit(1)}
                NSApp.activate(ignoringOtherApps:true)
                panel.makeKeyAndOrderFront(nil)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.1){verifyClicks(attempts-1)}
                return
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            print("key panel",panel.isKeyWindow, "active",NSApp.isActive)
            panel.checkHistoryButtons()
            click(1,315)
            DispatchQueue.main.asyncAfter(deadline:.now()+NSEvent.doubleClickInterval+0.2){
                let single=actions.count==1 && actions[0].0==model.items[1].id && !actions[0].1
                if !single {print("single click mismatch",actions.count)}
                actions.removeAll()
                click(1,560)
                DispatchQueue.main.asyncAfter(deadline:.now()+min(0.1,NSEvent.doubleClickInterval/2)){
                    click(2,560)
                    DispatchQueue.main.asyncAfter(deadline:.now()+NSEvent.doubleClickInterval+0.2){
                        let double=actions.count==2 && actions.allSatisfy{$0.0==model.items[2].id} && !actions[0].1 && actions[1].1
                        print("narrow",narrow,"list",list,"visible",panel.isVisible,"results",actions.map{ pair in (model.items.firstIndex(where:{c in c.id==pair.0}) ?? -1,pair.1)},"single selects",single,"double click requests one paste for selected entry",double)
                        panel.orderOut(nil)
                        if !list {
                            guard single && double else{exit(1)}
                            self.testHistoryClicks(receiver,editor,field,windowBeforePanel,list:true)
                            return
                        }
                        if !narrow {
                            guard single && double else{exit(1)}
                            self.testHistoryClicks(receiver,editor,field,windowBeforePanel,list:true,narrow:true)
                            return
                        }
                        guard let backup=windowBeforePanel else{print("no test window");exit(1)}
                        let other=NSWindow(contentRect:NSRect(x:580,y:450,width:350,height:100),styleMask:[.titled],backing:.buffered,defer:false)
                        let second=NSTextView(frame:other.contentView!.bounds)
                        second.string="保持原样"
                        other.contentView=second
                        other.makeKeyAndOrderFront(nil)
                        other.makeFirstResponder(second)
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){
                            guard double else{print("narrow double-click failed");exit(1)}
                            guard let field,!field.matches(),!backup.matches() else{print("wrong field not rejected");exit(1)}
                            print("PASS second window rejected")
                            field.restore()
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                                guard field.matches(),backup.matches() else{print("restore failed",field.matches(),backup.matches(),backup.number as Any,PasteWindow.capture(getpid())?.number as Any);exit(1)}
                                let result=Insertion.insert(model.items[2].text,field:field.field)
                                let success=editor.string=="前#187C72后" && second.string=="保持原样"
                                print("restored original window, insert result",result,"cursor and second field safe",success)
                                other.orderOut(nil);receiver.orderOut(nil)
                                exit(single && double && success ? 0:1)
                            }
                        }
                    }
                }
            }
        }
    }
}
