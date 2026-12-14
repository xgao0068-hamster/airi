// micrec：带回声消除的录音，参数照 ffmpeg 那几种用法（listen.lua / kws.py / ask.lua 把 ffmpeg 换成它就行）。
// 11-07 用户要：放着歌叫夏目，歌和人声混在一起本机认不出来；用 macOS 自带的语音处理（AVAudioEngine voice processing，
// FaceTime 用的那个回声消除）把喇叭放出去的声音从麦克风里减掉。实验：只放歌时录到的从 -32dB 降到 -67dB，
// 歌 + 人声整段 Whisper 从「音乐、Gro」变成「示例误读 打开Dia 暂停」。
// 认得的参数（别的照 ffmpeg 的写法给也行，忽略）：
//   -t 秒        最长录多久
//   -loglevel info  真开始录了往标准错误打一行「Output #0, …」（ask.lua 靠这行知道开始录了）
//   最后一个参数：输出。「-」= 往标准输出写裸的 16k 单声道 16 位（kws.py 读）；别的 = wav 文件，
//   头先写最大长度（边写边读，soniox_ws.py / local_live.py 跟着读），每块落一次盘，SIGTERM / SIGINT / 到时间就补上真实长度退出。
// 麦克风：系统默认输入（-i 给的名字不管；listen 那边本来就跟着默认麦克风）。开着语音处理时别的程序同时录音会被停掉，
//   所以几路录音要轮流用（wake.lua 本来就是按住右 ⌥ 时先让 kws.py 让出麦克风）。
// 编译：listen.lua 第一次用时 swiftc -O 编到 ~/Library/Caches/zhimo-natsume/bin/micrec（不进 git）；编不了就照旧用 ffmpeg。
import AVFoundation
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
func value(_ k: String) -> String? {
    if let i = args.firstIndex(of: k), i + 1 < args.count { return args[i + 1] }
    return nil
}
let outPath = args.last ?? "-"
let maxSecs = Double(value("-t") ?? "") ?? 0
let info = value("-loglevel") == "info"
let toStdout = outPath == "-"
let rate = 16000.0

func say(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

func wavHeader(dataBytes: UInt32, riffBytes: UInt32) -> Data {
    var header = Data("RIFF".utf8)
    header.append(le32(riffBytes))
    header.append(Data("WAVEfmt ".utf8))
    header.append(le32(16))                // PCM fmt chunk length
    header.append(le16(1))                 // PCM
    header.append(le16(1))                 // mono
    header.append(le32(UInt32(rate)))
    header.append(le32(UInt32(rate) * 2))
    header.append(le16(2))                 // bytes per frame
    header.append(le16(16))                // bits per sample
    header.append(Data("data".utf8))
    header.append(le32(dataBytes))
    return header
}

if args == ["--wav-header"] {
    FileHandle.standardOutput.write(wavHeader(dataBytes: 0, riffBytes: 36))
    exit(0)
}

let q = DispatchQueue(label: "micrec")   // 写文件和收尾都在这一条队列上，不会一边写一边补头
var out: FileHandle
var bytes: UInt32 = 0
var finished = false
var announced = false

if toStdout {
    out = FileHandle.standardOutput
} else {
    _ = FileManager.default.createFile(atPath: outPath, contents: nil)
    guard let h = FileHandle(forUpdatingAtPath: outPath) else { say("写不了 \(outPath)"); exit(1) }
    out = h
    out.write(wavHeader(dataBytes: UInt32.max, riffBytes: UInt32.max))
}

func finish(_ code: Int32) -> Never {
    q.sync {
        if !finished {
            finished = true
            if !toStdout {
                out.seek(toFileOffset: 4); out.write(le32(36 + bytes))
                out.seek(toFileOffset: 40); out.write(le32(bytes))
                try? out.close()
            }
        }
    }
    exit(code)
}

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
var sources: [DispatchSourceSignal] = []
for s in [SIGTERM, SIGINT] {
    let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
    src.setEventHandler { finish(0) }
    src.resume()
    sources.append(src)
}

let engine = AVAudioEngine()
let input = engine.inputNode
do {
    if ProcessInfo.processInfo.environment["MICREC_NO_VP"] == nil {
        try input.setVoiceProcessingEnabled(true)
        if #available(macOS 14.0, *) {   // 别把正在放的歌压低（那是我们要消掉的，不是要它变小）
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
    }
    let fmt = input.outputFormat(forBus: 0)    // 开着语音处理时常是 9 声道，第 1 声道就是处理好的
    let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 1, interleaved: false)!
    let s16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
    guard let conv = AVAudioConverter(from: mono, to: s16) else { say("转不了格式 \(fmt)"); exit(1) }
    input.installTap(onBus: 0, bufferSize: 1600, format: fmt) { buf, _ in
        let n = buf.frameLength
        guard n > 0, let src = buf.floatChannelData else { return }
        let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: n)!
        m.frameLength = n
        memcpy(m.floatChannelData![0], src[0], Int(n) * 4)
        let ob = AVAudioPCMBuffer(pcmFormat: s16, frameCapacity: AVAudioFrameCount(Double(n) * rate / fmt.sampleRate) + 64)!
        var given = false
        var err: NSError?
        conv.convert(to: ob, error: &err) { _, st in
            if given { st.pointee = .noDataNow; return nil }
            given = true; st.pointee = .haveData; return m
        }
        let len = Int(ob.frameLength) * 2
        guard len > 0, let p = ob.int16ChannelData else { return }
        let d = Data(bytes: p[0], count: len)
        q.async {
            if finished { return }
            out.write(d)
            bytes &+= UInt32(len)
            if !announced {
                announced = true
                if info { say("Output #0, wav, to '\(outPath)':") }
            }
        }
    }
    try engine.start()
} catch {
    say("开不了麦克风：\(error)")
    exit(1)
}
if maxSecs > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + maxSecs) { finish(0) } }
signal(SIGPIPE, SIG_DFL)   // 读的那头（kws.py）关了就跟着退出
dispatchMain()
