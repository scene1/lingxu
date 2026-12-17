import SwiftUI

enum PanelSpot:String,CaseIterable {
    case top="顶部",center="居中",bottom="底部",custom="自定义",right="右侧窄栏"
}
struct PanelPlace:Codable,Equatable {
    var x:CGFloat=0.5
    var y:CGFloat=0
    static func constrained(_ rect:CGRect,in area:CGRect)->CGRect {
        let box=area.insetBy(dx:8,dy:8)
        let w=min(rect.width,box.width),h=min(rect.height,box.height)
        return CGRect(x:min(max(rect.minX,box.minX),box.maxX-w),y:min(max(rect.minY,box.minY),box.maxY-h),width:w,height:h)
    }
    static func remember(_ rect:CGRect,in area:CGRect)->PanelPlace {
        let r=constrained(rect,in:area)
        return PanelPlace(x:(r.midX-area.minX)/area.width,y:(r.maxY-area.minY)/area.height)
    }
    func frame(_ spot:PanelSpot,area:CGRect,height:CGFloat,width:CGFloat=1120)->CGRect {
        let w=min(max(320,width),area.width-16)
        let left=spot == .right ? area.maxX-w-8 : spot == .custom ? area.minX+x*area.width-w/2:area.midX-w/2
        let bottom:CGFloat
        switch spot {
        case .top:bottom=area.maxY-18-height
        case .center,.right:bottom=area.midY-height/2
        case .bottom:bottom=area.minY+18
        case .custom:bottom=area.minY+y*area.height-height
        }
        return Self.constrained(CGRect(x:left,y:bottom,width:w,height:height),in:area).integral
    }
}

extension HistoryStore {
    func frameForHistory(_ area:CGRect)->CGRect {
        if spot == .right {
            return place.frame(.right,area:area,height:rightSize?.height ?? area.height-16,width:rightSize?.width ?? 370)
        }
        return place.frame(spot,area:area,height:min(savedSize?.height ?? height(area.height),area.height-16),width:savedSize?.width ?? 1120)
    }
    func reposition(){
        guard let panel,let screen=panel.screen ?? NSScreen.main else{return}
        let rect=frameForHistory(screen.visibleFrame)
        compact=rect.width<740
        if panel.frame != rect {panel.setFrame(rect,display:true)}
    }
    func saveDrag(_ rect:CGRect,area:CGRect){
        if spot == .right {savedSize=rect.size}
        place=PanelPlace.remember(rect,in:area)
        spot = .custom
    }
}

final class GripView:NSView {
    weak var store:HistoryStore?
    var start:NSPoint?
    var initial=CGRect.zero
    var screens=[(bounds:CGRect,area:CGRect)]()
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        (window as? HistoryPanel)?.grip=self
    }
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func resetCursorRects(){addCursorRect(bounds,cursor:.openHand)}
    override func mouseDown(with event:NSEvent){
        guard let window else{return}
        if event.clickCount==2 {store?.spot = .bottom;return}
        start=window.convertPoint(toScreen:event.locationInWindow)
        screens=NSScreen.screens.map{($0.frame,$0.visibleFrame)}
        initial=window.frame
        NSCursor.closedHand.push()
    }
    override func mouseDragged(with event:NSEvent){
        guard let start,let window else{return}
        let p=window.dragPointer(event)
        guard let area=screens.first(where:{$0.bounds.contains(p)})?.area else{return}
        let rect=initial.offsetBy(dx:p.x-start.x,dy:p.y-start.y)
        let point=PanelPlace.constrained(rect,in:area).origin
        let next=CGPoint(x:point.x.rounded(),y:point.y.rounded())
        if window.frame.origin != next {window.setFrameOrigin(next)}
    }
    override func mouseUp(with event:NSEvent){
        guard start != nil else{return}
        start=nil;NSCursor.pop()
        guard let window,let screen=window.screen,window.frame != initial else{return}
        store?.saveDrag(window.frame,area:screen.visibleFrame)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?){
        if newWindow == nil && start != nil {start=nil;NSCursor.pop()}
        super.viewWillMove(toWindow:newWindow)
    }
}
struct PanelGrip:NSViewRepresentable {
    let store:HistoryStore
    func makeNSView(context:Context)->GripView{
        let v=GripView()
        v.store=store
        v.toolTip="拖动调整位置，双击恢复底部"
        return v
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:GripView,context:Context)->CGSize? {proposal.replacingUnspecifiedDimensions()}
    func updateNSView(_ view:GripView,context:Context){view.store=store}
}

func testPlacement(){
    let area=CGRect(x:-1512,y:35,width:1512,height:916)
    let original=CGRect(x:-1375,y:390,width:1120,height:328)
    let p=PanelPlace.remember(original,in:area)
    precondition(p.frame(.custom,area:area,height:328).equalTo(original))
    precondition(p.frame(.custom,area:area,height:494).maxY==original.maxY)
    precondition(p.frame(.bottom,area:area,height:328).minY==area.minY+18)
    precondition(p.frame(.top,area:area,height:494).maxY==area.maxY-18)
    precondition(p.frame(.center,area:area,height:328).midY==area.midY)
    let right=p.frame(.right,area:area,height:900,width:370)
    precondition(right.maxX == area.maxX-8 && right.width == 370 && right.midY == area.midY)
    precondition(EdgeDrag(CGPoint(x:12,y:250),rect:right,area:area)?.frame(at:CGPoint(x:right.minX-18,y:250)).maxX == right.maxX)
    for spot in PanelSpot.allCases {
        let small=CGRect(x:210,y:-900,width:960,height:620)
        precondition(small.contains(p.frame(spot,area:small,height:494)))
    }
    let data=try! JSONEncoder().encode(p)
    let restored=try! JSONDecoder().decode(PanelPlace.self,from:data)
    precondition(restored==p)
    print("PASS panel placement, size change, negative screen coordinates, persistence")
}

extension NSWindow {
    func dragPointer(_ event:NSEvent)->CGPoint {
        // Synthetic events do not move the hardware pointer.
        if event.eventNumber == 1 && CommandLine.arguments.contains("--tool-test") {
            return convertPoint(toScreen:event.locationInWindow)
        }
        return NSEvent.mouseLocation
    }
}
struct EdgeDrag {
    let rect:CGRect
    let origin:CGPoint
    let area:CGRect
    let x:Int,y:Int
    init?(_ p:CGPoint,rect:CGRect,area:CGRect) {
        let corner=min(p.x,rect.width-p.x)<20 && min(p.y,rect.height-p.y)<20
        let edge:CGFloat=corner ? 20:13
        x=p.x<edge ? -1 : p.x>rect.width-edge ? 1:0
        y=p.y<edge ? -1 : p.y>rect.height-edge ? 1:0
        guard x != 0 || y != 0 else{return nil}
        self.rect=rect
        self.area=area.insetBy(dx:8,dy:8)
        origin=CGPoint(x:rect.minX+p.x,y:rect.minY+p.y)
    }
    func frame(at p:CGPoint)->CGRect {
        let dx=(p.x-origin.x).rounded(),dy=(p.y-origin.y).rounded()
        var l=rect.minX,r=rect.maxX,b=rect.minY,t=rect.maxY
        if x<0 {l=max(area.minX,min(l+dx,r-320))}
        if x>0 {r=min(area.maxX,max(r+dx,l+320))}
        if y<0 {b=max(area.minY,min(b+dy,t-328))}
        if y>0 {t=min(area.maxY,max(t+dy,b+328))}
        return CGRect(x:l,y:b,width:r-l,height:t-b)
    }
}
final class BorderCursor:NSView {
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func resetCursorRects(){
        for x in [0,bounds.width-13] {addCursorRect(NSRect(x:x,y:0,width:13,height:bounds.height),cursor:.resizeLeftRight)}
        for y in [0,bounds.height-13] {addCursorRect(NSRect(x:13,y:y,width:bounds.width-26,height:13),cursor:.resizeUpDown)}
    }
}
