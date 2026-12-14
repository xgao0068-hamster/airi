// 气泡断行·WKWebView 参考（用户桌面上就是 WKWebView 在画）：屏幕外的 WKWebView 打开真的 桌面宿主.html，
// 补上 core/compare/reference-page/bubble.js（11-12 删网页后从 natsume/ 挪过去），逐句调 回话框(句) 量 w / h 和每行文字（页面里的量法在 bubble-measure.js，和 Chrome 版共用）。
// 编译：xcrun swiftc -O BubbleWK.swift -o <tmp>/气泡WK
// 运行：气泡WK <Hammerspoon-界面设计 目录> <台词.json> <输出.json>
//       气泡WK <Hammerspoon-界面设计 目录> --ascii <输出.json>   探 WebKit 的 ASCII 断行表：两个可见 ASCII 字符之间能不能断（前后用 X 垫着）
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 4 else {
    FileHandle.standardError.write("用法：气泡WK <Hammerspoon-界面设计 目录> <台词.json> <输出.json>\n".data(using: .utf8)!)
    exit(2)
}
let root = URL(fileURLWithPath: args[1]).standardizedFileURL   // 带 .. 的路径先规整，不然 allowingReadAccessTo 的上一级算错、zhimo.css 读不到
let probeASCII = args[2] == "--ascii"
let lines = probeASCII ? [] : (try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [[String: Any]]).map { $0["句"] as! String }
let out = URL(fileURLWithPath: args[3])
let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

final class Bridge: NSObject, WKScriptMessageHandler {
    var onReady: (() -> Void)?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if let d = m.body as? [String: Any], d["type"] as? String == "ready" { onReady?(); onReady = nil }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let bridge = Bridge()
let cfg = WKWebViewConfiguration()
cfg.userContentController.add(bridge, name: "natsume")
// 屏幕外的窗口：WKWebView 在窗口里才按正常节奏排版、跑定时器
let win = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 420, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 600), configuration: cfg)
win.contentView = wv
win.orderBack(nil)
bridge.onReady = {
    let patch = try! String(contentsOf: root.appendingPathComponent("engine/core/compare/reference-page/bubble.js"), encoding: .utf8)
    let measure = try! String(contentsOf: tools.appendingPathComponent("bubble-measure.js"), encoding: .utf8)
    // natsume.lua 补的方式：("(" .. src .. ")()")
    wv.evaluateJavaScript("(" + patch + ")();\n" + measure + ";1") { _, e in
        if let e = e { print("补丁出错", e); exit(1) }
        if probeASCII {
            // 宽 1 点的盒子里放「XXXX a b XXXX」：能断的地方都会断，看 a、b 之间断没断
            let js = """
            const d = document.createElement('div');
            d.style.cssText = 'position:absolute;left:0;top:0;width:1px;white-space:normal;word-break:normal;overflow-wrap:normal;font:14px/20px Archivo,"PingFang SC",sans-serif';
            document.body.append(d);
            const out = [];
            for (let a = 33; a < 127; a++) for (let b = 33; b < 127; b++) {
              const t = 'XXXX' + String.fromCharCode(a) + String.fromCharCode(b) + 'XXXX';
              d.textContent = t;
              const n = d.firstChild, rg = document.createRange();
              rg.setStart(n, 4); rg.setEnd(n, 5); const ya = rg.getClientRects()[0].top;
              rg.setStart(n, 5); rg.setEnd(n, 6); const yb = rg.getClientRects()[0].top;
              if (yb > ya + 5) out.push(String.fromCharCode(a) + String.fromCharCode(b));
            }
            d.remove();
            return out;
            """
            wv.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
                if case .success(let v) = r { try! JSONSerialization.data(withJSONObject: ["能断": v], options: [.prettyPrinted]).write(to: out); print("能断的对：\((v as? [Any])?.count ?? 0)"); exit(0) }
                print("探的时候出错", r); exit(1)
            }
            return
        }
        wv.callAsyncJavaScript("await document.fonts.ready; return window.__量气泡(句们)", arguments: ["句们": lines], in: nil, in: .page) { r in
            switch r {
            case .success(let v):
                let obj: [String: Any] = ["网页应用": "WKWebView（本机 macOS）", "结果": v]
                try! JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]).write(to: out)
                print("量了 \((v as? [Any])?.count ?? 0) 句")
                exit(0)
            case .failure(let e):
                print("量的时候出错", e); exit(1)
            }
        }
    }
}
wv.loadFileURL(root.appendingPathComponent("语音助手/桌面宿主.html"), allowingReadAccessTo: root.deletingLastPathComponent())
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("60 秒没等到页面 ready"); exit(1) }
app.run()
