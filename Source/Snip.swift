import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

final class FreezePanel:NSPanel {
    override var canBecomeKey:Bool {true}
    override func cancelOperation(_ sender:Any?) {(contentView as? SnipView)?.finish(.cancel)}
}
enum ResultKind {case cancel,copy,pin,save,color,ocr,qr}
enum Instrument:Int,CaseIterable {
    case move,box,ellipse,arrow,pen,text,blocks
    var icon:String {["arrow.up.and.down.and.arrow.left.and.right","rectangle","oval","arrow.up.right","pencil","textformat","square.grid.3x3.fill"][rawValue]}
    var title:String {["移动选区","矩形","椭圆","箭头","画笔","文字","马赛克"][rawValue]}
}

func span(_ a:CGPoint,_ b:CGPoint)->CGRect {
    CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
}
func pixelBox(_ r:CGRect,_ size:CGSize,_ image:CGImage)->CGRect {
    let sx = CGFloat(image.width)/size.width, sy = CGFloat(image.height)/size.height
    let x = (r.minX*sx).rounded(), y = ((size.height-r.maxY)*sy).rounded()
    return CGRect(x:x,y:y,width:(r.maxX*sx).rounded()-x,height:((size.height-r.minY)*sy).rounded()-y).intersection(CGRect(x:0,y:0,width:image.width,height:image.height))
}

struct Stroke {
    let tool:Instrument
    let color:NSColor
    let width:CGFloat
    var points:[CGPoint]
    var text = ""
    func draw(_ ctx:CGContext,tiles:CGImage?,screen:CGSize) {
        guard let a=points.first,let b=points.last else {return}
        ctx.saveGState()
        defer{ctx.restoreGState()}
        let r=span(a,b)
        ctx.setLineWidth(width);ctx.setLineCap(.round);ctx.setLineJoin(.round)
        ctx.setStrokeColor(color.cgColor);ctx.setFillColor(color.cgColor)
        switch tool {
        case .box:ctx.stroke(r)
        case .ellipse:ctx.strokeEllipse(in:r)
        case .pen:ctx.addLines(between:points);ctx.strokePath()
        case .arrow:
            let angle = atan2(b.y-a.y,b.x-a.x)
            let length = min(hypot(a.x-b.x,a.y-b.y)*0.55,10+width*3)
            let base = CGPoint(x:b.x-cos(angle)*length*0.78,y:b.y-sin(angle)*length*0.78)
            ctx.move(to:a);ctx.addLine(to:base);ctx.strokePath()
            ctx.move(to:b)
            for d in [-0.42,0.42] {
                ctx.addLine(to:CGPoint(x:b.x-cos(angle+d)*length,y:b.y-sin(angle+d)*length))
                if d<0 {ctx.addLine(to:base)}
            }
            ctx.closePath();ctx.fillPath()
        case .text:
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:false)
            (text as NSString).draw(at:a,withAttributes:[.font:NSFont.systemFont(ofSize:14+width*2,weight:.semibold),.foregroundColor:color])
            NSGraphicsContext.restoreGraphicsState()
        case .blocks:
            if let tiles {
                ctx.clip(to:r)
                ctx.interpolationQuality = .none
                ctx.draw(tiles,in:CGRect(origin:.zero,size:screen))
            }
        default:break
        }
    }
}

final class SnipView:NSView,NSTextFieldDelegate,CALayerDelegate {
    let base:CGImage
    let areas:[CGRect]
    let shade = CAShapeLayer()
    let edge = CAShapeLayer()
    let handles = CAShapeLayer()
    let ink = CALayer()
    let bar=NSView()
    let badge=NSTextField(labelWithString:"")
    let hint=NSTextField(labelWithString:"拖动框选   ·   单击选窗口   ·   C 复制 HEX   ·   ⇧C 复制 RGB   ·   O 识字   ·   Q 二维码   ·   Esc 取消")
    let lens=Lens()
    let accent=NSColor(srgbRed:0.03,green:0.81,blue:0.67,alpha:1)
    var complete:((ResultKind,CGImage?,CGRect,String)->Void)?
    var selected=CGRect.zero
    var hover=CGRect.zero
    var pivot=CGPoint.zero
    var point=CGPoint.zero
    var original=CGRect.zero
    var drag = -1 // 0–7 handles, 8 move, 9 select, 10 ink
    var marks=[Stroke]()
    var undone=[Stroke]()
    var tool=Instrument.move
    var tint=NSColor.systemRed
    var thickness:CGFloat=3
    var buttons=[NSButton]()
    var editor:NSTextField?
    var labelPosition=CGPoint.zero
    var isDone=false
    var hideBar=false
    var hasSelection:Bool {selected.width>=2 && selected.height>=2}
    var scale:CGFloat {CGFloat(base.width)/bounds.width}
    lazy var tiles:CGImage? = {
        let w=max(1,Int(bounds.width/9)),h=max(1,Int(bounds.height/9))
        guard let c=makeContext(w,h) else {return nil}
        c.interpolationQuality = .medium
        c.draw(base,in:CGRect(x:0,y:0,width:w,height:h))
        return c.makeImage()
    }()
    init(_ image:CGImage,size:CGSize,areas:[CGRect]){
        base=image;self.areas=areas
        super.init(frame:CGRect(origin:.zero,size:size))
        wantsLayer=true
        let bg=CALayer();bg.frame=bounds;bg.contents=image;bg.contentsGravity = .resize
        layer?.addSublayer(bg)
        for sub in [ink,shade,edge,handles] as [CALayer] {sub.frame=bounds;sub.contentsScale=scale;layer?.addSublayer(sub)}
        ink.delegate=self;ink.drawsAsynchronously=false
        shade.fillRule = .evenOdd;shade.fillColor=NSColor.black.withAlphaComponent(0.49).cgColor
        edge.fillColor=nil;edge.strokeColor=accent.cgColor;edge.lineWidth=1.5
        handles.fillColor=NSColor.white.cgColor;handles.strokeColor=accent.cgColor;handles.lineWidth=1.5
        for field in [badge,hint] {
            field.font = NSFont.monospacedSystemFont(ofSize:12,weight:.medium)
            field.textColor = .white;field.alignment = .center
            field.wantsLayer=true;field.layer?.backgroundColor=NSColor(white:0.08,alpha:0.94).cgColor
            field.layer?.cornerRadius=5
            addSubview(field)
        }
        hint.sizeToFit();hint.frame.size.width += 24;hint.frame.size.height += 5
        hint.setFrameOrigin(CGPoint(x:bounds.midX-hint.frame.width/2,y:42))
        addSubview(lens)
        bar.wantsLayer=true;bar.layer?.backgroundColor=NSColor(white:0.10,alpha:0.98).cgColor;bar.layer?.cornerRadius=11
        bar.layer?.borderWidth=1;bar.layer?.borderColor=NSColor.white.withAlphaComponent(0.26).cgColor
        bar.appearance=NSAppearance(named:.darkAqua)
        addSubview(bar)
        var x:CGFloat=7
        func button(_ tag:Int,_ title:String,_ icon:String){
            let b=NSButton(frame:CGRect(x:x,y:5,width:30,height:30))
            b.tag=tag;b.target=self;b.action = #selector(tap(_:));b.toolTip=title;b.isBordered=false;b.title=""
            b.image=NSImage(systemSymbolName:icon,accessibilityDescription:title)
            b.imagePosition = .imageOnly;b.wantsLayer=true;b.layer?.cornerRadius=6
            bar.addSubview(b);buttons.append(b);x+=32
        }
        for t in Instrument.allCases {button(t.rawValue,t.title,t.icon)}
        x+=5
        button(10,"切换颜色","circle.fill");button(11,"切换粗细","lineweight")
        button(12,"撤销 ⌘Z","arrow.uturn.backward");button(13,"重做 ⇧⌘Z","arrow.uturn.forward")
        x+=6
        button(18,"识别文字 O","text.viewfinder");button(19,"识别二维码 Q","qrcode.viewfinder")
        button(14,"置顶贴图 ⌘T","pin");button(15,"保存 PNG ⌘S","square.and.arrow.down")
        button(16,"取消 Esc","xmark");button(17,"复制并结束 ↩","checkmark")
        bar.frame.size=CGSize(width:x+5,height:40)
        refresh()
    }
    required init?(coder:NSCoder){fatalError()}
    override var acceptsFirstResponder:Bool{true}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
    override func resetCursorRects(){
        addCursorRect(bounds,cursor:.crosshair)
        if hasSelection && tool == .move {addCursorRect(selected,cursor:.openHand)}
        if !bar.isHidden {addCursorRect(bar.frame,cursor:.arrow)}
    }
    func makeContext(_ w:Int,_ h:Int)->CGContext?{
        CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    func corners(_ r:CGRect)->[CGPoint] {
        [(r.minX,r.minY),(r.midX,r.minY),(r.maxX,r.minY),(r.maxX,r.midY),(r.maxX,r.maxY),(r.midX,r.maxY),(r.minX,r.maxY),(r.minX,r.midY)].map{CGPoint(x:$0.0,y:$0.1)}
    }
    func grip(_ p:CGPoint)->Int? {
        guard hasSelection else {return nil}
        return corners(selected).firstIndex{hypot($0.x-p.x,$0.y-p.y)<7}
    }
    func refresh(){
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer {CATransaction.commit()}
        let r = drag==9 || hasSelection ? selected : hover
        let path=CGMutablePath();path.addRect(bounds)
        if !r.isEmpty {path.addRect(r)}
        shade.path=path
        edge.path=r.isEmpty ? nil : CGPath(rect:r,transform:nil)
        let dots=CGMutablePath()
        if hasSelection && drag != 9 {
            for p in corners(r){dots.addEllipse(in:CGRect(x:p.x-3.5,y:p.y-3.5,width:7,height:7))}
        }
        handles.path=dots
        badge.isHidden=r.isEmpty
        if !r.isEmpty {
            let pixels=pixelBox(r,bounds.size,base)
            badge.stringValue="\(Int(pixels.width)) × \(Int(pixels.height))"
            badge.sizeToFit();badge.frame.size.width+=16;badge.frame.size.height+=4
            badge.setFrameOrigin(CGPoint(x:min(r.minX,bounds.width-badge.frame.width-4),y:r.maxY+30<bounds.height ? r.maxY+6 : max(0,r.maxY-28)))
        }
        hint.isHidden=hasSelection || drag != -1
        bar.isHidden = !hasSelection || drag != -1 || hideBar
        if !bar.isHidden {
            let y = r.minY > 54 ? r.minY-50 : (r.maxY+56<bounds.height ? r.maxY+9 : r.minY+10)
            bar.setFrameOrigin(CGPoint(x:max(5,min(bounds.width-bar.frame.width-5,r.maxX-bar.frame.width)),y:y))
            for button in buttons {
                let active = button.tag==tool.rawValue || button.tag==17
                button.contentTintColor = button.tag==10 ? tint : (active ? .black:.white)
                button.layer?.backgroundColor = active ? accent.cgColor:nil
                button.isEnabled = !(button.tag==12 && marks.isEmpty || button.tag==13 && undone.isEmpty)
            }
        }
        if drag == -1 {window?.invalidateCursorRects(for:self)}
    }
    func updateLens(_ p:CGPoint) {
        let x=max(0,min(base.width-1,Int(p.x*scale)))
        let y=max(0,min(base.height-1,Int((bounds.height-p.y)*CGFloat(base.height)/bounds.height)))
        let clip=CGRect(x:x-8,y:y-6,width:17,height:13)
        let area=clip.intersection(CGRect(x:0,y:0,width:base.width,height:base.height))
        lens.image=base.cropping(to:area)
        lens.offset=CGPoint(x:area.minX-clip.minX,y:clip.maxY-area.maxY)
        if let pixel=base.cropping(to:CGRect(x:x,y:y,width:1,height:1)),let c=makeContext(1,1),let data=c.data{
            c.draw(pixel,in:CGRect(x:0,y:0,width:1,height:1))
            let rgb=data.assumingMemoryBound(to:UInt8.self)
            lens.hex=String(format:"#%02X%02X%02X",rgb[0],rgb[1],rgb[2])
        }
        lens.frame=CGRect(x:p.x+180<bounds.width ? p.x+22:p.x-172,y:p.y>176 ? p.y-163:p.y+20,width:148,height:143)
        lens.isHidden=false;lens.needsDisplay=true
    }
    func update(_ p:CGPoint,option:Bool=false){
        point=p
        if !hasSelection {
            let candidate=areas.first{$0.contains(p)} ?? bounds
            if candidate != hover {hover=candidate;refresh()}
        }
        if !hasSelection || option || grip(p) != nil {updateLens(p)} else {lens.isHidden=true}
    }
    override func mouseMoved(with e:NSEvent){update(convert(e.locationInWindow,from:nil),option:e.modifierFlags.contains(.option))}
    override func flagsChanged(with e:NSEvent){if drag == -1 {update(point,option:e.modifierFlags.contains(.option))}}
    override func mouseDown(with e:NSEvent){
        if editor != nil {commit();return}
        let p=convert(e.locationInWindow,from:nil)
        window?.makeFirstResponder(self)
        if hasSelection && selected.contains(p) && e.clickCount>=2 {finish(.copy);return}
        pivot=p;original=selected;point=p;hideBar=false
        if let i=grip(p){drag=i}
        else if hasSelection && selected.contains(p){
            if tool == .text {beginText(p);return}
            if tool == .move || e.modifierFlags.contains(.control) {drag=8}
            else {
                drag=10;undone=[]
                marks.append(Stroke(tool:tool,color:tint,width:thickness,points:[p]))
            }
        } else {
            hover=areas.first{$0.contains(p)} ?? bounds
            drag=9;selected = .zero;tool = .move;marks=[];undone=[];redrawInk()
        }
        lens.isHidden=true;refresh()
    }
    func dragTo(_ p:CGPoint){
        point=p
        switch drag {
        case 9:selected=span(pivot,p)
        case 8:
            let dx=max(-original.minX,min(bounds.maxX-original.maxX,p.x-pivot.x))
            let dy=max(-original.minY,min(bounds.maxY-original.maxY,p.y-pivot.y))
            let delta=CGPoint(x:original.minX+dx-selected.minX,y:original.minY+dy-selected.minY)
            selected=original.offsetBy(dx:dx,dy:dy)
            if !marks.isEmpty {translate(delta);redrawInk()}
        case 0...7:
            let anchor=corners(original)[(drag+4)%8]
            var q=p
            if drag==1 || drag==5 {q.x=original.minX;q.y=p.y;selected=span(q,CGPoint(x:original.maxX,y:anchor.y))}
            else if drag==3 || drag==7 {q.y=original.minY;selected=span(q,CGPoint(x:anchor.x,y:original.maxY))}
            else {selected=span(anchor,p)}
            if !marks.isEmpty {redrawInk()}
        case 10:
            let n=marks.count-1
            if tool != .pen && marks[n].points.count>1 {marks[n].points[1]=p}
            else {marks[n].points.append(p)}
            redrawInk();return
        default:return
        }
        if drag != 8 {updateLens(p)}
        refresh()
    }
    override func mouseDragged(with e:NSEvent){
        let p=convert(e.locationInWindow,from:nil)
        dragTo(CGPoint(x:max(0,min(bounds.width,p.x)),y:max(0,min(bounds.height,p.y))))
    }
    override func mouseUp(with e:NSEvent){
        guard drag >= 0 else {return}
        if drag==9 && !hasSelection {selected=hover}
        if drag<8 && !hasSelection {selected=original}
        drag = -1;lens.isHidden=true;refresh()
    }
    override func otherMouseDown(with e:NSEvent){
        if e.buttonNumber==2 && hasSelection {finish(.pin)}
    }
    override func rightMouseDown(with e:NSEvent){
        if hasSelection {reset()} else {finish(.cancel)}
    }
    func translate(_ delta:CGPoint){
        func moved(_ mark:Stroke)->Stroke {
            var m=mark
            m.points=m.points.map{CGPoint(x:$0.x+delta.x,y:$0.y+delta.y)}
            return m
        }
        marks=marks.map(moved);undone=undone.map(moved)
    }
    func beginText(_ p:CGPoint){
        let f=NSTextField()
        f.font = .systemFont(ofSize:14+thickness*2,weight:.semibold)
        f.textColor=tint;f.backgroundColor=NSColor.black.withAlphaComponent(0.7)
        f.frame=CGRect(x:min(p.x,bounds.width-180),y:min(p.y,bounds.height-34),width:min(360,max(180,bounds.width-p.x)),height:33)
        labelPosition=p;f.delegate=self;editor=f
        addSubview(f);window?.makeFirstResponder(f)
    }
    func commit(_ discard:Bool=false){
        guard let f=editor else {return}
        editor=nil;f.delegate=nil
        if !discard && !f.stringValue.isEmpty {
            marks.append(Stroke(tool:.text,color:tint,width:thickness,points:[labelPosition],text:f.stringValue))
            undone=[];redrawInk()
        }
        f.removeFromSuperview();window?.makeFirstResponder(self);refresh()
    }
    func controlTextDidEndEditing(_ obj:Notification){commit()}
    func control(_ control:NSControl,textView:NSTextView,doCommandBy commandSelector:Selector)->Bool{
        if commandSelector == #selector(cancelOperation(_:)){commit(true);return true}
        if commandSelector == #selector(insertNewline(_:)){commit();return true}
        return false
    }
    func paint(_ ctx:CGContext){
        ctx.saveGState();ctx.clip(to:selected)
        for m in marks {m.draw(ctx,tiles:m.tool == .blocks ? tiles:nil,screen:bounds.size)}
        ctx.restoreGState()
    }
    func draw(_ layer:CALayer,in ctx:CGContext) {
        if layer === ink {paint(ctx)}
    }
    func redrawInk(){
        if marks.isEmpty {ink.setNeedsDisplay();previousInk = .zero;return}
        var dirty=selected
        if drag==10,let m=marks.last,let p=m.points.last,let start=m.points.first {
            let a = m.tool == .pen && m.points.count>1 ? m.points[m.points.count-2] : start
            dirty=span(a,p).insetBy(dx:-40,dy:-40)
        }
        let area=previousInk.isEmpty ? dirty : dirty.union(previousInk)
        previousInk=dirty
        ink.setNeedsDisplay(area.intersection(bounds))
    }
    var previousInk=CGRect.zero
    func render()->CGImage?{
        let r=pixelBox(selected,bounds.size,base)
        guard r.width>0,r.height>0,let cropped=base.cropping(to:r) else {return nil}
        if marks.isEmpty {return cropped}
        guard let c=makeContext(cropped.width,cropped.height) else {return nil}
        c.draw(cropped,in:CGRect(origin:.zero,size:r.size))
        c.scaleBy(x:r.width/selected.width,y:r.height/selected.height)
        c.translateBy(x:-selected.minX,y:-selected.minY)
        paint(c)
        return c.makeImage()
    }
    func reset(){
        commit(true);marks=[];undone=[];selected = .zero;hover = .zero;tool = .move;drag = -1;hideBar=false
        redrawInk();update(point);refresh()
    }
    func finish(_ action:ResultKind){
        guard !isDone else {return}
        commit()
        if action != .cancel && action != .color && !hasSelection {selected=hover.isEmpty ? bounds:hover}
        let result = action == .cancel || action == .color ? nil : render()
        isDone=true
        ink.delegate=nil
        complete?(action,result,selected,lens.hex)
    }
    func undo(_ redo:Bool=false){
        if redo {if let last=undone.popLast(){marks.append(last)}}
        else if let last=marks.popLast(){undone.append(last)}
        redrawInk();refresh()
    }
    @objc func tap(_ sender:NSButton){
        commit()
        if let value=Instrument(rawValue:sender.tag){tool = tool == value ? .move : value}
        switch sender.tag {
        case 10:
            let colors:[NSColor]=[.systemRed,.systemOrange,.yellow,.systemGreen,.systemBlue,.white,.black]
            tint=colors[((colors.firstIndex(of:tint) ?? 0)+1)%colors.count]
        case 11:
            thickness = thickness == 3 ? 6 : (thickness == 6 ? 1.5 : 3)
            sender.toolTip="粗细 \(thickness) pt"
            sender.image=nil;sender.imagePosition = .noImage;sender.title=String(format:"%g",thickness)
        case 12:undo()
        case 13:undo(true)
        case 14:finish(.pin)
        case 15:finish(.save)
        case 16:finish(.cancel)
        case 17:finish(.copy)
        case 18:finish(.ocr)
        case 19:finish(.qr)
        default:break
        }
        refresh()
    }
    override func performKeyEquivalent(with e:NSEvent)->Bool{
        if editor != nil {return super.performKeyEquivalent(with:e)}
        guard e.modifierFlags.contains(.command) else {return super.performKeyEquivalent(with:e)}
        switch e.keyCode {
        case 0:selected=bounds;hover=bounds;lens.isHidden=true;refresh()
        case 8:finish(.copy)
        case 1:finish(.save)
        case 17:finish(.pin)
        case 6:undo(e.modifierFlags.contains(.shift))
        default:return super.performKeyEquivalent(with:e)
        }
        return true
    }
    override func keyDown(with e:NSEvent){
        switch e.keyCode {
        case 53:finish(.cancel)
        case 36,76:finish(.copy)
        case 8:
            updateLens(point)
            if e.modifierFlags.contains(.shift){lens.hex=ColorText.rgb(lens.hex)}
            finish(.color)
        case 31:finish(.ocr)
        case 12:finish(.qr)
        case 49:
            if hasSelection {hideBar.toggle();refresh()}
            else {selected=hover.isEmpty ? bounds:hover;lens.isHidden=true;refresh()}
        case 51,117:undo()
        case 123...126:
            guard hasSelection else {return}
            let step=(e.modifierFlags.contains(.shift) ? 10.0:1.0)/scale
            let d=CGPoint(x:e.keyCode==123 ? -step:(e.keyCode==124 ? step:0),y:e.keyCode==125 ? -step:(e.keyCode==126 ? step:0))
            let next=selected.offsetBy(dx:d.x,dy:d.y)
            if bounds.contains(next) {selected=next;translate(d);redrawInk();refresh()}
        default:break
        }
    }
}

final class Lens:NSView {
    var image:CGImage?
    var offset=CGPoint.zero
    var hex=""
    override func hitTest(_ point:NSPoint)->NSView?{nil}
    override func draw(_ dirtyRect:NSRect){
        guard let c=NSGraphicsContext.current?.cgContext,let image else {return}
        NSColor(white:0.08,alpha:1).setFill();NSBezierPath(roundedRect:bounds,xRadius:8,yRadius:8).fill()
        c.interpolationQuality = .none
        c.draw(image,in:CGRect(x:6+offset.x*8,y:32+offset.y*8,width:CGFloat(image.width)*8,height:CGFloat(image.height)*8))
        c.setStrokeColor(NSColor.white.cgColor);c.setLineWidth(1)
        c.stroke(CGRect(x:69.5,y:79.5,width:9,height:9))
        c.setStrokeColor(NSColor.black.cgColor);c.stroke(CGRect(x:68.5,y:78.5,width:11,height:11))
        (("C  "+hex) as NSString).draw(at:CGPoint(x:26,y:9),withAttributes:[.font:NSFont.monospacedSystemFont(ofSize:13,weight:.medium),.foregroundColor:NSColor.white])
    }
}

extension ToolBox {
    func shoot(_ full:Bool=false){
        if let active=captureWindow?.contentView as? SnipView {active.finish(.cancel);return}
        guard !shooting else {return}
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            feedback("请在系统设置中允许灵序录屏后重开。");return
        }
        let monitors=NSScreen.screens
        guard let screen = full ? monitors.first : (monitors.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main),
              let display=(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {return}
        shooting=true
        let start=CACurrentMediaTime()
        let frame=screen.frame
        let area=CGDisplayBounds(display)
        let restore=manager.window?.isVisible == true
        let settle=restore || manager.drawer.isShown || top?.isVisible == true
        manager.drawer.performClose(nil);top?.orderOut(nil);manager.window?.orderOut(nil)
        Task { @MainActor in
            do {
                if settle {try await Task.sleep(nanoseconds:35_000_000)}
                let shot:CGImage
                if #available(macOS 15.2,*) {
                    shot=try await SCScreenshotManager.captureImage(in:area)
                } else {
                    let share=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
                    guard let d=share.displays.first(where:{$0.displayID==display}) else {throw CocoaError(.fileReadUnknown)}
                    let cfg=SCStreamConfiguration()
                    cfg.width=Int(frame.width*screen.backingScaleFactor);cfg.height=Int(frame.height*screen.backingScaleFactor)
                    cfg.showsCursor=false
                    shot=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:d,excludingWindows:[]),configuration:cfg)
                }
                if full {
                    self.endShot(self.pinAfter ? .pin:.copy,shot,frame,"",restore,fullScreen:true)
                    return
                }
                let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
                let rects=list.compactMap { d -> CGRect? in
                    guard d["kCGWindowLayer"] as? Int == 0,let b=d["kCGWindowBounds"] as? NSDictionary,
                          let r=CGRect(dictionaryRepresentation:b),r.intersects(area),r.width>20,r.height>20 else {return nil}
                    return CGRect(x:r.minX-area.minX,y:area.maxY-r.maxY,width:r.width,height:r.height).intersection(CGRect(origin:.zero,size:frame.size))
                }
                let panel=FreezePanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false,screen:screen)
                panel.setFrame(frame,display:false)
                panel.level = .screenSaver;panel.hasShadow=false;panel.hidesOnDeactivate=false
                panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
                panel.acceptsMouseMovedEvents=true;panel.isReleasedWhenClosed=false
                let view=SnipView(shot,size:frame.size,areas:rects)
                view.complete = { [weak self] action,result,rect,hex in self?.endShot(action,result,rect,hex,restore,origin:frame.origin) }
                panel.contentView=view
                self.captureWindow=panel
                let mouse=NSEvent.mouseLocation
                view.update(CGPoint(x:mouse.x-frame.minX,y:mouse.y-frame.minY))
                panel.makeKeyAndOrderFront(nil);panel.makeFirstResponder(view)
                prefs.set(Int((CACurrentMediaTime()-start)*1000),forKey:"CaptureReadyMS")
            } catch {
                self.shooting=false
                if restore {manager.window?.makeKeyAndOrderFront(nil)}
                self.feedback("截取失败："+error.localizedDescription)
            }
        }
    }
    func endShot(_ action:ResultKind,_ image:CGImage?,_ rect:CGRect,_ hex:String,_ restore:Bool,fullScreen:Bool=false,origin:CGPoint = .zero){
        captureWindow?.orderOut(nil);captureWindow?.close();captureWindow=nil;shooting=false
        if action == .color {
            NSPasteboard.general.clearContents();NSPasteboard.general.setString(hex,forType:.string)
        }
        if let image {
            let picture=NSImage(cgImage:image,size:rect.size)
            switch action {
            case .pin:
                if fullScreen && pinAfter {
                    NSPasteboard.general.clearContents();NSPasteboard.general.writeObjects([picture])
                }
                pin(picture,at:fullScreen ? nil:rect.offsetBy(dx:origin.x,dy:origin.y))
            case .copy:
                NSPasteboard.general.clearContents();NSPasteboard.general.writeObjects([picture])
            case .ocr,.qr:ReadImage.start(image,qr:action == .qr)
            case .save:
                NSApp.activate(ignoringOtherApps:true)
                Photo(picture).save()
            default:break
            }
        }
        if restore && action != .pin {manager.window?.makeKeyAndOrderFront(nil)}
    }
}

extension Manager {
    func checkSnip(){
        let folder=URL(fileURLWithPath:CommandLine.arguments.last!)
        let bg=NSImage(contentsOf:folder.appendingPathComponent("效率工具.png"))!
        let canvas=NSSize(width:1120,height:760)
        let c=CGContext(data:nil,width:2240,height:1520,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(NSColor.systemTeal.cgColor);c.fill(CGRect(x:0,y:0,width:2240,height:1520))
        c.draw(bg.cgImage(forProposedRect:nil,context:nil,hints:nil)!,in:CGRect(x:260,y:118,width:1716,height:1288))
        let shot=c.makeImage()!
        let r=CGRect(x:130,y:59,width:858,height:644)
        let v=SnipView(shot,size:canvas,areas:[r])
        let w=FreezePanel(contentRect:CGRect(origin:CGPoint(x:100,y:100),size:canvas),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        w.contentView=v
        w.makeKeyAndOrderFront(nil);w.makeFirstResponder(v)
        var result:CGImage?
        v.complete={action,image,_,_ in if action == .copy {result=image}}
        func mouse(_ type:NSEvent.EventType,_ x:CGFloat,_ y:CGFloat,_ clicks:Int=1) {
            let e=NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:y),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:clicks,pressure:1)!
            switch type {
            case .leftMouseDown:v.mouseDown(with:e)
            case .leftMouseUp:v.mouseUp(with:e)
            case .leftMouseDragged:v.mouseDragged(with:e)
            default:v.mouseMoved(with:e)
            }
        }
        mouse(.mouseMoved,400,400)
        precondition(v.hover==r && v.lens.hex.count==7)
        mouse(.leftMouseDown,400,400);mouse(.leftMouseUp,400,400)
        precondition(v.selected==r)
        v.reset()
        mouse(.leftMouseDown,304,497)
        let start=CACurrentMediaTime()
        for i in 1...300 {mouse(.leftMouseDragged,304+CGFloat(i)*2,497+CGFloat(i)*0.47)}
        print("300 drag inputs elapsed ms",Int((CACurrentMediaTime()-start)*1000))
        mouse(.leftMouseUp,904,638)
        mouse(.leftMouseDown,904,638);mouse(.leftMouseDragged,964,647);mouse(.leftMouseUp,964,647)
        precondition(v.render()?.width==1320 && v.render()?.height==300)
        let raw=v.render()!
        let reference=shot.cropping(to:CGRect(x:608,y:226,width:1320,height:300))!
        func png(_ cg:CGImage)->Data {NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])!}
        precondition(png(raw)==png(reference))
        v.tap(v.buttons[1]);mouse(.leftMouseDown,320,564);mouse(.leftMouseDragged,481,602);mouse(.leftMouseUp,481,602)
        v.tap(v.buttons[3]);mouse(.leftMouseDown,570,519);mouse(.leftMouseDragged,485,571);mouse(.leftMouseUp,485,571)
        precondition(v.marks.count==2)
        v.undo();precondition(v.marks.count==1);v.undo(true)
        precondition(v.marks.count==2 && png(v.render()!) != png(raw))
        w.displayIfNeeded();CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
            guard let render=v.makeContext(2240,1520) else {fatalError()}
            render.scaleBy(x:2,y:2);v.layer!.render(in:render)
            try! png(render.makeImage()!).write(to:folder.appendingPathComponent("截图标注.png"))
            mouse(.leftMouseDown,488,573,2)
            precondition(result?.width==1320)
            try! png(result!).write(to:folder.appendingPathComponent("选区导出.png"))
            print("PASS 2x crop, resize, overlay, undo/redo, double-click",w.isKeyWindow)
            w.close()
            exit(0)
        }
    }
}
