import AppKit

// Compile the production action handlers against local stand-ins, without calling system services.
final class Device {
    var connected=false
    func openConnection(){connected=true}
    func closeConnection(){connected=false}
}
final class App:Equatable {
    static func ==(a:App,b:App)->Bool {a === b}
    static let current=App()
    var bundleURL:URL?=URL(fileURLWithPath:"/Applications/Demo.app")
    var localizedName:String?="Demo"
    var quits=0
    func terminate()->Bool {quits+=1;return true}
    var activationPolicy="regular"
    var isHidden=false, isTerminated=false
    var bundleIdentifier:String?="demo"
    func hide()->Bool {isHidden=true;return true}
    func unhide()->Bool {isHidden=false;return true}
}
extension String {static let regular="regular"}
class NSWorkspace {
    static let shared=NSWorkspace()
    let runningApplications=[App.current,App(),App(),App()]
}
class SMAppService {
    static let mainApp=SMAppService()
    enum Status {case enabled,disabled,requiresApproval}
    var status=Status.disabled
    func register() throws {status = .enabled}
    func unregister() throws {status = .disabled}
}
class FinderControl {
    static var last=""
    static func set(_ key:String,_ value:Bool) async -> String? {last=key+String(value);return nil}
}
class QuickView {
    static let names=(0..<13).map{String($0)}
}
extension String {static let prohibited="prohibited",alertSecondButtonReturn="confirm"}
class Alert {
    var messageText="",response="cancel"
    @discardableResult func runModal()->String {response}
}
struct MockEvent {
    let type:CGEventType
    let location:CGPoint
    var flags:CGEventFlags=[]
    init?(mouseEventSource:Int,mouseType:CGEventType,mouseCursorPosition:CGPoint,mouseButton:CGMouseButton) {
        type=mouseType
        location=mouseCursorPosition
    }
    func setIntegerValueField(_ field:CGEventField,value:Int64){}
}
enum Zone {case visible,folded,deep}
class Entry {
    var id:UInt32=1,pid:Int32=42
    var rect=CGRect(x:40,y:0,width:20,height:30)
    init(_ id:UInt32=1,_ x:CGFloat=40){self.id=id;rect.origin.x=x}
    var button:Entry? {self}
    var window:Entry? {self}
    var frame:CGRect {rect}
    var owner:App?
    // QUIT_TARGET
}
class Harness {
    let alert=Alert()
    var drawer:Harness {self}
    func performClose(_ sender:Any?){}
    func confirmation(_ app:App,name:String)->Alert {alert}
    var trusted=true
    var events=[Int]()
    var launch=false,notice="",busy=false,message="",allowed=true,log="",minutes=5
    var states=[Int:Bool](),covers=[Int](),hidden=[App]()
    var pods:Device?=Device()
    var manager:Harness {self}
    var tools:Harness {self}
    var awake=false
    var prefs:Harness {self}
    func set(_ n:Int,forKey:String){}
    let saver="mock", kCFPreferencesCurrentUser=0,kCFPreferencesCurrentHost=0
    func CFPreferencesSetValue(_ k:String,_ v:NSNumber,_ d:String,_ u:Int,_ h:Int){log=k+v.stringValue}
    func CFPreferencesSynchronize(_ d:String,_ u:Int,_ h:Int){}
    func script(_ s:String)->Bool? {log=s;return true}
    func confirm(_ a:String,_ b:String)->Bool {allowed}
    func cover(_ on:Bool){covers=on ? [1]:[]}
    func keepAwake(){awake.toggle()}
    func nightMode(_ n:Int)->Int{log="night"+String(n);return n}
    func radioPower(_ n:Int)->Int{log="radio"+String(n);return n}
    func settings(_ i:Int){log="settings"+String(i)}
    func refresh(){}
    let control=Entry(2,400),divider=Entry(3,300),deep:Entry?=Entry(4,200)
    let source=Entry(5,430),neighbor=Entry(6,500)
    var canMove=true
    func barWindows()->[Entry]{[source,neighbor]}
    func anchor(_ entry:Entry?)->Entry? {entry}
    func record(_ event:MockEvent) {
        if event.type == .leftMouseUp && canMove {
            source.rect.origin.x=event.location.x-10
        }
    }
    // HANDLERS
}

@main struct Test {
    @MainActor static func main() async {
        let apps=NSWorkspace.shared.runningApplications
        apps[2].bundleIdentifier="com.apple.finder"
        apps[3].isHidden=true
        let h=Harness()
        for target:Zone in [.deep,.folded,.visible] {
            let moved=await h.shift(h.source,target)
            precondition(moved && h.zone(h.source)==target)
        }
        h.canMove=false
        let rejected=await h.shift(h.source,.deep)
        precondition(!rejected)
        print("PASS three icon zones and failed move")
        let e=Entry()
        e.owner=App.current
        precondition(e.quitTarget==nil)
        e.owner=apps[2]
        precondition(e.quitTarget==nil)
        e.owner=apps[1]
        h.requestQuit(e)
        precondition(apps[1].quits==0)
        h.alert.response="confirm"
        h.requestQuit(e)
        precondition(apps[1].quits==1)
        apps[1].isTerminated=true
        precondition(e.quitTarget==nil)
        apps[1].isTerminated=false
        for key in [18,16,17,7,1,0] {
            h.events=[]
            h.media(key)
            precondition(h.events == [(key<<16)|0xA00,(key<<16)|0xB00])
        }
        print("PASS quit guards, cancel, confirm and six media key pairs")
        for on in [true,false] {
            h.login(on)
            precondition(h.launch==on)
            for i in 0..<13 {
                h.log=""
                h.states[i]=on
                h.change(i,on)
                if [0,9,11].contains(i) {
                    for _ in 0..<100 where h.busy {try? await Task.sleep(nanoseconds:10_000_000)}
                }
                precondition(!h.busy && h.message.isEmpty,"action failed: \(i)")
                let b=String(on)
                switch i {
                case 0:precondition(FinderControl.last=="CreateDesktop"+String(!on))
                case 1:precondition(h.log.hasSuffix("set dark mode to "+b))
                case 2:precondition(!h.covers.isEmpty==on)
                case 3:precondition(h.log=="set volume output muted "+b)
                case 4:precondition(h.awake==on)
                case 5:precondition(h.log==(on ? "idleTime300":"idleTime0"))
                case 6:precondition(h.log==(on ? "night1":"night0"))
                case 7:precondition(h.log.hasSuffix("set autohide to "+b))
                case 8:precondition(h.log.hasSuffix("set autohide menu bar to "+b))
                case 9:precondition(h.pods?.connected==on)
                case 10:precondition(h.log==(on ? "radio1":"radio0"))
                case 11:precondition(FinderControl.last=="AppleShowAllFiles"+b)
                case 12:precondition(apps.map{$0.isHidden} == [false,on,false,true])
                default:fatalError()
                }
            }
        }
        h.allowed=false
        FinderControl.last=""
        for i in [0,10,11] {h.change(i,false);precondition(!h.busy && h.log.isEmpty && FinderControl.last.isEmpty)}
        h.pods=nil
        h.change(9,true)
        precondition(h.log=="settings9")
        h.check(3,true)
        precondition(h.message.contains("未生效"))
        print("PASS 13 switches both ways, cancel, missing device, error reporting, login")
    }
}
