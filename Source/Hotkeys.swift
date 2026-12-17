import SwiftUI
import Carbon

enum KeyAction:Int,CaseIterable {
    case bar=1,snip,paste,island,full,hide,pass,drawer,history
    var title:String {["折叠或展开图标","框选与标注","剪贴板贴图","刘海面板","直接截取主屏","显示或隐藏全部贴图","切换贴图鼠标穿透","全部图标面板","剪贴板历史"][rawValue-1]}
    var symbol:String {["menubar.rectangle","viewfinder","pin","rectangle.topthird.inset.filled","display","square.stack","cursorarrow","square.grid.2x2","clipboard"][rawValue-1]}
    static let groups:[[KeyAction]] = [[.snip,.paste,.hide,.full,.pass],[.bar,.drawer,.island,.history]]
    static let original:[KeyAction:KeyCombo] = [.bar:KeyCombo(kVK_ANSI_B),.snip:KeyCombo(kVK_ANSI_A),.paste:KeyCombo(kVK_ANSI_P),.island:KeyCombo(kVK_ANSI_N)]
    static let classic:[KeyAction:KeyCombo] = [.snip:KeyCombo(kVK_F1,0),.paste:KeyCombo(kVK_F3,0),.hide:KeyCombo(kVK_F3,shiftKey)]
}
struct KeyCombo:Codable,Equatable,Hashable {
    let code:UInt32
    let mods:UInt32
    init(_ key:Int,_ flags:Int=cmdKey|optionKey){code=UInt32(key);mods=UInt32(flags)}
    static let functionKeys = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
    static let names:[Int:String] = [
        0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",
        18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"−",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"⇥",49:"空格",50:"`",65:"小数点",67:"数字键盘 *",69:"数字键盘 +",75:"数字键盘 /",76:"⌤",78:"数字键盘 −",81:"数字键盘 =",82:"数字键盘 0",83:"数字键盘 1",84:"数字键盘 2",85:"数字键盘 3",86:"数字键盘 4",87:"数字键盘 5",88:"数字键盘 6",89:"数字键盘 7",91:"数字键盘 8",92:"数字键盘 9",115:"Home",116:"Page Up",119:"End",121:"Page Down",123:"←",124:"→",125:"↓",126:"↑"
    ]
    var label:String {
        var s = ""
        for (mask,text) in [(controlKey,"⌃"),(optionKey,"⌥"),(shiftKey,"⇧"),(cmdKey,"⌘")] where Int(mods)&mask != 0 {s += text}
        if let i = Self.functionKeys.firstIndex(of:Int(code)){return s+"F"+String(i+1)}
        return s+(Self.names[Int(code)] ?? "?")
    }
    static func read(_ code:Int,_ flags:NSEvent.ModifierFlags) -> KeyCombo? {
        var mask = 0
        if flags.contains(.command){mask |= cmdKey}
        if flags.contains(.option){mask |= optionKey}
        if flags.contains(.control){mask |= controlKey}
        if flags.contains(.shift){mask |= shiftKey}
        guard functionKeys.contains(code) || (names[code] != nil && mask & (cmdKey|optionKey|controlKey) != 0) else {return nil}
        return KeyCombo(code,mask)
    }
}
final class Hotkeys:ObservableObject {
    @Published private(set) var chosen = KeyAction.original
    @Published private(set) var failed:Set<KeyAction> = []
    @Published private(set) var recording:KeyAction?
    @Published var note = ""
    @Published var warning = false
    private var handles:[KeyAction:EventHotKeyRef] = [:]
    private var monitor:Any?
    private let store:UserDefaults
    private let storageKey = "GlobalHotkeysV1"
    init(_ store:UserDefaults = prefs) {
        self.store=store
        if let data = store.data(forKey:storageKey),let map = try? JSONDecoder().decode([Int:KeyCombo].self,from:data){
            chosen = [:]
            for (key,value) in map {if let action = KeyAction(rawValue:key) {chosen[action] = value}}
        }
    }
    func release(){
        for ref in handles.values {UnregisterEventHotKey(ref)}
        handles.removeAll()
    }
    func register(_ key:KeyCombo,_ action:KeyAction)->Bool {
        var ref:EventHotKeyRef?
        let ident = EventHotKeyID(signature:0x534c414e,id:UInt32(action.rawValue))
        let result = RegisterEventHotKey(key.code,key.mods,ident,GetApplicationEventTarget(),0,&ref)
        if result == noErr,let ref { handles[action] = ref;return true }
        return false
    }
    func start(){
        release();failed = []
        for (action,key) in chosen where !register(key,action){failed.insert(action)}
    }
    func label(_ action:KeyAction)->String {
        guard let key = chosen[action] else {return "未设置"}
        return key.label+(failed.contains(action) ? " ⚠︎":"")
    }
    func suffix(_ action:KeyAction)->String {chosen[action] == nil ? "" : "   "+label(action)}
    func stop(){
        if let monitor {NSEvent.removeMonitor(monitor)}
        monitor=nil;recording=nil
    }
    func alert(_ message:String){warning=true;note=message}
    @discardableResult func apply(_ map:[KeyAction:KeyCombo])->Bool {
        stop()
        var owner:[KeyCombo:KeyAction] = [:]
        for (action,key) in map {
            if let other = owner[key] {alert("\(key.label) 同时分配给「\(action.title)」和「\(other.title)」，请先清除其中一项。");return false}
            owner[key] = action
        }
        let old = chosen
        let changed = KeyAction.allCases.filter{old[$0] != map[$0] || (failed.contains($0) && map[$0] != nil)}
        for action in changed {if let ref=handles.removeValue(forKey:action){UnregisterEventHotKey(ref)}}
        for action in changed {
            if let key = map[action],!register(key,action) {
                if old[action] == map[action] && failed.contains(action) {continue}
                start();alert("\(key.label) 已被系统或其他应用占用，原设置已保留。");return false
            }
        }
        chosen=map
        failed=Set(map.keys.filter{handles[$0] == nil})
        store.set(try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues:map.map{($0.key.rawValue,$0.value)})),forKey:storageKey)
        warning = !failed.isEmpty
        note = warning ? "带 ⚠︎ 的按键被占用，请更换或重新注册。" : "快捷键已保存并立即生效。"
        return true
    }
    func change(_ action:KeyAction,_ key:KeyCombo?){
        var map=chosen;map[action]=key;apply(map)
    }
    func preset(reassign:Bool = false){
        var map=chosen
        if reassign {
            map = map.filter{KeyAction.classic.keys.contains($0.key) || !KeyAction.classic.values.contains($0.value)}
        }
        for (action,key) in KeyAction.classic {map[action]=key}
        apply(map)
    }
    func begin(_ action:KeyAction){
        let cancel = recording == action
        stop();note="";warning=false
        if cancel {return}
        recording=action
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] event in
            guard let self,let target=self.recording, let window = manager.window,(event.window ?? NSApp.keyWindow) === window else {return event}
            if event.isARepeat {return nil}
            switch event.keyCode {
            case 53:self.stop()
            case 51,117:self.change(target,nil)
            default:
                if let value = KeyCombo.read(Int(event.keyCode),event.modifierFlags){self.change(target,value)}
                else {self.alert("请使用功能键，或同时按住 ⌘、⌥、⌃ 中的至少一个。")}
            }
            return nil
        }
    }
    func handle(_ action:KeyAction) {
        if let snip = manager.tools.captureWindow?.contentView as? SnipView {
            if action == .paste {snip.finish(.pin)} else if action == .snip {snip.finish(.cancel)}
            return
        }
        if let target=recording {
            if let key=chosen[action]{change(target,key)}
            return
        }
        switch action {
        case .snip:manager.tools.shoot()
        case .paste:manager.tools.clipboard()
        case .full:manager.tools.shoot(true)
        case .bar:manager.toggle()
        case .drawer:manager.showDrawer()
        case .history:manager.openHistory()
        case .island:manager.tools.toggleTop()
        case .hide:manager.tools.togglePhotos()
        case .pass:manager.tools.togglePass()
        }
    }
}
extension ToolBox {
    func togglePhotos(){
        if photos.contains(where:{$0.isVisible}) {photos.forEach{$0.canvas.hidePalette();$0.orderOut(nil)}}
        else {photos.forEach{$0.orderFrontRegardless()};photos.last?.makeKey()}
    }
    func togglePass(){
        let on = photos.contains{!$0.ignoresMouseEvents}
        for panel in photos {
            panel.ignoresMouseEvents=on
            if on {panel.canvas.hidePalette()}
        }
    }
}
struct KeySettings:View {
    @ObservedObject var keys:Hotkeys
    @State var confirm = false
    @State var reassign = false
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack{
                Text("全局快捷键").font(.title2.bold())
                Spacer()
                Button("套用 Snipaste 预设"){
                    if keys.chosen.contains(where:{KeyAction.classic[$0.key] == nil && KeyAction.classic.values.contains($0.value)}) {reassign=true}
                    else {keys.preset()}
                }.alert("要将已有按键改给截图与贴图吗？",isPresented:$reassign) {
                    Button("取消",role:.cancel){}
                    Button("重新分配"){keys.preset(reassign:true)}
                } message:{Text("其他动作占用的 F1、F3、⇧F3 将被清除。如果系统注册失败，保留之前的设置。")}
                Button("恢复默认"){confirm=true}
            }
            Text("点击按键框，再按新组合。Esc 取消，Delete 清除。").foregroundStyle(.secondary)
            ForEach(0..<2,id:\.self){i in
                VStack(alignment:.leading,spacing:6){
                    Text(i==0 ? "截图与贴图":"菜单栏、刘海与剪贴板").font(.headline)
                    ForEach(KeyAction.groups[i],id:\.rawValue){action in
                        HStack{
                            Image(systemName:action.symbol).frame(width:24).foregroundStyle(.secondary)
                            Text(action.title)
                            Spacer()
                            Button{keys.begin(action)}label:{
                                Text(keys.recording == action ? "请按新快捷键…" : keys.label(action))
                                    .font(.system(size:13,weight:.medium,design:.rounded))
                                    .frame(width:156,height:27)
                                    .background(keys.recording == action ? Color.teal.opacity(0.24):Color.primary.opacity(0.065),in:RoundedRectangle(cornerRadius:7))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button{keys.change(action,nil)}label:{Image(systemName:"xmark.circle")}.disabled(keys.chosen[action]==nil).help("清除")
                            Button{keys.change(action,KeyAction.original[action])}label:{Image(systemName:"arrow.counterclockwise")}.help("恢复此项默认值")
                        }.buttonStyle(.borderless)
                    }
                }.panelStyle()
            }
            Text("Snipaste 预设使用 F1 框选截图、F3 贴图和 ⇧F3 显示或隐藏贴图。Mac 键盘可能需要同时按 fn。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text(keys.note.isEmpty && !keys.failed.isEmpty ? "⚠︎ 表示注册失败，请检查其他应用。" : keys.note).foregroundStyle(keys.warning || !keys.failed.isEmpty ? Color.orange : .teal).lineLimit(2)
                Spacer()
                Button("重新注册"){keys.stop();keys.start();keys.warning = !keys.failed.isEmpty;keys.note = keys.warning ? "部分按键仍被占用。" : "已重新注册。"}
            }
        }.onDisappear{keys.stop()}
        .alert("恢复全部默认快捷键？",isPresented:$confirm){
            Button("取消",role:.cancel){}
            Button("恢复默认"){keys.apply(KeyAction.original)}
        }
    }
}

func testBindings(){
    let suite = "local.shilan.key-tests."+UUID().uuidString
    let temp = UserDefaults(suiteName:suite)!
    defer {temp.removePersistentDomain(forName:suite)}
    let keys = Hotkeys(temp)
    let a = KeyCombo(kVK_F17,controlKey|optionKey|shiftKey)
    let b = KeyCombo(kVK_F18,controlKey|optionKey|shiftKey)
    precondition(keys.apply([.snip:a]))
    precondition(!keys.apply([.snip:a,.paste:a]) && keys.chosen == [.snip:a])
    precondition(keys.apply([.snip:b]) && keys.failed.isEmpty)
    precondition(Hotkeys(temp).chosen == [.snip:b])
    let other = Hotkeys(temp)
    precondition(other.apply([.island:a]))
    precondition(!keys.apply([.snip:a]) && keys.chosen == [.snip:b] && keys.failed.isEmpty)
    other.release()
    keys.change(.snip,nil)
    precondition(Hotkeys(temp).chosen.isEmpty)
    manager.openKeys()
    func press(_ code:Int,_ mods:NSEvent.ModifierFlags = []){
        let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:mods,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:manager.window!.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:UInt16(code))!
        NSApp.sendEvent(e)
    }
    keys.begin(.snip)
    press(kVK_F17,[.control,.option,.shift])
    precondition(keys.recording == nil && keys.chosen[.snip] == a)
    keys.begin(.snip)
    press(kVK_Escape)
    precondition(keys.recording == nil && keys.chosen[.snip] == a)
    keys.begin(.snip)
    press(kVK_Delete)
    precondition(keys.recording == nil && keys.chosen.isEmpty)
    manager.window?.close()
    keys.release()
    print("PASS local key recording, escape and delete")
    print("PASS bind, rebind, conflict rollback, persistent settings, removal")
}
