// natsume-play：夏目念一句（#169 PR-1）。voice.lua 每句起一个这个进程，播放不在 Hammerspoon 主线程里做。
// 以前 hs.sound（NSSound）在主线程里 play，macOS 起音频设备（AudioDeviceStart）要等时整个 Hammerspoon 卡住，现场卡过 10 秒。
//
// 用法：natsume-play [--start-delay 秒] 文件.wav
//   prepareToPlay → play()；play() 返回、真开始出声时往标准输出写一行「started <时长秒> <设备类别>」并马上 flush，
//   放完退出 0。设备类别取默认输出设备的 CoreAudio TransportType（play() 之前查好）：builtin / usb / bluetooth / airplay / other。
//   打不开文件退出 2，play() 失败退出 3，放到一半解码出错退出 5；这几种都不写 started。
//   --start-delay：调试用，play() 之前先睡这么多秒，模拟音频设备起得慢（voice.lua 的 V.config.player.startDelay 传进来）。
// voice.lua 第一次用时在本机编到 ~/Library/Caches/zhimo-natsume/bin/natsume-play（不进 git）：
//   xcrun swiftc -O play.swift -o natsume-play
// 标准输出只写 ASCII（Lua 按行解析），出错信息写标准错误。

import AVFoundation
import CoreAudio
import Foundation

var delay = 0.0
var path: String?
var argv = Array(CommandLine.arguments.dropFirst())
while !argv.isEmpty {
    let a = argv.removeFirst()
    if a == "--start-delay", !argv.isEmpty {
        delay = Double(argv.removeFirst()) ?? 0
    } else {
        path = a
    }
}
guard let file = path else {
    FileHandle.standardError.write("用法：natsume-play [--start-delay 秒] 文件.wav\n".data(using: .utf8)!)
    exit(64)
}

func fail(_ code: Int32, _ why: String) -> Never {
    FileHandle.standardError.write((why + "\n").data(using: .utf8)!)
    exit(code)
}

// 默认输出设备的连接方式（只要类别，不要设备名）
func deviceClass() -> String {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var dev = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr,
          dev != 0 else { return "other" }
    addr.mSelector = kAudioDevicePropertyTransportType
    var transport = UInt32(0)
    size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr else { return "other" }
    switch transport {
    case kAudioDeviceTransportTypeBuiltIn: return "builtin"
    case kAudioDeviceTransportTypeUSB: return "usb"
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "bluetooth"
    case kAudioDeviceTransportTypeAirPlay: return "airplay"
    default: return "other"
    }
}

final class Finish: NSObject, AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        exit(flag ? 0 : 5)
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        fail(5, "解码出错：\(error.map { "\($0)" } ?? "")")
    }
}

if delay > 0 { Thread.sleep(forTimeInterval: delay) }

let player: AVAudioPlayer
do {
    player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: file))
} catch {
    fail(2, "打不开：\(error)")
}
// 设备类别在 play() 之前查：设备层卡着时（这次根因那类等待），别让已经出声了 started 却因为这次查询写不出来（验收预核对 7202406299）
let device = deviceClass()
let finish = Finish()
player.delegate = finish
player.prepareToPlay()
guard player.play() else { fail(3, "play() 失败") }

print("started \(String(format: "%.3f", player.duration)) \(device)")
fflush(stdout)

// 保险：时长过了 5 秒还没收到放完的回调，也退出（不留常驻进程）
DispatchQueue.main.asyncAfter(deadline: .now() + player.duration + 5) { exit(0) }
RunLoop.main.run()
