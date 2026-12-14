// 垫板（第 3 步验收用）：屏幕上一块不激活的面板，垫在渲染器窗口下面——
// 1 穿透下来的点击落在这里（打印 CLICK），不会点到用户的窗口；2 上面画字和色块，毛玻璃糊的是它。
// 不抢焦点（nonactivatingPanel + acceptsFirstMouse），到时间或 <停止文件> 出现就退出。
// 编译：xcrun swiftc -O $PWD/tools/Backdrop.swift -o <tmp>/垫板
// 运行：垫板 <x> <y> <w> <h>（Hammerspoon 坐标，点） <level> <最多秒> [停止文件]
import AppKit

let a = CommandLine.arguments
guard a.count >= 7, let x = Double(a[1]), let y = Double(a[2]), let w = Double(a[3]), let h = Double(a[4]), let level = Int(a[5]), let secs = Double(a[6]) else {
    FileHandle.standardError.write("用法：垫板 x y w h level 秒 [停止文件]\n".data(using: .utf8)!)
    exit(2)
}
let stopFile = a.count > 7 ? a[7] : nil
setvbuf(stdout, nil, _IOLBF, 0)

final class Pad: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { report("左", e) }
    override func rightMouseDown(with e: NSEvent) { report("右", e) }
    override func scrollWheel(with e: NSEvent) { print("SCROLL \(e.scrollingDeltaY)") }
    func report(_ k: String, _ e: NSEvent) {
        let p = e.locationInWindow
        print("CLICK \(k) \(Int(p.x)) \(Int(bounds.height - p.y))")
    }
    override func draw(_ r: NSRect) {
        NSColor(srgbRed: 0.93, green: 0.93, blue: 0.91, alpha: 1).setFill()
        bounds.fill()
        // 左半深、右半浅；色块和一排排字，好看毛玻璃
        NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height).fill()
        let cols: [NSColor] = [.systemOrange, .systemBlue, .systemGreen, .systemRed, .systemYellow]
        for (i, c) in cols.enumerated() {
            c.setFill()
            NSRect(x: CGFloat(i) * bounds.width / 5 + 10, y: bounds.height * 0.55, width: bounds.width / 5 - 20, height: 50).fill()
        }
        var ty: CGFloat = 4
        while ty < bounds.height {
            for (half, ink) in [(0, NSColor.white), (1, NSColor.black)] {
                ("垫板 Natsume 02:11 · 窗口文字 The quick brown fox" as NSString).draw(at: NSPoint(x: CGFloat(half) * bounds.width / 2 + 4, y: ty), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: ink])
            }
            ty += 17
        }
    }
    override var isFlipped: Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let top = NSScreen.screens[0].frame.maxY
let panel = NSPanel(contentRect: NSRect(x: x, y: top - y - h, width: w, height: h), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.level = NSWindow.Level(rawValue: level)
panel.hidesOnDeactivate = false
panel.becomesKeyOnlyIfNeeded = true
panel.hasShadow = false
// 放在人物前面测遮挡时，整窗（含边缘）都向 AppKit 声明为不透明。
panel.isOpaque = true
panel.backgroundColor = .white
panel.contentView = Pad(frame: NSRect(x: 0, y: 0, width: w, height: h))
panel.orderFrontRegardless()
print("READY")
let t0 = Date()
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    if Date().timeIntervalSince(t0) > secs || (stopFile.map { FileManager.default.fileExists(atPath: $0) } ?? false) { exit(0) }
}
app.run()
