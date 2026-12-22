import SwiftUI
import Vision
import CoreImage

enum ReadImage {
    static func read(_ image:CGImage,qr:Bool) throws -> String {
        let handler=VNImageRequestHandler(cgImage:image,options:[:])
        if qr {
            let request=VNDetectBarcodesRequest()
            request.symbologies=[.qr]
            try handler.perform([request])
            return (request.results ?? []).compactMap{$0.payloadStringValue}.joined(separator:"\n")
        }
        let request=VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages=["zh-Hans","zh-Hant","en-US"]
        request.usesLanguageCorrection=true
        try handler.perform([request])
        return (request.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n")
    }
    static var busy=false
    static func start(_ image:CGImage,qr:Bool) {
        guard !busy else{NSSound.beep();return}
        busy=true
        let status=NSPanel(contentRect:NSRect(x:0,y:0,width:222,height:54),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        status.level = .floating
        status.contentView=NSHostingView(rootView:HStack{ProgressView().controlSize(.small);Text(qr ? "正在识别二维码…":"正在识别文字…")}.frame(width:222,height:54))
        status.center();status.orderFrontRegardless()
        DispatchQueue.global(qos:.userInitiated).async {
            let result=try? read(image,qr:qr)
            DispatchQueue.main.async {
                status.orderOut(nil);busy=false
                let title=qr ? "二维码内容":"图片文字"
                guard let result,!result.isEmpty else {
                    NSApp.activate(ignoringOtherApps:true)
                    let a=NSAlert();a.messageText=result == nil ? "识别失败，请重试":"未识别到"+title
                    a.informativeText="剪贴板未更改。请尝试框选更清晰的区域。";a.runModal();return
                }
                if let value=editText(title,result,"复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value,forType:.string)
                }
            }
        }
    }
    static func fromImage(_ image:NSImage,qr:Bool) {
        guard let cg=image.cgImage(forProposedRect:nil,context:nil,hints:nil) else{NSSound.beep();return}
        start(cg,qr:qr)
    }
}
func editText(_ title:String,_ value:String,_ action:String)->String? {
    let a=NSAlert()
    a.messageText=title
    let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:410,height:184))
    scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder
    let editor=NSTextView(frame:NSRect(origin:.zero,size:scroll.contentSize))
    editor.isRichText=false;editor.isVerticallyResizable=true;editor.autoresizingMask=[.width]
    editor.textContainer?.widthTracksTextView=true
    editor.textContainerInset=NSSize(width:6,height:8)
    editor.font = .systemFont(ofSize:14);editor.string=value
    scroll.documentView=editor;a.accessoryView=scroll
    a.addButton(withTitle:action);a.addButton(withTitle:"取消")
    NSApp.activate(ignoringOtherApps:true)
    a.window.initialFirstResponder=editor
    guard a.runModal() == .alertFirstButtonReturn,!editor.string.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
    return editor.string
}

extension HistoryStore {
    func savePhrase(_ initial:String=""){
        panel?.orderOut(nil)
        guard let s=editText("常用话术",initial,"保存到收藏") else{return}
        guard !blocked,s.utf8.count <= 10485760 else {
            let a=NSAlert();a.messageText="历史库不可用或内容超过 10 MB";a.runModal();return
        }
        let clip=DeskClip(kind:ClipKind.classify(s),text:s,source:"常用话术",favorite:true)
        if let i=items.firstIndex(where:{$0.same(clip)}) {
            items[i].favorite=true;save()
        } else {add(clip)}
    }
}
enum ColorText {
    static func rgb(_ hex:String)->String {
        guard hex.count==7,hex.first=="#",let n=Int(hex.dropFirst(),radix:16) else{return hex}
        return "rgb(\(n>>16), \((n>>8)&255), \(n&255))"
    }
}
extension Manager {
    @objc func pickColor(){
        let sampler=NSColorSampler()
        sampler.show {color in
            guard let c=color?.usingColorSpace(.sRGB) else{return}
            let hex=String(format:"#%02X%02X%02X",Int((c.redComponent*255).rounded()),Int((c.greenComponent*255).rounded()),Int((c.blueComponent*255).rounded()))
            let a=NSAlert();a.messageText=hex;a.informativeText=ColorText.rgb(hex)
            let swatch=NSView(frame:NSRect(x:0,y:0,width:260,height:44))
            swatch.wantsLayer=true;swatch.layer?.backgroundColor=c.cgColor;swatch.layer?.cornerRadius=8
            a.accessoryView=swatch
            a.addButton(withTitle:"复制 HEX");a.addButton(withTitle:"复制 RGB");a.addButton(withTitle:"取消")
            NSApp.activate(ignoringOtherApps:true)
            let choice=a.runModal()
            guard choice == .alertFirstButtonReturn || choice == .alertSecondButtonReturn else{return}
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(choice == .alertFirstButtonReturn ? hex:ColorText.rgb(hex),forType:.string)
        }
    }
}

final class Updates:ObservableObject {
    static let shared=Updates()
    static let api=URL(string:"https://api.github.com/repos/scene1/lingxu/releases/latest")!
    static let page=URL(string:"https://github.com/scene1/lingxu/releases/latest")!
    struct Release:Decodable {let tag_name:String;let draft:Bool;let prerelease:Bool}
    @Published var automatic=prefs.object(forKey:"AutoUpdates38") as? Bool ?? true {
        didSet {prefs.set(automatic,forKey:"AutoUpdates38");if automatic {check(false)}}
    }
    @Published var busy=false
    @Published var newer=""
    private var timer:Timer?
    static func version(_ tag:String)->[Int]? {
        var parts=(tag.hasPrefix("v") ? String(tag.dropFirst()):tag).components(separatedBy:".")
        guard (2...3).contains(parts.count),parts.allSatisfy({!$0.isEmpty && $0.allSatisfy{$0.isNumber} && Int($0) != nil}) else{return nil}
        if parts.count==2 {parts.append("0")}
        return parts.compactMap{Int($0)}
    }
    func start(){
        check(false)
        timer=Timer.scheduledTimer(withTimeInterval:3600,repeats:true){[weak self] _ in self?.check(false)}
        timer?.tolerance=300
    }
    func check(_ manual:Bool){
        guard !busy,manual || (automatic && Date().timeIntervalSince1970-prefs.double(forKey:"LastCheck38")>=86400) else{return}
        busy=true
        let current=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "3.8"
        var req=URLRequest(url:Self.api,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:12)
        req.setValue("Lingxu/"+current,forHTTPHeaderField:"User-Agent")
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil;config.urlCredentialStorage=nil
        let session=URLSession(configuration:config)
        session.dataTask(with:req){data,response,_ in
            let release=data.flatMap{try? JSONDecoder().decode(Release.self,from:$0)}
            DispatchQueue.main.async {
                self.busy=false
                guard manual || self.automatic else{return}
                let a=NSAlert()
                if (response as? HTTPURLResponse)?.statusCode==200,let release,!release.draft,!release.prerelease,
                   let remote=Self.version(release.tag_name),let local=Self.version(current) {
                    prefs.set(Date().timeIntervalSince1970,forKey:"LastCheck38")
                    self.newer=local.lexicographicallyPrecedes(remote) ? release.tag_name:""
                    if self.newer.isEmpty {
                        guard manual else{return}
                        a.messageText="没有更新的正式版";a.informativeText="当前版本 "+current+"，GitHub 最新版本 "+release.tag_name
                    } else {
                        if !manual && prefs.string(forKey:"UpdateSeen38")==self.newer{return}
                        prefs.set(self.newer,forKey:"UpdateSeen38")
                        a.messageText="灵序 "+self.newer+" 可用"
                        a.informativeText="当前版本 "+current+"。公开包使用临时签名，覆盖固定签名版可能需要重新授权。"
                        a.addButton(withTitle:"查看 GitHub 发布页");a.addButton(withTitle:"稍后")
                    }
                } else {
                    guard manual else{return}
                    a.messageText="未能检查更新";a.informativeText="请稍后重试，或在 GitHub 查看发布页。"
                }
                NSApp.activate(ignoringOtherApps:true)
                let open=a.buttons.count==2
                if a.runModal() == .alertFirstButtonReturn && open {NSWorkspace.shared.open(Self.page)}
            }
        }.resume()
        session.finishTasksAndInvalidate()
    }
}
struct UpdateControl:View {
    @ObservedObject var updates=Updates.shared
    var body:some View {
        Menu(updates.busy ? "正在检查…" : updates.newer.isEmpty ? "版本 "+(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "3.8.1"):"有新版本"){
            Button("检查更新"){updates.check(true)}.disabled(updates.busy)
            Toggle("每天自动检查",isOn:$updates.automatic)
            Button("GitHub 发布页"){NSWorkspace.shared.open(Updates.page)}
        }.controlSize(.small).fixedSize()
    }
}

func testEssentials(){
    precondition(ColorText.rgb("#00AAFF")=="rgb(0, 170, 255)")
    precondition(Updates.version("v3.10")! == [3,10,0])
    precondition(Updates.version("3.7.4")!.lexicographicallyPrecedes(Updates.version("v3.8")!))
    precondition(Updates.version("v3.8-beta")==nil)
    let payload="lingxu-38-test"
    let qr=CIFilter(name:"CIQRCodeGenerator",parameters:["inputMessage":Data(payload.utf8)])!.outputImage!
    let large=qr.transformed(by:CGAffineTransform(scaleX:12,y:12))
    let pad=large.extent.insetBy(dx:-60,dy:-60)
    let cg=CIContext().createCGImage(large.composited(over:CIImage(color:.white)),from:pad)!
    let decoded=try? ReadImage.read(cg,qr:true)
    guard decoded==payload else{print("QR failed");exit(1)}
    print("PASS QR, color and version checks")
    let img=NSImage(size:NSSize(width:840,height:168),flipped:false){rect in
        NSColor.white.setFill();rect.fill()
        ("灵序测试 HELLO" as NSString).draw(at:CGPoint(x:60,y:36),withAttributes:[.font:NSFont.systemFont(ofSize:66),.foregroundColor:NSColor.black])
        return true
    }
    let recognized=try? ReadImage.read(img.cgImage(forProposedRect:nil,context:nil,hints:nil)!,qr:false)
    print("OCR sample",recognized ?? "failed")
    guard let recognized,recognized.contains("测试"),recognized.uppercased().contains("HELLO") else{exit(1)}
    print("PASS local OCR")
}
