import SwiftUI
import UniformTypeIdentifiers

enum Brush:String,CaseIterable {
    case move = "移动",pen = "画笔",box = "方框",arrow = "箭头"
    var icon:String {
        switch self {case .move:return "hand.draw";case .pen:return "pencil";case .box:return "rectangle";case .arrow:return "arrow.up.right"}
    }
}
struct Mark {
    let tool:Brush
    let color:NSColor
    var points:[CGPoint]
    func draw(in rect:CGRect){
        guard points.count>1 else {return}
        let pts = points.map{CGPoint(x:$0.x*rect.width,y:$0.y*rect.height)}
        let first = pts.first!, last = pts.last!
        let p = NSBezierPath()
        p.lineWidth = max(1,min(rect.width,rect.height)*0.006)
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        p.move(to:first)
        switch tool {
        case .box:p.appendRect(CGRect(x:min(first.x,last.x),y:min(first.y,last.y),width:abs(last.x-first.x),height:abs(last.y-first.y)))
        case .pen:for point in pts.dropFirst(){p.line(to:point)}
        case .arrow:
            p.line(to:last)
            let a = atan2(last.y-first.y,last.x-first.x)
            for offset in [-0.5,0.5] {
                p.move(to:last)
                p.line(to:CGPoint(x:last.x-p.lineWidth*5*cos(a+offset),y:last.y-p.lineWidth*5*sin(a+offset)))
            }
        default:return
        }
        color.setStroke();p.stroke()
    }
}

final class Photo:ObservableObject {
    let source:NSImage
    @Published var brush = Brush.move
    @Published var color = Color.red
    @Published var marks = [Mark]()
    weak var panel:NSPanel?
    init(_ image:NSImage){source=image}
    func render()->NSImage {
        guard !marks.isEmpty else {return source}
        let size = source.size
        let w = max(source.representations.first?.pixelsWide ?? 0,Int(size.width),1)
        let h = max(source.representations.first?.pixelsHigh ?? 0,Int(size.height),1)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else {return source}
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        let rect = CGRect(origin:.zero,size:size)
        source.draw(in:rect)
        marks.forEach{$0.draw(in:rect)}
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size:size);image.addRepresentation(bitmap)
        return image
    }
    func copy(){
        let image = render()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
    func save(){
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "灵序截图.png"
        dialog.allowedContentTypes = [.png]
        guard dialog.runModal() == .OK,let file = dialog.url else {return}
        do {
            guard let raw = render().tiffRepresentation, let png = NSBitmapImageRep(data:raw)?.representation(using:.png,properties:[:]) else {throw CocoaError(.fileWriteUnknown)}
            try png.write(to:file,options:.atomic)
        } catch {NSAlert(error:error).runModal()}
    }
}

/// Borderless window: its content bounds always equal the image bounds.
final class PinWindow:NSPanel {
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
    var canvas:InkView { contentView as! InkView }
    override func cancelOperation(_ sender:Any?){canvas.escape()}
    override func performClose(_ sender:Any?){canvas.dismiss(false)}
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if event.modifierFlags.contains(.command),canvas.command(event.keyCode) {return true}
        return super.performKeyEquivalent(with:event)
    }
}

final class InkView:NSView {
    let photo:Photo
    weak var box:ToolBox?
    var panel:PinWindow? {window as? PinWindow}
    private var palette:NSPanel?
    private var previousFrame:CGRect?
    private var origin:CGPoint?
    private var lastFrame:CGRect = .zero
    private var drawing = false
    private var undoStack = [Mark]()
    var editing:Bool {palette != nil}
    private(set) var showsOutline=true {
        didSet {needsDisplay=true}
    }
    // Window decoration only. Photo.render always draws the source and annotations.
    private func drawOutline(){
        guard showsOutline,min(bounds.width,bounds.height)>=6 else{return}
        let scale=window?.backingScaleFactor ?? 1
        let outer=(1.5*scale).rounded()/scale
        let inner=1/scale
        func stroke(_ color:NSColor,_ inset:CGFloat,_ width:CGFloat){
            color.setStroke()
            let d=inset+width/2
            let line=NSBezierPath(rect:bounds.insetBy(dx:d,dy:d))
            line.lineWidth=width
            line.stroke()
        }
        stroke(NSColor(srgbRed:0.0,green:0.65,blue:0.68,alpha:1),0,outer)
        stroke(.white.withAlphaComponent(0.92),outer,inner)
    }
    init(_ image:NSImage,owner:ToolBox,size:CGSize){
        photo=Photo(image);box=owner
        super.init(frame:CGRect(origin:.zero,size:size))
        autoresizingMask=[.width,.height]
    }
    required init?(coder:NSCoder){fatalError()}
    override var acceptsFirstResponder:Bool {true}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func draw(_ dirtyRect:NSRect) {
        NSColor.clear.setFill();dirtyRect.fill(using:.copy)
        photo.source.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:[.interpolation:NSImageInterpolation.high.rawValue])
        photo.marks.forEach{$0.draw(in:bounds)}
        drawOutline()
    }
    override func resetCursorRects(){
        addCursorRect(bounds,cursor:photo.brush == .move ? .openHand:.crosshair)
    }
    func point(_ event:NSEvent)->CGPoint{
        let p = convert(event.locationInWindow,from:nil)
        return CGPoint(x:p.x/max(1,bounds.width),y:p.y/max(1,bounds.height))
    }
    override func mouseDown(with event:NSEvent) {
        guard let w=panel else {return}
        w.makeKey();w.makeFirstResponder(self)
        if event.modifierFlags.contains(.control) {rightMouseDown(with:event);return}
        if event.clickCount==2 {
            if event.modifierFlags.contains(.shift) {thumbnail()} else {dismiss(false)}
            return
        }
        if photo.brush == .move {
            origin=NSEvent.mouseLocation;lastFrame=w.frame
        } else {
            drawing=true;undoStack.removeAll()
            photo.marks.append(Mark(tool:photo.brush,color:NSColor(photo.color),points:[point(event)]))
        }
    }
    override func mouseDragged(with event:NSEvent){
        if let p=origin {
            let q=NSEvent.mouseLocation
            panel?.setFrameOrigin(CGPoint(x:lastFrame.minX+q.x-p.x,y:lastFrame.minY+q.y-p.y))
            positionPalette()
        } else if drawing,!photo.marks.isEmpty {
            let n=photo.marks.count-1
            if photo.brush != .pen && photo.marks[n].points.count>1 {photo.marks[n].points[1]=point(event)}
            else {photo.marks[n].points.append(point(event))}
            needsDisplay=true
        }
    }
    override func mouseUp(with event:NSEvent){origin=nil;drawing=false}
    override func otherMouseDown(with event:NSEvent){if event.buttonNumber==2 {reset()}}
    func resize(_ factor:CGFloat,anchor:CGPoint?=nil) {
        guard let w=panel else {return}
        let old=w.frame
        let size=photo.source.size
        let p=anchor ?? CGPoint(x:old.midX,y:old.midY)
        let zoom=max(min(1,36/max(size.width,size.height)),min(8,old.width/size.width*factor))
        let ratio=zoom*size.width/old.width
        let rect=CGRect(x:p.x+(old.minX-p.x)*ratio,y:p.y+(old.minY-p.y)*ratio,width:size.width*zoom,height:size.height*zoom)
        w.setFrame(rect,display:true);positionPalette()
    }
    override func scrollWheel(with event:NSEvent){
        guard let w=panel else {return}
        let dy=event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? 0.008:0.09)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            w.alphaValue=max(0.15,min(1,w.alphaValue+dy))
        } else {resize(exp(max(-0.4,min(0.4,dy))),anchor:NSEvent.mouseLocation)}
    }
    func reset(){
        guard let w=panel else {return}
        previousFrame=nil;w.alphaValue=1;resize(photo.source.size.width/w.frame.width)
    }
    func thumbnail(){
        guard let w=panel else {return}
        if let restore=previousFrame {
            w.setFrame(CGRect(origin:w.frame.origin,size:restore.size),display:true);previousFrame=nil
        } else {
            previousFrame=w.frame
            resize(min(0.5,140/max(w.frame.width,w.frame.height)),anchor:w.frame.origin)
        }
        positionPalette()
    }
    func command(_ code:UInt16)->Bool {
        switch code {
        case 13:dismiss(false)
        case 8:photo.copy()
        case 1:photo.save()
        case 6:undo()
        case 16:redo()
        case 24:panel?.alphaValue=min(1,(panel?.alphaValue ?? 1)+0.1)
        case 27:panel?.alphaValue=max(0.15,(panel?.alphaValue ?? 1)-0.1)
        default:return false
        }
        return true
    }
    override func keyDown(with event:NSEvent) {
        if event.modifierFlags.contains(.command),command(event.keyCode){return}
        switch event.keyCode {
        case 53:if event.modifierFlags.contains(.shift){dismiss(true)}else{escape()}
        case 49:togglePalette()
        case 24:resize(1.1)
        case 27:resize(1/1.1)
        case 29:reset()
        default:super.keyDown(with:event)
        }
    }
    func escape(){if editing {hidePalette()}else{dismiss(false)}}
    func dismiss(_ permanently:Bool){
        guard let w=panel else {return}
        hidePalette();origin=nil;drawing=false
        if permanently {box?.destroy(w)}else{box?.shelve(w)}
    }
    func undo(){if let mark=photo.marks.popLast(){undoStack.append(mark);needsDisplay=true}}
    func redo(){if let mark=undoStack.popLast(){photo.marks.append(mark);needsDisplay=true}}
    func positionPalette(){
        guard let w=panel,let pal=palette,let area=w.screen?.visibleFrame else {return}
        let f=w.frame
        let y=f.minY-pal.frame.height-6
        pal.setFrameOrigin(CGPoint(x:max(area.minX,min(f.midX-pal.frame.width/2,area.maxX-pal.frame.width)),y:y>=area.minY ? y:min(f.maxY+6,area.maxY-pal.frame.height)))
    }
    func hidePalette(){
        photo.brush = .move
        if let pal=palette {panel?.removeChildWindow(pal);pal.orderOut(nil);pal.close();palette=nil}
        window?.invalidateCursorRects(for:self)
    }
    func togglePalette(){
        if editing {hidePalette();return}
        guard let w=panel else {return}
        let pal=NSPanel(contentRect:NSRect(x:0,y:0,width:334,height:40),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        pal.isReleasedWhenClosed=false;pal.hidesOnDeactivate=false;pal.isOpaque=false;pal.backgroundColor = .clear
        pal.level = .floating;pal.appearance=NSAppearance(named:.darkAqua)
        let strip=NSView(frame:NSRect(x:0,y:0,width:334,height:40))
        strip.wantsLayer=true;strip.layer?.backgroundColor=NSColor(white:0.1,alpha:0.97).cgColor;strip.layer?.cornerRadius=10
        let symbols=Brush.allCases.map{$0.icon}+["circle.fill","arrow.uturn.backward","arrow.uturn.forward","doc.on.doc","square.and.arrow.down","xmark"]
        let titles=Brush.allCases.map{$0.rawValue}+["切换颜色","撤销","重做","复制","另存为","收起工具栏"]
        for (i,icon) in symbols.enumerated() {
            let button=NSButton(frame:NSRect(x:7+i*32,y:5,width:30,height:30))
            button.image=NSImage(systemSymbolName:icon,accessibilityDescription:titles[i])
            button.isBordered=false;button.title="";button.imagePosition = .imageOnly
            button.tag=i;button.toolTip=titles[i];button.action = #selector(tool(_:));button.target=self
            strip.addSubview(button)
        }
        pal.contentView=strip;palette=pal
        w.addChildWindow(pal,ordered:.above);positionPalette();paintTools()
        pal.orderFrontRegardless()
    }
    func paintTools(){
        for case let b as NSButton in palette?.contentView?.subviews ?? [] {
            b.contentTintColor = b.tag==4 ? NSColor(photo.color) : (b.tag==Brush.allCases.firstIndex(of:photo.brush) ? .systemMint:.white)
        }
        window?.invalidateCursorRects(for:self)
    }
    @objc func tool(_ b:NSButton){
        switch b.tag {
        case 0...3:photo.brush=Brush.allCases[b.tag]
        case 4:
            let colors:[Color]=[.red,.orange,.yellow,.green,.blue,.purple,.white,.black]
            photo.color=colors[((colors.firstIndex(of:photo.color) ?? 0)+1)%colors.count]
        case 5:undo()
        case 6:redo()
        case 7:photo.copy()
        case 8:photo.save()
        default:hidePalette()
        }
        paintTools();panel?.makeKey()
    }
    override func rightMouseDown(with event:NSEvent){
        panel?.makeKey()
        let menu=NSMenu()
        func add(_ text:String,_ tag:Int){
            let item=menu.addItem(withTitle:text,action:#selector(menuAction(_:)),keyEquivalent:"")
            item.target=self;item.tag=tag
        }
        add(editing ? "收起工具栏　空格":"标注　空格",1)
        add("识别文字…",11);add("识别二维码…",12)
        add("复制　⌘C",2);add("另存为…　⌘S",3)
        menu.addItem(.separator())
        add("原始大小与不透明度　中键",4)
        add("切换缩略图　⇧ 双击",5)
        add("切换透明度",9)
        add(showsOutline ? "隐藏贴图边框":"显示贴图边框",10)
        menu.addItem(.separator())
        add("隐藏所有贴图"+manager.keys.suffix(.hide),6)
        add("关闭贴图　Esc / 双击",7)
        add("销毁贴图　⇧Esc",8)
        NSMenu.popUpContextMenu(menu,with:event,for:self)
    }
    @objc func menuAction(_ sender:NSMenuItem){
        switch sender.tag {
        case 1:togglePalette()
        case 2:photo.copy()
        case 3:photo.save()
        case 4:reset()
        case 5:thumbnail()
        case 6:box?.togglePhotos()
        case 7:dismiss(false)
        case 8:dismiss(true)
        case 10:showsOutline.toggle()
        case 11,12:ReadImage.fromImage(photo.render(),qr:sender.tag==12)
        case 9:panel?.alphaValue=(panel?.alphaValue ?? 1)<1 ? 1:0.55
        default:break
        }
    }
}

extension ToolBox {
    func pin(_ image:NSImage,at place:CGRect?=nil) {
        guard image.size.width>0,image.size.height>0 else {return}
        let screen=NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main
        let area=screen?.visibleFrame ?? CGRect(x:0,y:0,width:900,height:700)
        let factor=place == nil ? min(1,area.width*0.90/image.size.width,area.height*0.90/image.size.height):1
        let size=CGSize(width:image.size.width*factor,height:image.size.height*factor)
        let rect=place ?? CGRect(x:area.midX-size.width/2,y:area.midY-size.height/2,width:size.width,height:size.height)
        let w=PinWindow(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        w.isOpaque=false;w.backgroundColor = .clear;w.hasShadow=true
        w.level = .floating;w.hidesOnDeactivate=false;w.isReleasedWhenClosed=false
        w.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        let canvas=InkView(image,owner:self,size:size)
        canvas.photo.panel=w;w.contentView=canvas
        w.setFrame(rect,display:true);w.delegate=self
        photos.append(w)
        w.makeKeyAndOrderFront(nil);w.makeFirstResponder(canvas)
    }
    func shelve(_ w:PinWindow){
        guard photos.contains(where:{$0===w}) else {return}
        if let old=lastClosed {destroy(old)}
        photos.removeAll{$0===w};w.ignoresMouseEvents=false;w.orderOut(nil)
        lastClosed=w
        closeStamp=NSPasteboard.general.changeCount
    }
    func destroy(_ w:PinWindow){
        if lastClosed === w {lastClosed=nil}
        photos.removeAll{$0===w}
        w.canvas.hidePalette();w.delegate=nil;w.close()
    }
    func reopen(){
        guard let w=lastClosed else {return}
        lastClosed=nil;photos.append(w)
        if !NSScreen.screens.contains(where:{$0.visibleFrame.intersects(w.frame)}){w.center()}
        w.makeKeyAndOrderFront(nil);w.makeFirstResponder(w.canvas)
    }
    func clipboard(){
        if lastClosed != nil && closeStamp == NSPasteboard.general.changeCount {reopen();return}
        guard let image=NSImage(pasteboard:.general) else {
            if lastClosed != nil {reopen()} else {feedback("剪贴板里还没有图片。")}
            return
        }
        pin(image)
    }
}

func testPinLifecycle(_ tools:ToolBox){
    let w=tools.photos[0]
    let v=w.canvas
    let rect=w.frame
    precondition(!w.styleMask.contains(.titled) && w.contentRect(forFrameRect:rect)==rect)
    precondition(w.childWindows?.isEmpty != false && v.bounds.size==rect.size)
    precondition(w.hasShadow && v.showsOutline)
    func preview()->Data {
        let bitmap=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
        v.cacheDisplay(in:v.bounds,to:bitmap)
        return bitmap.representation(using:.png,properties:[:])!
    }
    let toggle=NSMenuItem()
    toggle.tag=10
    let outlined=preview()
    let export=v.photo.render().tiffRepresentation!
    v.menuAction(toggle)
    precondition(!v.showsOutline && preview() != outlined && w.frame==rect)
    precondition(export==v.photo.render().tiffRepresentation)
    v.menuAction(toggle)
    precondition(v.showsOutline && preview()==outlined)
    print("PASS visible outline, toggle, shadow and unchanged image")
    func key(_ code:UInt16,_ mods:NSEvent.ModifierFlags = []){
        let e=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:mods,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)!
        v.keyDown(with:e)
    }
    func doubleClick(_ shift:Bool){
        let e=NSEvent.mouseEvent(with:.leftMouseDown,location:CGPoint(x:10,y:10),modifierFlags:shift ? [.shift]:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:1,clickCount:2,pressure:1)!
        v.mouseDown(with:e)
    }
    v.photo.marks.append(Mark(tool:.pen,color:.green,points:[.zero,CGPoint(x:1,y:1)]))
    let marked=v.photo.render().tiffRepresentation!
    v.menuAction(toggle)
    precondition(marked==v.photo.render().tiffRepresentation)
    v.menuAction(toggle)
    key(49);precondition(v.editing && w.childWindows?.count==1)
    key(53);precondition(!v.editing && w.isVisible)
    doubleClick(true);precondition(w.frame.width<rect.width)
    doubleClick(true);precondition(w.frame.size==rect.size)
    doubleClick(false);precondition(tools.photos.isEmpty && tools.lastClosed===w && !w.isVisible)
    tools.reopen();precondition(w.isVisible && v.photo.marks.count==1 && tools.lastClosed==nil)
    key(13,.command);precondition(tools.lastClosed===w)
    tools.reopen()
    key(53);precondition(tools.lastClosed===w && !w.isVisible)
    tools.reopen()
    let image=v.photo.source
    key(53,.shift);precondition(tools.lastClosed==nil && tools.photos.isEmpty && !w.isVisible)
    tools.pin(image,at:rect)
    precondition(tools.photos[0].frame==rect)
    print("PASS borderless, exact frame, space, Esc, Cmd-W, thumbnail, double-click, restore with ink, Shift-Esc")
}
