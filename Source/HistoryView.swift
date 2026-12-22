import CryptoKit
import SwiftUI
import Carbon

// Track the actual visible row and embedded controls without hard-coded hit regions.
private struct HistoryHit: NSViewRepresentable {
    final class Marker:NSView {
        var id:UUID?
        var action:((Bool)->Void)?
        override func hitTest(_ point:NSPoint)->NSView? {nil}
    }
    var id:UUID? = nil
    var action:((Bool)->Void)? = nil
    func makeNSView(context:Context)->Marker {Marker()}
    func updateNSView(_ view:Marker,context:Context) {
        view.id=id
        view.action=action
    }
}

final class HistoryPanel:NSPanel {
    // Keep keyboard focus in the target until the user enters search.
    private var passive=false
    private var shortcuts=[EventHotKeyRef]()
    private var outside:Any?
    private var activation:NSObjectProtocol?
    var onShortcut:((UInt16,Bool)->Void)?
    func presentWithoutFocus(){
        passive=true
        becomesKeyOnlyIfNeeded=true
        orderFrontRegardless()
        outside=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]){[weak self] _ in self?.orderOut(nil)}
        activation=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main){[weak self] _ in
            guard let self,let target=self.sizeStore?.target,NSWorkspace.shared.frontmostApplication != target else{return}
            self.orderOut(nil)
        }
        // Only reserve navigation commands for the lifetime of the visible panel.
        for (code,cmd) in [53,36,76,123,124,125,126,49,44].map({($0,false)})+[36,18,19,35,8,51].map({($0,true)}) {
            var ref:EventHotKeyRef?
            let id=EventHotKeyID(signature:0x4C584350,id:UInt32(code+(cmd ? 256:0)))
            if RegisterEventHotKey(UInt32(code),cmd ? UInt32(cmdKey):0,id,GetApplicationEventTarget(),0,&ref)==noErr,let ref {
                shortcuts.append(ref)
            } else if [36,53,123,124,125,126].contains(code) && !cmd {
                enableKeyboard()
                return
            }
        }
    }
    func shortcut(_ id:UInt32){
        guard isVisible,passive,let target=sizeStore?.target,NSWorkspace.shared.frontmostApplication==target else{orderOut(nil);return}
        onShortcut?(UInt16(id & 255),id>=256)
    }
    private func stopPassive(){
        passive=false
        for ref in shortcuts {UnregisterEventHotKey(ref)}
        shortcuts.removeAll()
        if let outside {NSEvent.removeMonitor(outside);self.outside=nil}
        if let activation {NSWorkspace.shared.notificationCenter.removeObserver(activation);self.activation=nil}
    }
    func enableKeyboard(){
        guard passive else{return}
        stopPassive()
        becomesKeyOnlyIfNeeded=false
        makeKeyAndOrderFront(nil)
    }
    weak var grip:GripView?
    weak var sizeStore:HistoryStore?
    var resize:EdgeDrag?
    private var pressed:(UUID,CGPoint,Bool)?
    private var selectedByClick:UUID?
    private func entryAt(_ point:CGPoint) -> HistoryHit.Marker? {
        var hit:HistoryHit.Marker?
        func visit(_ view:NSView) -> Bool {
            guard !view.isHidden else{return false}
            if let marker=view as? HistoryHit.Marker {
                guard marker.bounds.intersection(marker.visibleRect).contains(marker.convert(point,from:nil)) else{return false}
                if marker.id==nil {return true} // leave embedded buttons to SwiftUI
                hit=marker
            }
            return view.subviews.contains(where:visit)
        }
        guard let root=contentView,!visit(root) else{return nil}
        return hit
    }
    func checkHistoryButtons() {
        precondition(smoke)
        var count=0
        func check(_ view:NSView){
            if let m=view as? HistoryHit.Marker,m.id==nil {
                let r=m.bounds.intersection(m.visibleRect)
                if !r.isEmpty {
                    let p=m.convert(CGPoint(x:r.midX,y:r.midY),to:nil)
                    precondition(entryAt(p)==nil)
                    count+=1
                }
            }
            view.subviews.forEach(check)
        }
        check(contentView!)
        precondition(count>=5)
        print("PASS embedded buttons excluded",count)
    }
    override func sendEvent(_ event:NSEvent){
        if let store=sizeStore ?? grip?.store {
            switch event.type {
            case .leftMouseDown:
                if let screen,let drag=EdgeDrag(event.locationInWindow,rect:frame,area:screen.visibleFrame) {
                    resize=drag
                    return
                }
            case .leftMouseDragged:
                if let resize {
                    let r=resize.frame(at:dragPointer(event))
                    if store.compact != (r.width<740){store.compact=r.width<740}
                    if frame != r {setFrame(r,display:false)}
                    return
                }
            case .leftMouseUp:
                if let drag=resize {
                    resize=nil
                    if let screen,frame.size != drag.rect.size {
                        if store.spot == .right && frame.width<740 && abs(frame.maxX-screen.visibleFrame.maxX+8)<1 {
                            store.rightSize=frame.size
                            store.reposition()
                        } else {store.savedSize=frame.size;store.saveDrag(frame,area:screen.visibleFrame)}
                    }
                    return
                }
            default:break
            }
        }
        if let grip {
            switch event.type {
            case .leftMouseDown where grip.bounds.insetBy(dx:-5,dy:-5).contains(grip.convert(event.locationInWindow,from:nil)):
                grip.mouseDown(with:event);return
            case .leftMouseDragged where grip.start != nil:
                grip.mouseDragged(with:event);return
            case .leftMouseUp where grip.start != nil:
                grip.mouseUp(with:event);return
            default:break
            }
        }
        switch event.type {
        case .leftMouseDown:
            let point=event.locationInWindow
            pressed=nil
            guard !event.modifierFlags.contains(.control),let id=entryAt(point)?.id else {
                selectedByClick=nil
                super.sendEvent(event)
                return
            }
            pressed=(id,point,event.clickCount==2 && selectedByClick==id)
            selectedByClick=nil
            return
        case .leftMouseDragged where pressed != nil:
            return
        case .leftMouseUp:
            let point=event.locationInWindow
            if let (id,start,paste)=pressed {
                pressed=nil
                if hypot(start.x-point.x,start.y-point.y)<=6,let marker=entryAt(point),marker.id==id {
                    selectedByClick=paste ? nil:id
                    marker.action?(paste)
                }
                return
            }
        case .rightMouseDown,.scrollWheel,.keyDown:selectedByClick=nil
        default:break
        }
        super.sendEvent(event)
    }
    override func orderOut(_ sender:Any?) {
        pressed=nil;selectedByClick=nil
        stopPassive()
        onShortcut=nil
        super.orderOut(sender)
        if manager.clips.panel === self {
            manager.clips.anchor=nil
            manager.clips.pasteWindow=nil
            if let monitor=manager.clips.monitor {NSEvent.removeMonitor(monitor);manager.clips.monitor=nil}
            manager.clips.panel=nil
            contentView=nil
        }
    }
    override var canBecomeKey:Bool {!passive}
    override var canBecomeMain:Bool {false}
    var closeOnBlur = true
    override func resignKey(){super.resignKey();if closeOnBlur && isVisible {orderOut(nil)}}
    override func cancelOperation(_ sender:Any?){orderOut(nil)}
}
extension Manager {
    @objc func clipSettings(){clips.panel?.orderOut(nil);drawer.performClose(nil);quick.performClose(nil);settings();page=5}
    @objc func openHistory(){
        if let p=clips.panel,p.isVisible {p.orderOut(nil);return}
        if clips.message.hasPrefix("已复制。") {clips.message=""}
        let front=NSWorkspace.shared.frontmostApplication
        clips.target = front == .current ? nil : front
        clips.anchor = AXIsProcessTrusted() ? clips.target.flatMap{InputAnchor.prepare($0)} : nil
        clips.pasteWindow = clips.anchor == nil && AXIsProcessTrusted() ? clips.target.flatMap{PasteWindow.capture($0.processIdentifier)} : nil
        clips.poll()
        quick.performClose(nil);drawer.performClose(nil);tools.top?.orderOut(nil)
        guard let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else{return}
        let rect=clips.frameForHistory(screen.visibleFrame)
        clips.compact=rect.width<740
        let panel=HistoryPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.sizeStore=clips
        panel.isOpaque=false;panel.backgroundColor = .clear;panel.level = .popUpMenu
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.isReleasedWhenClosed=false;panel.hidesOnDeactivate=false;panel.hasShadow=true
        let host=NSHostingView(rootView:HistoryView(store:clips))
        host.sizingOptions=[]
        panel.contentView=host
        panel.setFrame(rect,display:true)
        let border=BorderCursor(frame:host.bounds)
        border.autoresizingMask=[.width,.height]
        host.addSubview(border)
        clips.panel=panel
        if clips.anchor == nil,let target=clips.target,AXIsProcessTrusted(),NSWorkspace.shared.frontmostApplication==target {
            clips.anchor=InputAnchor.capture(target.processIdentifier)
        }
        if clips.target != nil && clips.anchor == nil && clips.pasteWindow != nil {
            panel.presentWithoutFocus()
        } else {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(panel)
        }
    }
}
extension HistoryStore {
    func use(_ clip:DeskClip,paste:Bool) {
        func copyOnly() -> Bool {
            guard clip.write(.general) else{message="文件已移动或复制失败。";return false}
            stamp=NSPasteboard.general.changeCount
            return true
        }
        guard paste else {if copyOnly(){panel?.orderOut(nil)};return}
        guard let target,!target.isTerminated,target != .current else {
            message="请先把光标放到输入框，再用 ⌥ 空格打开。"
            return
        }
        guard AXIsProcessTrusted() else {message="请在系统设置中允许灵序使用辅助功能。";return}
        let expected=NSPasteboard.general.changeCount
        let anchor=self.anchor
        let backup=self.pasteWindow
        let pid=target.processIdentifier
        guard (anchor?.pid ?? backup?.pid)==pid else {
            if copyOnly(){message="已复制。未识别到原输入框，请先点击文字光标再呼出。"}
            prefs.set("no-field",forKey:"LastInsertion")
            return
        }
        self.pasteWindow=nil
        self.anchor=nil
        panel?.orderOut(nil)
        Task { @MainActor in
            func matches()->Bool {
                if let anchor {return anchor.matches()}
                return backup?.matches() == true
            }
            func report(_ reason:String){prefs.set(reason,forKey:"LastInsertion")}
            for attempt in 0..<12 {
                try? await Task.sleep(nanoseconds:55_000_000)
                guard self.panel == nil, !target.isTerminated, NSPasteboard.general.changeCount==expected else{report("cancelled");return}
                let front=NSWorkspace.shared.frontmostApplication
                if front == nil || front == .current {continue}
                guard front == target else{report("target-changed");return}
                if NSEvent.pressedMouseButtons != 0 || !NSEvent.modifierFlags.intersection([.shift,.control,.option,.command]).isEmpty {continue}
                guard matches() else{
                    if attempt==2 {anchor?.restore()}
                    continue
                }
                if let anchor,clip.png == nil && clip.urls.isEmpty {
                    switch Insertion.insert(clip.text,field:anchor.field) {
                    case .inserted:report("direct");return
                    case .uncertain:report("unconfirmed");return
                    case .fallback:break
                    }
                }
                guard NSWorkspace.shared.frontmostApplication==target,matches(),copyOnly() else{return}
                let written=self.stamp
                try? await Task.sleep(nanoseconds:65_000_000)
                func ready()->Bool {
                    self.panel==nil && NSPasteboard.general.changeCount==written &&
                    NSWorkspace.shared.frontmostApplication==target && matches() &&
                    NSWorkspace.shared.frontmostApplication==target &&
                    NSEvent.pressedMouseButtons==0 &&
                    NSEvent.modifierFlags.intersection([.shift,.control,.option,.command]).isEmpty
                }
                guard ready() else{report("focus-changed");return}
                if anchor != nil {
                    // Keep 3.2's process-targeted path for a verified field.
                    let src=CGEventSource(stateID:.hidSystemState)
                    guard let down=CGEvent(keyboardEventSource:src,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:true),
                          let up=CGEvent(keyboardEventSource:src,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:false) else{return}
                    down.flags = .maskCommand;up.flags = .maskCommand
                    down.postToPid(pid);up.postToPid(pid)
                    report("field-paste-requested")
                    return
                }
                if let item=Insertion.pasteMenuItem(pid) {
                    guard ready() else{report("menu-focus-changed");return}
                    let result=AXUIElementPerformAction(item,kAXPressAction as CFString)
                    if result == .success {report("paste-menu-requested");return}
                    if result == .cannotComplete {report("menu-unconfirmed");return}
                }
                let events=Insertion.pasteShortcut()
                guard events.count==4,ready() else{report("shortcut-cancelled");return}
                // Route through the active session so the key window and its
                // first responder receive the full Command-down/up sequence.
                for event in events {event.post(tap:.cghidEventTap)}
                report("session-paste-requested")
                return
            }
            if self.panel == nil && NSPasteboard.general.changeCount==expected && copyOnly(){
                self.message="已复制。原光标已变化，未自动输入。"
            }
            report("focus-timeout")
        }
    }
}
struct HistoryView:View {
    @ObservedObject var store:HistoryStore
    var testAction:((UUID,Bool)->Void)? = nil
    @State private var query=""
    @State private var tab="全部"
    @State private var choice:UUID?
    @State private var preview=false
    @FocusState private var typing:Bool
    var visible:[DeskClip] {
        store.matching(tab,query)
    }
    var selected:DeskClip? {visible.first{$0.id==choice} ?? visible.first}
    func key(_ event:NSEvent)->NSEvent? {
        guard store.panel?.isKeyWindow == true,event.window == store.panel else{return event}
        let cmd=event.modifierFlags.contains(.command)
        return handleKey(event.keyCode,cmd) ? nil : event
    }
    func handleKey(_ code:UInt16,_ cmd:Bool)->Bool {
        if code==53 {
            if preview {preview=false} else if typing {typing=false} else {store.panel?.orderOut(nil)}
            return true
        }
        if code==36 || code==76 {if let c=selected {store.use(c,paste:!cmd)};return true}
        if cmd && (code==18 || code==19) {
            if code==18 && store.compact {store.resizePreset(false)}
            store.listMode=code==19;preview=false;typing=false;return true
        }
        if typing {return false}
        if code==44 {store.panel?.enableKeyboard();typing=true;return true}
        guard let item=selected else{return false}
        switch code {
        case 123,124,125,126:
            let rows=visible
            if let idx=rows.firstIndex(where:{$0.id==item.id}) {choice=rows[max(0,min(rows.count-1,idx+([123,126].contains(code) ? -1:1)))].id}
        case 49:preview.toggle()
        case 35 where cmd:store.star(item)
        case 8 where cmd:store.use(item,paste:false)
        case 51 where cmd:store.items.removeAll{$0.id==item.id};store.save()
        default:return false
        }
        return true
    }
    var body:some View {
        VStack(alignment:.leading,spacing:store.compact ? 9:13){
            if store.compact {narrowHeader} else {
            HStack(spacing:11){
                HStack(spacing:9){
                    Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                    Image(systemName:"clipboard.fill").foregroundStyle(.teal).font(.title2)
                    Text("剪贴板").font(.title2.bold())
                    Text("\(visible.count)").foregroundStyle(.secondary)
                    Spacer(minLength:0)
                }.frame(maxWidth:.infinity,minHeight:27).overlay(PanelGrip(store:store))
                dockButton
                Menu {
                    Button("右侧窄栏"){store.spot = .right}
                    Button("窄版列表"){store.resizePreset(true)}
                    Button("恢复默认尺寸"){store.resizePreset(false)}
                    Divider()
                    ForEach([PanelSpot.top,.center,.bottom],id:\.self){s in
                        Button(s.rawValue){store.spot=s}
                    }
                }label:{Image(systemName:"arrow.up.and.down.and.arrow.left.and.right")}.fixedSize().help("面板位置")
                Picker("显示方式",selection:$store.listMode){
                    Text("卡片").tag(false)
                    Text("列表").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:116).help("⌘1 卡片  ·  ⌘2 列表")
                .onChange(of:store.listMode){preview=false;typing=false}
                TextField("搜索内容或来源应用   /",text:$query).textFieldStyle(.roundedBorder).frame(width:222).focused($typing).simultaneousGesture(TapGesture().onEnded{store.panel?.enableKeyboard();typing=true})
                Button{store.recording.toggle()}label:{Image(systemName:store.recording ? "pause.circle":"play.circle")}.help(store.recording ? "暂停记录":"开始记录")
                Button{manager.clipSettings()}label:{Image(systemName:"gearshape")}
                Button{store.panel?.orderOut(nil)}label:{Image(systemName:"xmark.circle")}
            }.buttonStyle(.plain)
            HStack(spacing:5){
                ForEach(["全部","收藏"]+ClipKind.allCases.map(\.rawValue),id:\.self){name in
                    Button{nameSelected(name)}label:{
                        Text(name).padding(.horizontal,12).padding(.vertical,5).foregroundStyle(tab==name ? Color.white:.primary).background(tab==name ? Color.teal:.clear,in:Capsule())
                    }.buttonStyle(.plain)
                }
            }
            }
            Group {
                if visible.isEmpty {
                    VStack(spacing:10){
                        Image(systemName:"square.stack").font(.largeTitle).foregroundStyle(.teal)
                        Text(!store.items.isEmpty ? "没有匹配的内容" : store.recording ? "复制文字、图片或文件后，卡片会出现在这里。":"已暂停记录。点击右上角播放按钮开始。")
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if preview,let item=selected {
                    ScrollView {content(item,large:true).frame(maxWidth:.infinity,alignment:.leading)}.padding(12).background(.background,in:RoundedRectangle(cornerRadius:12))
                } else {
                    ScrollViewReader{reader in
                        let rows=visible
                        let active=selected?.id
                        Group {
                            if store.compact || store.listMode {
                                ScrollView(.vertical){
                                    LazyVStack(spacing:3){
                                        ForEach(rows){c in entry(c,active:c.id==active).id(c.id)}
                                    }.padding(2)
                                }
                            } else {
                                ScrollView(.horizontal){
                                    LazyHStack(spacing:12){
                                        ForEach(rows){c in entry(c,active:c.id==active).id(c.id)}
                                    }.padding(3)
                                }
                            }
                        }
                        .onChange(of:active){if let active {reader.scrollTo(active)}}
                        .onChange(of:store.compact || store.listMode){if let active {DispatchQueue.main.async{reader.scrollTo(active)}}}
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            HStack{
                Text(store.message.isEmpty ? (store.compact ? (store.recording ? "双击输入":"暂停中") : store.recording ? "双击输入    空格预览    ⌘P 收藏    ⌘⌫ 删除" : "已暂停记录") : store.message).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let c=selected {
                    Button(store.compact ? "复制":"仅复制  ⌘↩"){store.use(c,paste:false)}
                    if store.target != nil {Button(store.compact ? "粘贴":"粘贴  ↩"){store.use(c,paste:true)}.buttonStyle(.borderedProminent)}
                }
            }
        }.padding(store.compact ? 14:18).background(.regularMaterial,in:RoundedRectangle(cornerRadius:21)).tint(.teal)
        .overlay(alignment:.bottomTrailing){Image(systemName:"line.3.horizontal").font(.system(size:12)).rotationEffect(.degrees(-45)).foregroundStyle(.secondary).padding(6).allowsHitTesting(false)}
        .onAppear{
            typing=false
            store.panel?.onShortcut={code,cmd in _=handleKey(code,cmd)}
            if let m=store.monitor {NSEvent.removeMonitor(m)}
            store.monitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown){key($0)}
        }
    }
    var dockButton:some View {
        Button{store.toggleRight()}label:{
            Image(systemName:"sidebar.right").foregroundStyle(store.spot == .right ? Color.teal:Color.primary)
                .frame(width:24,height:24).contentShape(Rectangle())
        }.help(store.spot == .right ? "返回原布局":"右侧窄栏")
    }
    var narrowHeader:some View {
        VStack(spacing:9){
            HStack(spacing:12){
                HStack{
                    Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                    Text("剪贴板").font(.headline)
                    Text("\(visible.count)").foregroundStyle(.secondary)
                    Spacer(minLength:0)
                }.frame(maxWidth:.infinity,minHeight:26).overlay(PanelGrip(store:store))
                dockButton
                Button{store.resizePreset(false)}label:{Image(systemName:"arrow.up.left.and.arrow.down.right")}.help("恢复宽版卡片")
                Button{store.recording.toggle()}label:{Image(systemName:store.recording ? "pause.circle":"play.circle")}
                Button{manager.clipSettings()}label:{Image(systemName:"gearshape")}
                Button{store.panel?.orderOut(nil)}label:{Image(systemName:"xmark.circle")}
            }.buttonStyle(.plain)
            HStack{
                TextField("搜索内容或来源",text:$query).textFieldStyle(.roundedBorder).focused($typing).simultaneousGesture(TapGesture().onEnded{store.panel?.enableKeyboard();typing=true})
                Menu(tab){
                    ForEach(["全部","收藏"]+ClipKind.allCases.map(\.rawValue),id:\.self){name in
                        Button(name){nameSelected(name)}
                    }
                }.frame(width:82)
            }
        }
    }
    func narrowRow(_ c:DeskClip,active:Bool)->some View{
        HStack(spacing:9){
            Group {
                if let data=c.png,let img=NSImage(data:data) {Image(nsImage:img).resizable().scaledToFill()}
                else {Image(systemName:c.kind.icon).foregroundStyle(c.kind.tint)}
            }.frame(width:32,height:32).background(c.kind.tint.opacity(0.11)).clipShape(RoundedRectangle(cornerRadius:8))
            VStack(alignment:.leading,spacing:4){
                Text(String(c.text.prefix(140)).components(separatedBy:.newlines).joined(separator:" ")).lineLimit(1)
                HStack(spacing:5){
                    Text(c.source.isEmpty ? c.kind.rawValue:c.source).lineLimit(1)
                    Text("·")
                    Text(c.date,style:.time).fixedSize()
                }.font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            if let data=c.png {Button{if let img=NSImage(data:data){store.panel?.orderOut(nil);manager.tools.pin(img)}}label:{Image(systemName:"pin")}.buttonStyle(.plain).background(HistoryHit().padding(-4))}
            Button{store.star(c)}label:{Image(systemName:c.favorite ? "star.fill":"star").foregroundStyle(c.favorite ? Color.orange:.secondary)}.buttonStyle(.plain).background(HistoryHit().padding(-4))
        }.padding(.horizontal,9).frame(height:54)
        .background(active ? Color.teal.opacity(0.13):Color.primary.opacity(0.03),in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(active ? Color.teal:Color.clear))
    }
    func nameSelected(_ n:String){tab=n;choice=nil;typing=false;preview=false}
    @ViewBuilder func content(_ c:DeskClip,large:Bool)->some View {
        if let data=c.png,let image=NSImage(data:data) {
            Image(nsImage:image).resizable().scaledToFit().frame(maxHeight:large ? 600:90)
        } else if c.kind == .color,let value=Int(c.text.trimmingCharacters(in:.whitespacesAndNewlines).dropFirst(),radix:16){
            HStack{RoundedRectangle(cornerRadius:10).fill(Color(red:Double(value>>16)/255,green:Double((value>>8)&255)/255,blue:Double(value&255)/255)).frame(width:58,height:58);Text(c.text).monospaced()}
        } else {
            Text(large ? c.text:String(c.text.prefix(210))).font(c.kind == .code ? .system(size:12,design:.monospaced):.body).lineLimit(large ? nil:4).multilineTextAlignment(.leading)
        }
    }
    func card(_ c:DeskClip,active:Bool)->some View{
        VStack(alignment:.leading,spacing:0){
            HStack{
                Label(c.kind.rawValue,systemImage:c.kind.icon).bold()
                Spacer()
                Button{store.star(c)}label:{Image(systemName:c.favorite ? "star.fill":"star")}.buttonStyle(.plain).background(HistoryHit().padding(-4))
            }.padding(10).foregroundStyle(.white).background(c.kind.tint.gradient)
            content(c,large:false).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading).padding(.horizontal,12)
            HStack{
                Text(c.source).lineLimit(1);Spacer()
                if let data=c.png {Button("贴图"){if let img=NSImage(data:data){store.panel?.orderOut(nil);manager.tools.pin(img)}}.background(HistoryHit().padding(-4))}
                Text(c.date,style:.time)
            }.font(.caption).foregroundStyle(.secondary).padding(9)
        }.frame(width:216,height:159).background(.background).clipShape(RoundedRectangle(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(active ? Color.teal:Color.clear,lineWidth:2))
    }
    func listRow(_ c:DeskClip,active:Bool)->some View{
        HStack(spacing:11){
            Group{
                if let png=c.png,let img=NSImage(data:png){
                    Image(nsImage:img).resizable().scaledToFill()
                } else {
                    Image(systemName:c.kind.icon).foregroundStyle(c.kind.tint)
                }
            }.frame(width:30,height:30).background(c.kind.tint.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius:7))
            Text(c.kind.rawValue).foregroundStyle(c.kind.tint).font(.callout.weight(.medium)).frame(width:34)
            Text(String(c.text.prefix(250)).components(separatedBy:.newlines).joined(separator:" ")).lineLimit(1).truncationMode(.tail).frame(maxWidth:.infinity,alignment:.leading)
            if let png=c.png {Button("贴图"){if let img=NSImage(data:png){store.panel?.orderOut(nil);manager.tools.pin(img)}}.controlSize(.small).background(HistoryHit().padding(-4))}
            Text(c.source).foregroundStyle(.secondary).lineLimit(1).frame(width:100,alignment:.trailing)
            Text(c.date,style:.time).foregroundStyle(.secondary).monospacedDigit().frame(width:78,alignment:.trailing)
            Button{store.star(c)}label:{Image(systemName:c.favorite ? "star.fill":"star").foregroundStyle(c.favorite ? Color.orange:.secondary)}.buttonStyle(.plain).background(HistoryHit().padding(-4))
        }.padding(.horizontal,11).frame(height:44)
        .background(active ? Color.teal.opacity(0.14):Color.primary.opacity(0.025),in:RoundedRectangle(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).stroke(active ? Color.teal:Color.clear))
    }
    func entry(_ c:DeskClip,active:Bool)->some View{
        Group {
            if store.compact {narrowRow(c,active:active)} else if store.listMode {listRow(c,active:active)} else {card(c,active:active)}
        }.contentShape(Rectangle())
        .background(HistoryHit(id:c.id){paste in
            if paste {
                if let testAction {testAction(c.id,true)} else {store.use(c,paste:true)}
            } else {
                choice=c.id;typing=false;testAction?(c.id,false)
            }
        })
        .contextMenu{
            if store.target != nil {Button("粘贴到原应用"){store.use(c,paste:true)}}
            Button("仅复制"){store.use(c,paste:false)}
            if let data=c.png {
                Button("识别文字…"){if let image=NSImage(data:data){store.panel?.orderOut(nil);ReadImage.fromImage(image,qr:false)}}
                Button("识别二维码…"){if let image=NSImage(data:data){store.panel?.orderOut(nil);ReadImage.fromImage(image,qr:true)}}
            } else if c.urls.isEmpty {
                Button("编辑并保存为话术…"){store.savePhrase(c.text)}
                if store.target != nil {
                    Button("合并换行后粘贴"){
                        var clean=c
                        clean.text=c.text.components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty}.joined(separator:" ")
                        store.use(clean,paste:true)
                    }
                }
            }
            Button("预览"){choice=c.id;preview=true}
            Button(c.favorite ? "取消收藏":"收藏"){store.star(c)}
            Button("删除",role:.destructive){store.items.removeAll{$0.id==c.id};store.save()}
        }
    }
}

struct HistorySettings:View {
    @ObservedObject var store:HistoryStore
    @State var clear=false
    @State var feedback=""
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack{
                Text("剪贴板").font(.title2.bold());Spacer()
                Button("快捷键"){manager.page=3}
                Button("打开历史"+manager.keys.suffix(.history)){manager.openHistory()}.buttonStyle(.borderedProminent)
            }
            VStack(alignment:.leading,spacing:15){
                HStack{
                    Image(systemName:"clipboard.fill").font(.title).foregroundStyle(.white).frame(width:48,height:48).background(.teal.gradient,in:RoundedRectangle(cornerRadius:13))
                    VStack(alignment:.leading,spacing:4){
                        Text(store.recording ? "正在记录":"已暂停记录").font(.headline)
                        Text("\(store.items.count) 条历史  ·  \(store.items.filter{$0.favorite}.count) 条收藏").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("记录新内容",isOn:$store.recording).toggleStyle(.switch)
                }
                Divider()
                HStack{
                    Text("面板位置")
                    Spacer()
                    Picker("面板位置",selection:$store.spot){
                        ForEach(PanelSpot.allCases,id:\.self){p in Text(p.rawValue).tag(p)}
                    }.labelsHidden().pickerStyle(.segmented).frame(width:340)
                }
                HStack{
                    Text("拖动标题移动，拖动边框缩放。").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("窄版列表"){store.resizePreset(true)}
                    Button("恢复默认尺寸"){store.resizePreset(false)}
                }
                HStack{
                    Text("普通记录保留时间");Spacer()
                    Picker("",selection:$store.days){ForEach([1,7,30,90],id:\.self){Text("\($0) 天").tag($0)}}.frame(width:110)
                    Button("清理未收藏…"){clear=true}
                }
                Text("仅在本机加密保存。最多 300 条、合计 64 MB，单条上限 10 MB。收藏不按天清除。").font(.caption).foregroundStyle(.secondary)
            }.panelStyle()
            HStack{
                Button("新增话术…"){store.savePhrase()}
                Button{plain()}label:{Label("转为纯文本",systemImage:"textformat")}
                Button{manager.tools.clipboard()}label:{Label("图片贴图",systemImage:"pin")}
                Spacer()
                Text(feedback).foregroundStyle(.secondary)
            }.panelStyle()
            VStack(alignment:.leading,spacing:10){
                HStack{
                    Label("忽略应用",systemImage:"eye.slash").font(.headline)
                    Spacer();Button("添加应用…"){store.exclude()}
                }
                Text("跳过标记为敏感或临时的内容。未标记的密码仍可能被记录，建议添加常用密码管理器。").font(.callout).foregroundStyle(.secondary)
                ScrollView{
                    VStack{
                        ForEach(store.ignored,id:\.self){id in
                            HStack{Text(id);Spacer();Button("移除"){store.ignored.removeAll{$0==id}}}
                        }
                    }
                }.frame(height:48)
            }.panelStyle()
            Text(store.message.isEmpty ? "历史面板内按 / 搜索，空格预览，双击或回车输入到原光标，⌘ 回车仅复制。":store.message).foregroundStyle(.secondary)
            Spacer()
        }.alert("清理所有未收藏的记录？",isPresented:$clear){
            Button("取消",role:.cancel){}
            Button("清理",role:.destructive){store.items.removeAll{!$0.favorite};store.save()}
        }
    }
    func plain(){
        guard let c=DeskClip.read(.general),c.png==nil,c.urls.isEmpty else{feedback="请先复制普通文字";return}
        feedback=c.write(.general) ? "已转换":"复制失败"
        store.stamp=NSPasteboard.general.changeCount
    }
}

func testHistory(){
    let s=HistoryStore()
    let c=DeskClip(kind:.text,text:"Test")
    s.add(c);s.star(c);s.add(DeskClip(kind:.text,text:"Test"))
    precondition(s.items.count==1 && s.items[0].favorite)
    s.add(DeskClip(kind:.code,text:"let i = 9",date:.distantPast))
    s.prune();precondition(s.items.count==1)
    precondition(s.matching("收藏","tes").count==1 && s.matching("图片","").isEmpty)
    let isolated=NSPasteboard.withUniqueName()
    defer {isolated.releaseGlobally()}
    let file=DeskClip(kind:.file,text:"app",urls:[Bundle.main.bundleURL])
    precondition(file.write(isolated) && DeskClip.read(isolated)?.kind == .file)
    let image=NSImage(size:NSSize(width:8,height:8),flipped:false){r in NSColor.red.setFill();r.fill();return true}
    isolated.clearContents()
    precondition(isolated.writeObjects([image]) && DeskClip.read(isolated)?.kind == .image)
    print("PASS search, files, image, concealed, private pasteboard")
    let k=SymmetricKey(size:.bits256)
    let data=try! HistoryVault.seal(s.items,k)
    let test=try! HistoryVault.open(data,k)
    precondition(test[0].text==c.text && test[0].favorite)
    precondition((try? HistoryVault.open(data,SymmetricKey(size:.bits256))) == nil)
    precondition(ClipKind.classify("#BBAAFF") == .color && ClipKind.classify("let foo = 3") == .code)
    print("PASS history dedup, favorite, expiry, authenticated encryption, types")
}
