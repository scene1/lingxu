import SwiftUI

enum Zone:Int,CaseIterable {
    case visible, folded, deep
    var title:String {["始终显示","折叠隐藏","深度隐藏"][rawValue]}
    var symbol:String {["eye","rectangle.compress.vertical","eye.slash"][rawValue]}
}
extension Entry {
    var display:String {
        if owner?.bundleIdentifier=="com.apple.controlcenter",!name.isEmpty {return String(name.prefix(36))}
        return owner?.localizedName ?? (name.isEmpty ? "菜单栏项目" : name)
    }
}

extension Manager {
    func zone(_ entry:Entry)->Zone {
        if let deepX = deep?.button?.window?.frame.midX,entry.rect.midX < deepX {return .deep}
        return entry.rect.midX < (divider.button?.window?.frame.midX ?? 0) || entry.rect.maxX < 0 ? .folded : .visible
    }
    func selectItem(_ item:Entry) {
        drawer.performClose(nil)
        chosen = item.id
        settings()
    }
    func refreshLayout(){
        revision += 1
        let token = revision
        loadingLayout = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:300_000_000)
            guard revision == token else {return}
            var rows = entries(all:true)
            let initial = rows
            if AXIsProcessTrusted(){rows = await Task.detached{matchExtras(initial)}.value}
            guard revision == token else {return}
            layoutItems = rows
            if !rows.contains(where:{$0.id == chosen}) {chosen = rows.first(where:{$0.quitTarget != nil})?.id ?? rows.first?.id}
            foreign = barWindows().contains{$0.rect.width > 500 && $0.rect.height <= 60 && abs($0.rect.midX-(divider.button?.window?.frame.midX ?? 0))>3 && abs($0.rect.midX-(deep?.button?.window?.frame.midX ?? 0))>3}
            loadingLayout = false
        }
    }
    func barWindows()->[Entry] {
        let list = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] ?? []
        guard let frame = control.button?.window?.frame, let top = NSScreen.screens.first?.frame.maxY else {return []}
        return list.compactMap{ d in
            guard d["kCGWindowLayer"] as? Int == 25,
                  let b = d["kCGWindowBounds"] as? NSDictionary,let r = CGRect(dictionaryRepresentation:b),
                  abs(r.minY-(top-frame.maxY))<2,abs(frame.height-r.height)<3,
                  let id = d["kCGWindowNumber"] as? UInt32,let pid = d["kCGWindowOwnerPID"] as? Int32 else {return nil}
            return Entry(id:id,rect:r,name:"",pid:pid)
        }
    }
    func anchor(_ status:NSStatusItem?) -> Entry? {
        guard let f = status?.button?.window?.frame else {return nil}
        return barWindows().first{abs($0.rect.midX-f.midX)<1.5 && abs($0.rect.width-f.width)<2}
    }
    func relocate(_ item:Entry,_ target:Zone,neighbor:Entry? = nil,after:Bool = false){
        guard !moving else {return}
        chosen = item.id
        drawer.performClose(nil)
        if window?.isVisible != true {settings()}
        page = 0
        guard AXIsProcessTrusted() else {report = "请在权限页面允许辅助功能。";return}
        if target == .deep && deep == nil {changeExtra(true)}
        if let key = item.key,pins[key] != nil {unpin(key)}
        reveal()
        moving = true
        report = "正在移动「"+item.display+"」，请稍候。"
        Task { @MainActor in
            try? await Task.sleep(nanoseconds:550_000_000)
            let success = await shift(item,target,neighbor:neighbor,after:after)
            moving = false
            prefs.set(success,forKey:"MoveVerified")
            if success {
                report = "已确认「"+item.display+"」位于"+target.title+"区。"
            } else {
                report = "原图标未移到目标区。请先展开其他工具，再按住 ⌘ 拖动原图标，或使用常驻副本。"
            }
            refreshLayout()
        }
    }
    @MainActor func shift(_ item:Entry,_ target:Zone,neighbor:Entry? = nil,after:Bool = false) async -> Bool {
        guard AXIsProcessTrusted() else {return false}
        let startCursor = CGEvent(source:nil)?.location
        defer { if let p = startCursor { CGWarpMouseCursorPosition(p) } }
        for attempt in 0...2 {
            let right = neighbor == nil ? target == .visible : after
            let reference = neighbor == nil ? anchor(target == .deep ? deep : (target == .visible ? control : divider)) : barWindows().first{$0.id == neighbor?.id && $0.pid == neighbor?.pid}
            func correctlyPlaced(_ r:Entry)->Bool {
                if zone(r) != target {return false}
                if target == .visible && !NSScreen.screens.contains(where:{$0.frame.minX <= r.rect.midX && $0.frame.maxX >= r.rect.midX}) {return false}
                guard let neighbor else {return true}
                guard let end = barWindows().first(where:{$0.id==neighbor.id}) else {return false}
                return abs(right ? r.rect.minX-end.rect.maxX : r.rect.maxX-end.rect.minX) < 4
            }
            guard let source = barWindows().first(where:{$0.id == item.id && $0.pid == item.pid}),
                  let destination = reference,
                  source.id != destination.id, NSEvent.pressedMouseButtons == 0 else {return false}
            let visible = NSScreen.screens.contains{$0.frame.minX <= source.rect.midX && $0.frame.maxX >= source.rect.midX}
            if correctlyPlaced(source) {return true}
            let end = CGPoint(x:right ? destination.rect.maxX-2 : destination.rect.minX+2,y:destination.rect.midY)
            guard NSScreen.screens.contains(where:{$0.frame.minX < end.x && $0.frame.maxX > end.x}) else {return false}
            let start = CGPoint(x:source.rect.midX,y:source.rect.midY)
            let input = CGEventSource(stateID:.hidSystemState)
            func event(_ type:CGEventType,_ point:CGPoint,_ entry:Entry)->CGEvent? {
                guard let ev = CGEvent(mouseEventSource:input,mouseType:type,mouseCursorPosition:point,mouseButton:.left) else {return nil}
                ev.flags = type == .leftMouseUp ? [] : .maskCommand
                ev.setIntegerValueField(.eventTargetUnixProcessID,value:Int64(source.pid))
                ev.setIntegerValueField(.mouseEventClickState,value:1)
                for field in [CGEventField.mouseEventWindowUnderMousePointer,.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,CGEventField(rawValue:51)!] {
                    ev.setIntegerValueField(field,value:Int64(entry.id))
                }
                return ev
            }
            guard let down = event(.leftMouseDown,start,source),let up = event(.leftMouseUp,end,destination) else {return false}
            func send(_ e:CGEvent) {
                if attempt == 0 {e.postToPid(source.pid)} else {e.post(tap:.cgSessionEventTap)}
            }
            if visible && attempt == 2 {CGWarpMouseCursorPosition(start)}
            send(down)
            try? await Task.sleep(nanoseconds:110_000_000)
            if attempt != 1 {
                if let drag = event(.leftMouseDragged,CGPoint(x:start.x+6,y:start.y),source){send(drag)}
                try? await Task.sleep(nanoseconds:50_000_000)
                if let drag = event(.leftMouseDragged,end,destination){send(drag)}
                try? await Task.sleep(nanoseconds:90_000_000)
            }
            send(up)
            try? await Task.sleep(nanoseconds:430_000_000)
            if let result = barWindows().first(where:{$0.id == source.id && $0.pid == source.pid}), correctlyPlaced(result) {return true}
        }
        return false
    }
}

struct PanelSettings:View {
    @ObservedObject var m:Manager
    @State private var search = ""
    let teal = Color(red:0.04,green:0.5,blue:0.46)
    var body:some View {
        HStack(spacing:0){
            VStack(alignment:.leading,spacing:7){
                HStack{
                    Image(systemName:"rectangle.topthird.inset.filled").font(.title).foregroundStyle(teal)
                    Text("灵序").font(.title2.bold())
                }.padding(.bottom,5)
                ForEach([0,1,5,4,3,2],id:\.self){ i in
                    Button {m.page=i;if i == 0 {m.refreshLayout()}} label:{
                        Label(["图标布局","效率工具","系统权限","全局快捷键","快捷开关","剪贴板"][i],systemImage:["rectangle.3.group","square.grid.2x2","lock.shield","keyboard","slider.horizontal.3","clipboard"][i])
                            .frame(maxWidth:.infinity,alignment:.leading).padding(8).contentShape(Rectangle())
                    }.buttonStyle(.plain).background(m.page == i ? teal.opacity(0.16):.clear,in:RoundedRectangle(cornerRadius:9))
                }
                Divider().padding(.vertical,10)
                Picker("",selection:$m.expansion){
                    Text("展开并列出全部").tag(0)
                    Text("展开所有分区").tag(1)
                    Text("只展开普通区").tag(2)
                }.labelsHidden().help("折叠快捷键和右键菜单的展开方式")
                Text("自动折叠").foregroundStyle(.secondary).padding(.top,6)
                Picker("",selection:$m.delay){
                    Text("手动").tag(0)
                    ForEach([5,10,15,30,60],id:\.self){Text("\($0) 秒").tag($0)}
                }.labelsHidden().frame(maxWidth:.infinity).onChange(of:m.delay){prefs.set(m.delay,forKey:"delay");m.holding=false;m.schedule()}
                Text("主按钮样式").foregroundStyle(.secondary).padding(.top,8)
                Picker("",selection:$m.style){
                    Text("箭头").tag(0); Text("圆点").tag(1); Text("矩形").tag(2)
                }.labelsHidden().onChange(of:m.style){prefs.set(m.style,forKey:"style");m.apply(m.mode)}
                Divider().padding(.vertical,10)
                Toggle("深藏分区",isOn:Binding(get:{m.extra},set:{m.changeExtra($0);m.refreshLayout()})).toggleStyle(.switch).controlSize(.small)
                Toggle("登录启动",isOn:Binding(get:{m.launch},set:m.login)).toggleStyle(.switch).controlSize(.small)
                if !m.notice.isEmpty {Text(m.notice).font(.caption).foregroundStyle(.orange)}
                Spacer()
                Button("展开全部"){m.reveal();m.refreshLayout()}.padding(.bottom,7)
                Button("退出灵序"){m.quit()}.buttonStyle(.plain).foregroundStyle(.secondary)
                Text("版本 3.7.3").foregroundStyle(.tertiary).font(.caption)
            }.padding(17).frame(width:162).background(.thinMaterial)
            Divider()
            VStack(alignment:.leading,spacing:14){
                if m.page == 0 {layout}
                else if m.page == 1 {ToolPage(keys:m.keys,box:m.tools)}
                else if m.page == 5 {HistorySettings(store:m.clips)}
                else if m.page == 4 {QuickView(store:m.switches,box:m.tools,compact:false)}
                else if m.page == 3 {KeySettings(keys:m.keys)}
                else { permissions }
            }.padding(22).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.frame(width:858,height:644).background(Color(nsColor:.windowBackgroundColor)).tint(teal)
    }
    var layout:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack{
                Text("图标布局").font(.title2.bold())
                if m.loadingLayout || m.moving {ProgressView().controlSize(.small)}
                Spacer()
                TextField("搜索应用",text:$search).textFieldStyle(.roundedBorder).frame(width:155)
                Button {m.refreshLayout()} label:{Image(systemName:"arrow.clockwise")}.help("刷新")
            }
            Text("箭头展开或折叠顶部，「▾」看全部，「｜」看折叠区。按住 ⌘ 拖动图标，单线右侧常显。").foregroundStyle(.secondary)
            if m.foreign {Label("检测到其他折叠分隔线。移动受阻时，请先展开其他菜单栏工具。",systemImage:"exclamationmark.triangle").foregroundStyle(.orange).font(.callout)}
            ScrollView {
                VStack(spacing:10){
                    ForEach(Zone.allCases,id:\.self){ z in section(z) }
                }
            }
            if let item = m.layoutItems.first(where:{$0.id == m.chosen}) {
                detail(item)
            }
            HStack{
                Text(m.report.isEmpty ? "也可按住 ⌘ 在系统菜单栏直接拖动。" : m.report).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Spacer()
                Button("完成并折叠"){m.finish()}.buttonStyle(.borderedProminent).disabled(m.moving)
            }
        }
    }
    func section(_ z:Zone)->some View{
        let rows = m.layoutItems.filter{m.zone($0) == z && (search.isEmpty || $0.display.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search))}
        return VStack(alignment:.leading,spacing:8){
            HStack{
                Label(z.title,systemImage:z.symbol).bold()
                Text("\(rows.count)").foregroundStyle(.secondary)
                Spacer()
                Text(["保留在菜单栏","普通展开可见","全部展开可见"][z.rawValue]).foregroundStyle(.secondary).font(.caption)
            }
            if rows.isEmpty {Text("拖到这里").foregroundStyle(.tertiary).frame(maxWidth:.infinity,minHeight:36)}
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:9),spacing:6){
                ForEach(rows){item in
                    Button {m.chosen=item.id;m.report=""} label:{
                        VStack(spacing:3){
                            if let icon = item.icon {Image(nsImage:icon).renderingMode(.original).resizable().scaledToFit().frame(width:44,height:26)}
                            else {Image(systemName:"menubar.rectangle").frame(height:26)}
                            Text(item.display).font(.caption2).lineLimit(1)
                        }.frame(maxWidth:.infinity).padding(.vertical,5).background(m.chosen == item.id ? teal.opacity(0.20):Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:8)).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.display+"  "+item.name).draggable(m.dragToken+String(item.id))
                    .dropDestination(for:String.self){ values,_ in
                        guard let id = values.first,let original = m.layoutItems.first(where:{m.dragToken+String($0.id)==id}),original.id != item.id else {return false}
                        m.relocate(original,z,neighbor:item);return true
                    }
                }
            }
        }.padding(12).background(.background,in:RoundedRectangle(cornerRadius:13)).contentShape(Rectangle())
        .dropDestination(for:String.self){ values,_ in
            guard let id = values.first,let item = m.layoutItems.first(where:{m.dragToken+String($0.id)==id}) else {return false}
            m.relocate(item,z);return true
        }
    }
    func detail(_ item:Entry)->some View {
        VStack(alignment:.leading,spacing:9){
            HStack {
                Text(item.display).bold().lineLimit(1)
                let group = m.layoutItems.filter{m.zone($0)==m.zone(item)}
                if let index = group.firstIndex(where:{$0.id == item.id}) {
                    Button("左移"){m.relocate(item,m.zone(item),neighbor:group[index-1])}.disabled(m.moving || index==0)
                    Button("右移"){m.relocate(item,m.zone(item),neighbor:group[index+1],after:true)}.disabled(m.moving || index+1==group.count)
                }
                Spacer()
                if item.quitTarget != nil || smoke {
                    Button("退出「\(item.display)」…"){m.requestQuit(item)}.foregroundStyle(.red).lineLimit(1)
                } else { Text("系统组件或归属不明确，无法直接退出").font(.caption).foregroundStyle(.secondary) }
            }
            HStack {
                ForEach(Zone.allCases,id:\.self){ z in
                    Button("移到"+z.title){m.relocate(item,z)}.disabled(m.moving || m.zone(item)==z)
                }
                Spacer()
                if let key = item.key {
                    Toggle("折叠时显示",isOn:Binding(get:{m.zone(item) == .visible || m.pins[key] != nil},set:{on in
                        if !on && m.zone(item) == .visible {m.relocate(item,.folded)}
                        else {m.setPinned(item,on);m.report = on ? "折叠后显示可点击副本，可按 ⌘ 拖动副本。":"已取消副本。"}
                    })).toggleStyle(.checkbox).disabled(m.moving)
                } else {
                    Toggle("折叠时显示",isOn:Binding(get:{m.zone(item) == .visible},set:{m.relocate(item,$0 ? .visible:.folded)})).toggleStyle(.checkbox).disabled(m.moving)
                }
            }
        }.padding(13).background(.background,in:RoundedRectangle(cornerRadius:12))
    }
    @State private var axAllowed=AXIsProcessTrusted()
    @State private var screenAllowed=CGPreflightScreenCaptureAccess()
    private func readPermissions(){
        axAllowed=AXIsProcessTrusted()
        screenAllowed=CGPreflightScreenCaptureAccess()
    }
    var permissions:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("系统权限").font(.title2.bold())
            Text("屏幕录制用于截图和常驻副本，彩色应用图标无需录屏，辅助功能用于识别应用、点击和移动图标。").foregroundStyle(.secondary)
            Button("屏幕录制 · "+(screenAllowed ? "已允许":"前往允许")){
                if !CGRequestScreenCaptureAccess(){NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)}
            }
            Button("辅助功能 · "+(axAllowed ? "已允许":"前往允许")){
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
            }
            Button("重新检查"){readPermissions()}
        }
        .onAppear{readPermissions()}
        .onReceive(Timer.publish(every:2,on:.main,in:.common).autoconnect()){_ in readPermissions()}
    }
}
