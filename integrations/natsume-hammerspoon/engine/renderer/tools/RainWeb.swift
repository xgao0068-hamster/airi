// 下雨对照·网页那一半：短暂开一个透明的 WKWebView 窗口，打开真的 桌面宿主.html，setScale 2 + setWeather rain，
// 人物藏起来（只看雨），截一张后关掉退出。和原生 --shell 的下雨截图并排看观感（tools/shell_accept.sh 下雨 段调它）。
// 编译：xcrun swiftc -O $PWD/tools/RainWeb.swift -o <tmp>/雨网页
// 运行：雨网页 <Hammerspoon-界面设计 目录> <x> <y> <截图区域 x y w h> <截图.png>
import AppKit
import WebKit

let a = CommandLine.arguments
guard a.count == 9, let x = Double(a[2]), let y = Double(a[3]) else {
    FileHandle.standardError.write("用法：雨网页 <Hammerspoon-界面设计> x y 截x 截y 截w 截h 截图.png\n".data(using: .utf8)!)
    exit(2)
}
let root = URL(fileURLWithPath: a[1]).standardizedFileURL
let region = "\(a[4]),\(a[5]),\(a[6]),\(a[7])", shot = a[8]
let (w, h) = (236.0, 282.0)

final class Bridge: NSObject, WKScriptMessageHandler {
    var onReady: (() -> Void)?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if let d = m.body as? [String: Any], d["type"] as? String == "ready" { onReady?(); onReady = nil }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let top = NSScreen.screens[0].frame.maxY
let win = NSPanel(contentRect: NSRect(x: x, y: top - y - h, width: w, height: h), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
win.isOpaque = false
win.backgroundColor = .clear
win.hasShadow = false
win.ignoresMouseEvents = true
win.level = NSWindow.Level(rawValue: 1001)
let bridge = Bridge()
let cfg = WKWebViewConfiguration()
cfg.userContentController.add(bridge, name: "natsume")
let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: w, height: h), configuration: cfg)
wv.setValue(false, forKey: "drawsBackground")
win.contentView = wv
win.orderFrontRegardless()
bridge.onReady = {
    wv.evaluateJavaScript("document.getElementById('cam').style.visibility='hidden';window.natsume.setScale({k:2});window.natsume.setWeather({kind:'rain'});1") { _, e in
        if let e = e { print("出错", e); exit(1) }
        // 等雨下一会儿（雨丝从上面落进来）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R", region, shot]
            try! p.run()
            p.waitUntilExit()
            win.close()
            exit(0)
        }
    }
}
wv.loadFileURL(root.appendingPathComponent("语音助手/桌面宿主.html"), allowingReadAccessTo: root.deletingLastPathComponent())
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("30 秒没等到页面 ready"); exit(1) }
app.run()
