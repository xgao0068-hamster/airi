// 毛玻璃对照（去网页第 2 步第 3 项）：在屏幕左上角短暂开几个测试窗口，截一张图就全关掉退出（约 3 秒）。
// 一张图两行：上行深色桌面、下行浅色桌面（底图是这里画的假桌面：字、色块、亮圆，好看出糊得怎样）；
// 每行三个气泡并排，同一句话、同一块底图：
//   网页（现在）       —— WKWebView 打开真的 桌面宿主.html + core/compare/reference-page/bubble.js（11-12 删网页后从 natsume/ 挪过去），backdrop-filter: blur(24px) saturate(1.3)
//   (a) NSVisualEffectView —— 系统材质（behindWindow、深色外观），上面贴原生渲染器画的气泡图
//   (b) CABackdropLayer    —— 私有层，windowServerAware，滤镜 gaussianBlur 24（inputNormalizeEdges）+ colorSaturate 1.3（和 WebKit 一样的做法），上面贴同一张图
// 原生气泡图用 `natsume-render 气泡` 出的 2 倍深色图（底色 42% + 外框 + 字，和网页 CSS 同规格）。
// 编译：xcrun swiftc -O FrostedGlassCompare.swift -o <tmp>/毛玻璃对照
// 运行：毛玻璃对照 <Hammerspoon-界面设计 目录> <原生气泡.png> <句> <截图.png> [材质=hudWindow]
//   材质可选 hudWindow / underWindowBackground / popover / menu / sidebar / fullScreenUI / windowBackground
// 窗口都 ignoresMouseEvents、不激活（前台应用不变）；截图用系统的 screencapture -R。
import AppKit
import QuartzCore
import WebKit

let args = CommandLine.arguments
guard args.count >= 5 else {
    FileHandle.standardError.write("用法：毛玻璃对照 <Hammerspoon-界面设计 目录> <原生气泡.png> <句> <截图.png> [材质]\n".data(using: .utf8)!)
    exit(2)
}
let root = URL(fileURLWithPath: args[1]).standardizedFileURL   // 带 .. 的路径先规整，不然 allowingReadAccessTo 的上一级算错、zhimo.css 读不到
let bubbleImg = NSImage(contentsOfFile: args[2])!
let sentence = args[3]
let shot = args[4]
let materialName = args.count > 5 ? args[5] : "hudWindow"
let materials: [String: NSVisualEffectView.Material] = [
    "hudWindow": .hudWindow, "underWindowBackground": .underWindowBackground, "popover": .popover, "menu": .menu,
    "sidebar": .sidebar, "fullScreenUI": .fullScreenUI, "windowBackground": .windowBackground,
]

// 气泡图是 2 倍像素
let bw = CGFloat(bubbleImg.representations[0].pixelsWide) / 2, bh = CGFloat(bubbleImg.representations[0].pixelsHigh) / 2
bubbleImg.size = NSSize(width: bw, height: bh)

let margin: CGFloat = 40, gap: CGFloat = 60, labelH: CGFloat = 34
let W = margin * 2 + bw * 3 + gap * 2
let rowH = margin + labelH + bh + margin
let H = rowH * 2
let screen = NSScreen.screens[0]
let top: CGFloat = 60, left: CGFloat = 20
// Cocoa 坐标（左下原点）
func rectFromTop(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: screen.frame.minX + x, y: screen.frame.maxY - y - h, width: w, height: h)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func window(_ r: NSRect, level: Int) -> NSWindow {
    let w = NSWindow(contentRect: r, styleMask: .borderless, backing: .buffered, defer: false)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.hasShadow = false
    w.ignoresMouseEvents = true
    w.level = NSWindow.Level(rawValue: level)
    w.isReleasedWhenClosed = false
    return w
}

// —— 假桌面 ——
func drawRow(_ y0: CGFloat, dark: Bool) {
    let bg = dark ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1) : NSColor(srgbRed: 0.95, green: 0.95, blue: 0.94, alpha: 1)
    bg.setFill()
    NSRect(x: 0, y: y0, width: W, height: rowH).fill()
    let ink = dark ? NSColor.white : NSColor.black
    let labels = ["网页（现在）", "(a) NSVisualEffectView · \(materialName)", "(b) CABackdropLayer · 模糊 24 饱和 1.3"]
    for c in 0..<3 {
        let x = margin + CGFloat(c) * (bw + gap)
        let by = y0 + margin + labelH          // 气泡顶（翻转坐标）
        (labels[c] + (dark ? " · 深底" : " · 浅底") as NSString).draw(at: NSPoint(x: x, y: y0 + margin), withAttributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: ink,
        ])
        // 色块和亮圆：一半压在气泡底下
        let colors: [NSColor] = dark
            ? [NSColor(srgbRed: 0.93, green: 0.52, blue: 0.20, alpha: 1), NSColor(srgbRed: 0.20, green: 0.55, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.30, green: 0.75, blue: 0.45, alpha: 1)]
            : [NSColor(srgbRed: 0.85, green: 0.20, blue: 0.20, alpha: 1), NSColor(srgbRed: 0.15, green: 0.40, blue: 0.85, alpha: 1), NSColor(srgbRed: 0.95, green: 0.75, blue: 0.10, alpha: 1)]
        for (k, col) in colors.enumerated() {
            col.setFill()
            NSRect(x: x - 20 + CGFloat(k) * 120, y: by + bh * 0.55, width: 90, height: bh * 0.45 + 30).fill()
        }
        (dark ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.25, alpha: 1)).setFill()
        NSBezierPath(ovalIn: NSRect(x: x + bw - 70, y: by - 25, width: 100, height: 100)).fill()
        // 一排排字：气泡底下透出来的字是最考验可读性的
        let txt = "纸墨 Natsume 02:11 · 桌面上的窗口文字 The quick brown fox 夏目 ~/LocalWorkSpace"
        var ty = by - 6
        while ty < by + bh + 10 {
            (txt as NSString).draw(at: NSPoint(x: x - 30, y: ty), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
            ty += 18
        }
    }
}
let bgImage = NSImage(size: NSSize(width: W, height: H), flipped: true) { _ in
    drawRow(0, dark: true)
    drawRow(rowH, dark: false)
    return true
}
let bgWin = window(rectFromTop(left, top, W, H), level: 1000)
let bgView = NSImageView(frame: NSRect(x: 0, y: 0, width: W, height: H))
bgView.image = bgImage
bgView.imageScaling = .scaleNone
bgWin.contentView = bgView
bgWin.orderFrontRegardless()

var keep: [AnyObject] = []
var pendingWeb = 0
func bubbleRect(row: Int, col: Int) -> NSRect {
    rectFromTop(left + margin + CGFloat(col) * (bw + gap), top + CGFloat(row) * rowH + margin + labelH, bw, bh)
}

// —— 网页版 ——
final class Bridge: NSObject, WKScriptMessageHandler {
    var onReady: (() -> Void)?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if let d = m.body as? [String: Any], d["type"] as? String == "ready" { onReady?(); onReady = nil }
    }
}
func webBubble(row: Int, done: @escaping () -> Void) {
    let r = bubbleRect(row: row, col: 0)
    let w = window(r, level: 1001)
    let bridge = Bridge()
    let cfg = WKWebViewConfiguration()
    cfg.userContentController.add(bridge, name: "natsume")
    let wv = WKWebView(frame: NSRect(origin: .zero, size: r.size), configuration: cfg)
    wv.setValue(false, forKey: "drawsBackground")
    w.contentView = wv
    w.orderFrontRegardless()
    keep += [w, bridge, wv]
    bridge.onReady = {
        let patch = try! String(contentsOf: root.appendingPathComponent("engine/core/compare/reference-page/bubble.js"), encoding: .utf8)
        let js = "(" + patch + ")();" + """
        document.head.insertAdjacentHTML('beforeend','<style>#cam,#rain{display:none!important}#bubble{left:0!important;right:auto!important;top:0!important;bottom:auto!important}</style>');
        回话框(\(String(data: try! JSONSerialization.data(withJSONObject: [sentence]), encoding: .utf8)!)[0]);
        document.querySelector('#bubble .hd') && (document.querySelector('#bubble .hd').innerHTML = '<b>夏目</b> · 02:11');
        1
        """
        wv.evaluateJavaScript(js) { _, e in
            if let e = e { print("网页补丁出错", e); exit(1) }
            done()
        }
    }
    wv.loadFileURL(root.appendingPathComponent("语音助手/桌面宿主.html"), allowingReadAccessTo: root.deletingLastPathComponent())
}

// —— (a) NSVisualEffectView ——
func vevBubble(row: Int) {
    let r = bubbleRect(row: row, col: 1)
    let w = window(r, level: 1001)
    let v = NSVisualEffectView(frame: NSRect(origin: .zero, size: r.size))
    v.material = materials[materialName] ?? .hudWindow
    v.blendingMode = .behindWindow
    v.state = .active
    v.appearance = NSAppearance(named: .darkAqua)
    let iv = NSImageView(frame: v.bounds)
    iv.image = bubbleImg
    iv.imageScaling = .scaleNone
    v.addSubview(iv)
    w.contentView = v
    w.orderFrontRegardless()
    keep.append(w)
}

// —— (b) CABackdropLayer ——
func caFilter(_ type: String) -> NSObject {
    let cls: AnyObject = NSClassFromString("CAFilter")!
    return cls.perform(NSSelectorFromString("filterWithType:"), with: type).takeUnretainedValue() as! NSObject
}
func backdropBubble(row: Int) {
    let r = bubbleRect(row: row, col: 2)
    let w = window(r, level: 1001)
    let v = NSView(frame: NSRect(origin: .zero, size: r.size))
    v.wantsLayer = true
    let BL = NSClassFromString("CABackdropLayer") as! CALayer.Type
    let bl = BL.init()
    bl.frame = v.bounds
    bl.setValue(true, forKey: "windowServerAware")
    // inputNormalizeEdges 要开（11-12 实测：不开时边上糊不开，背后的字几乎原样透出来；开了和网页的 backdrop-filter 几乎一样）
    // 试参数用的环境变量：CA_RADIUS（默认 24）、CA_SCALE（backdrop 的采样缩放，默认不设）、CA_NORMALIZE=0（关掉 inputNormalizeEdges）
    let env = ProcessInfo.processInfo.environment
    let blur = caFilter("gaussianBlur"); blur.setValue(Double(env["CA_RADIUS"] ?? "") ?? 24, forKey: "inputRadius")
    if env["CA_NORMALIZE"] != "0" { blur.setValue(true, forKey: "inputNormalizeEdges") }
    if let sc = env["CA_SCALE"].flatMap(Double.init) { bl.setValue(sc, forKey: "scale") }
    let sat = caFilter("colorSaturate"); sat.setValue(1.3, forKey: "inputAmount")
    bl.filters = [blur, sat]
    v.layer!.addSublayer(bl)
    let img = CALayer()
    img.frame = v.bounds
    img.contents = bubbleImg
    img.contentsScale = 2
    v.layer!.addSublayer(img)
    w.contentView = v
    w.orderFrontRegardless()
    keep.append(w)
}

for row in 0..<2 { vevBubble(row: row); backdropBubble(row: row) }
pendingWeb = 2
for row in 0..<2 {
    webBubble(row: row) {
        pendingWeb -= 1
        if pendingWeb > 0 { return }
        // 等窗口服务器把模糊合成好再截
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R", "\(Int(left)),\(Int(top)),\(Int(W)),\(Int(H))", shot]
            try! p.run()
            p.waitUntilExit()
            for case let w as NSWindow in keep { w.close() }
            bgWin.close()
            print("截好了：\(shot)（\(Int(W))×\(Int(H)) 点）")
            exit(p.terminationStatus)
        }
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("30 秒没等到网页"); exit(1) }
app.run()
