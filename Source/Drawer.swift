import SwiftUI

enum DrawerScope:String,CaseIterable {
    case all = "全部", folded = "折叠区", outside = "屏幕外"
    func includes(_ zone:Zone)->Bool {self != .folded || zone == .folded}
}

struct Entry: Identifiable {
    let id:CGWindowID
    let rect:CGRect
    var name:String
    var icon:NSImage?
    var element:AXUIElement?
    var captured = false
    var pid:pid_t = 0
    var owner:NSRunningApplication?
    var sourceID:String?
    var axID = ""
    var rawTitle = ""
    var axOnly = false
    static func hidden(_ r:CGRect, row:CGRect, screens:[CGRect]) -> Bool {
        r.width >= 5 && r.width < 450 && abs(r.height-row.height)<3 &&
        abs(r.minY-row.minY)<2 && !screens.contains(where:{$0.contains(CGPoint(x:r.midX,y:r.midY))})
    }
}

extension Manager {
    func entries(all:Bool = false) -> [Entry] {
        guard let list = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]],
              let frame = control.button?.window?.frame,let top = NSScreen.screens.first?.frame.maxY else {return []}
        let row = CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height)
        let screens = NSScreen.screens.map { CGDisplayBounds(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value) }
        let mine = ([control,divider,deep] + Array(badges.values)).compactMap{$0?.button?.window?.frame.midX}
        let apps = NSWorkspace.shared.runningApplications
        var found = [Entry]()
        for d in list {
            guard d["kCGWindowLayer"] as? Int == 25,
                  let bounds = d["kCGWindowBounds"] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation:bounds),
                  Entry.hidden(r,row:row,screens:all ? [] : screens),
                  !mine.contains(where:{abs($0-r.midX)<2}),
                  let id = d["kCGWindowNumber"] as? UInt32,
                  let pid = d["kCGWindowOwnerPID"] as? Int32, pid != getpid(),
                  !found.contains(where:{$0.rect == r}) else {continue}
            let app = NSRunningApplication(processIdentifier:pid)
            let proxy = app?.bundleIdentifier == "com.apple.controlcenter"
            let title = d["kCGWindowName"] as? String ?? ""
            let owner = proxy ? resolve(title,apps:apps) : app
            let label = owner?.localizedName != nil ? owner!.localizedName! : title.hasPrefix("Item-") || title.isEmpty ? owner?.localizedName ?? "" : title
            found.append(Entry(id:id,rect:r,name:label,icon:owner?.icon,pid:pid,sourceID:proxy ? nil : owner?.bundleIdentifier,rawTitle:title))
        }
        return found.sorted{$0.rect.minX < $1.rect.minX}
    }
    func showDrawer(_ scope:DrawerScope = .all){
        guard let b = control.button else {return}
        if drawer.isShown {
            let same = currentScope == scope
            drawer.performClose(nil)
            if same {return}
        }
        currentScope = scope
        timer?.invalidate()
        if drawer.usePanel {
            drawer.openPanel(b,scope)
            return
        }
        self.drawer.popover=NSPopover()
        let drawer = self.drawer.popover
        drawer.animates = false
        drawer.behavior = .transient
        drawer.delegate = self
        let host = NSHostingController(rootView:Drawer(m:self,scope:scope))
        host.sizingOptions = [.preferredContentSize,.intrinsicContentSize]
        drawer.contentViewController = host
        drawer.contentSize = host.view.fittingSize
        drawer.show(relativeTo:b.bounds,of:b,preferredEdge:.minY)
    }
    @objc func openGrid(){
        guard let b=control.button else{return}
        drawer.performClose(nil)
        currentScope = .all
        timer?.invalidate()
        drawer.openPanel(b,.all)
    }
    @objc func listHidden(){showDrawer()}
}
final class GridPanel:NSPanel {
    override var canBecomeKey:Bool {true}
    override func resignKey(){super.resignKey();if isVisible {orderOut(nil);manager.schedule()}}
    override func cancelOperation(_ sender:Any?){manager.drawer.performClose(nil)}
}

final class IconDrawer {
    var popover=NSPopover()
    var panel:GridPanel?
    var usePanel:Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 || CommandLine.arguments.contains("--grid-panel")
    }
    var isShown:Bool {popover.isShown || panel?.isVisible == true}
    var contentSize:NSSize {panel?.frame.size ?? popover.contentSize}
    var contentViewController:NSViewController? {panel?.contentViewController ?? popover.contentViewController}
    func performClose(_ sender:Any?) {
        if popover.isShown {popover.performClose(sender)}
        if let panel {panel.orderOut(nil);self.panel=nil;manager.schedule()}
    }
    func openPanel(_ button:NSStatusBarButton,_ scope:DrawerScope){
        guard let screen=button.window?.screen ?? NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else{return}
        let area=screen.visibleFrame.insetBy(dx:8,dy:6)
        let width:CGFloat=385,height=min(620,area.height)
        let x=button.window?.frame.midX ?? NSEvent.mouseLocation.x
        let rect=CGRect(x:min(max(area.minX,x-width/2),area.maxX-width),y:area.maxY-height,width:width,height:height)
        let w=GridPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let host=NSHostingController(rootView:ScrollView {Drawer(m:manager,scope:scope)}
            .frame(width:width,height:height).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18)))
        host.sizingOptions=[]
        w.contentViewController=host
        w.isOpaque=false;w.backgroundColor = .clear;w.level = .popUpMenu
        w.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        w.isReleasedWhenClosed=false;w.hidesOnDeactivate=false
        panel=w
        w.setFrame(rect,display:true)
        w.makeKeyAndOrderFront(nil)
    }
}

extension Manager:NSPopoverDelegate {
    func popoverDidClose(_ notification:Notification){(notification.object as? NSPopover)?.contentViewController = nil;schedule()}
}
func axValue(_ element:AXUIElement,_ attribute:String)->CFTypeRef? {
    var value:CFTypeRef?
    AXUIElementCopyAttributeValue(element,attribute as CFString,&value)
    return value
}
struct Drawer:View {
    @ObservedObject var m:Manager
    @State var rows = [Entry]()
    @State var capture = CGPreflightScreenCaptureAccess()
    @State var ax = AXIsProcessTrusted()
    @State var loading = true
    @State var scope = DrawerScope.all
    @State var cycle = 0
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack {
                Picker("",selection:$scope){
                    ForEach(DrawerScope.allCases,id:\.self){item in Text(item.rawValue).tag(item)}
                }.labelsHidden().pickerStyle(.segmented).frame(width:194).onChange(of:scope){m.currentScope=scope;cycle += 1}
                Text("\(rows.count)").foregroundStyle(.secondary)
                if !loading && !rows.isEmpty { Text("应用图标 \(rows.filter{$0.icon != nil}.count)").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if loading {ProgressView().controlSize(.small)}
                Button {cycle += 1} label:{Image(systemName:"arrow.clockwise")}.buttonStyle(.plain).help("刷新")
            }
            if rows.isEmpty {
                Text(loading ? "正在检查菜单栏…" : (scope == .folded ? "折叠区为空。按住 ⌘ 将图标拖到单线左侧。":"没有检测到匹配图标")).foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:65)
            } else {
                ScrollView {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:5),spacing:8) {
                        ForEach(Array(rows.enumerated()),id:\.element.id){ index,item in
                            tile(item,index)
                        }
                    }
                }.frame(height:min(435,CGFloat((rows.count+4)/5)*71))
                if !ax {
                    Button("允许辅助功能以直接操作图标…"){
                        m.drawer.performClose(nil)
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                    }.buttonStyle(.link)
                }
                Text(ax ? "单击打开，双击进入布局和退出选项。" : "操作图标需允许辅助功能。").font(.caption).foregroundStyle(.secondary)
            }
            if !ax && rows.isEmpty {
                Button("允许辅助功能以识别菜单栏图标…"){
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                }
            }
            Divider()
            HStack{
                Button("图标布局"){m.openPins()}
                Button("快捷开关"){m.openQuick()}
                Button {m.openTools()} label:{Image(systemName:"square.grid.2x2")}.help("效率工具")

                Spacer()
                Button(m.mode == .folded ? "全部展开":"折叠"){m.drawer.performClose(nil);if m.mode == .folded {m.reveal()} else {m.toggle()}}
            }
        }.padding(16).frame(width:385).task(id:cycle){await refresh()}
        .onReceive(Timer.publish(every:2,on:.main,in:.common).autoconnect()){_ in
            guard !smoke,!loading else{return}
            if ax != AXIsProcessTrusted() || capture != CGPreflightScreenCaptureAccess() {cycle += 1}
        }
    }
    func tile(_ item:Entry,_ index:Int)->some View {
        let title = item.display
        return Group {
                                VStack(spacing:4){
                                    Group {
                                        if let icon = item.icon {Image(nsImage:icon).renderingMode(.original).resizable().scaledToFit()}
                                        else {Image(systemName:"menubar.rectangle").foregroundStyle(.secondary)}
                                    }.frame(width:44,height:29).padding(.horizontal,5)
                                    Text(title).font(.caption2).lineLimit(1).truncationMode(.middle)
                                }.frame(maxWidth:.infinity).padding(.vertical,6).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:9))
                            }.contentShape(Rectangle())
                            .gesture(TapGesture(count:2).exclusively(before:TapGesture(count:1)).onEnded{ action in
                                switch action {
                                case .first: m.selectItem(item)
                                case .second: m.operate(item)
                                }
                            })
                            .accessibilityAddTraits(.isButton).accessibilityAction{m.operate(item)}
                            .help(title + (item.name.isEmpty || item.name == title ? "" : " · "+item.name) + (item.element == nil ? " · 模拟点击":" · 打开菜单")).contextMenu {
                                if !item.axOnly,let key = item.key {Button(m.pins[key] == nil ? "折叠时显示副本":"取消显示副本"){m.setPinned(item,m.pins[key] == nil)}}
                                Button("移到始终显示"){m.relocate(item,.visible)}.disabled(item.axOnly)
                                Button("图标布局…"){m.selectItem(item)}
                                Button("退出「"+item.display+"」…"){m.requestQuit(item)}.disabled(item.quitTarget == nil)
                                Divider()
                                Button("显示菜单"){m.operate(item,.menu)}
                                Button("模拟左键"){m.operate(item,.left)}
                                Button("模拟右键"){m.operate(item,.right)}
                                Button("系统点击"){m.operate(item,.session)}
                                Divider()
                                Button("展开菜单栏"){m.drawer.performClose(nil);m.reveal()}
                            }

    }
    @MainActor func refresh() async {
        loading = true
        capture = CGPreflightScreenCaptureAccess();ax = AXIsProcessTrusted()
        rows = m.entries(all:scope != .outside).filter{scope.includes(m.zone($0))}
        if ax && !smoke {
            let initial = rows
            let top=NSScreen.screens.first?.frame.maxY ?? 0
            let frame=m.control.button?.window?.frame
            let rowY=frame.map{top-$0.midY} ?? 16
            let result = await Task.detached {matchExtras(initial,supplementAt:rowY)}.value
            guard !Task.isCancelled else {return}
            let screens=NSScreen.screens.map{$0.frame}
            rows = result.filter { item in
                guard item.axOnly else{return true}
                return scope.includes(m.zone(item)) && (scope != .outside || !screens.contains{$0.contains(CGPoint(x:item.rect.midX,y:top-item.rect.midY))})
            }.sorted{$0.rect.minX<$1.rect.minX}
        }
        for i in rows.indices {
            if let app = rows[i].owner, let icon = app.icon ?? app.bundleURL.map({NSWorkspace.shared.icon(forFile:$0.path)}) {
                rows[i].icon = icon
            }
        }
        if !smoke {
            prefs.set("pid=\(getpid()) capture=\(capture) ax=\(ax) scope=\(scope.rawValue) matched=\(rows.filter{$0.element != nil}.count) windows=\(rows.count) images=\(rows.filter{$0.captured}.count) appOnly=\(rows.filter{!$0.captured && $0.icon != nil}.count)",forKey:"IconCheck")
        }
        rows.removeAll { item in
            if scope != .outside {return false}
            guard let key = item.key, let frame = m.badges[key]?.button?.window?.frame else {return false}
            return NSScreen.screens.contains{$0.frame.contains(CGPoint(x:frame.midX,y:frame.midY))}
        }
        loading = false
    }
}

// A captured window can exist but contain nothing except transparent pixels.
func hasContent(_ image:CGImage) -> Bool {
    let w = min(160,image.width), h = min(64,image.height)
    guard w>2,h>2 else {return false}
    var buf = [UInt8](repeating:0,count:w*h*4)
    return buf.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return false}
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        for i in 4..<raw.count where abs(Int(raw[i])-Int(raw[i%4]))>32 {return true}
        return false
    }
}
func resolve(_ title:String, apps:[NSRunningApplication]) -> NSRunningApplication? {
    let id = title.lowercased()
    guard id.count >= 3, !id.hasPrefix("item-") else {return nil}
    let candidates = apps.filter { app in
        guard let bid = app.bundleIdentifier?.lowercased() else {return false}
        return id == bid || id.hasPrefix(bid+".") || app.localizedName?.lowercased() == id || bid.split(separator:".").last.map{String($0)==id} == true
    }
    if let exact = candidates.first {return exact}
    let parts = id.split(separator:".")
    guard parts.count >= 3 else {return nil}
    let matched = apps.filter { app in
        guard let bundle = app.bundleIdentifier?.lowercased(), !bundle.hasPrefix("com.apple.") else {return false}
        return bundle.split(separator:".").starts(with:parts.prefix(2))
    }
    return matched.count == 1 ? matched[0] : nil
}
