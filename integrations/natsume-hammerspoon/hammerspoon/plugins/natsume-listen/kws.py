"""夏目的耳朵 · 常驻唤醒词检测（语音命令模式，2026-11-05 设计定稿「不按键一直听」）。
本机 sherpa-onnx 关键词检测，只在这台 Mac 上听，听到唤醒词以前声音不出电脑、不落盘。
由 listen.lua（wake.lua）需要时启动、跟着 L.stop 停；标准输入关掉（Hammerspoon 重载、退出）也自己退出。

用法：
  python kws.py --model 模型目录 --words "夏目,natsume" --clip-dir 目录 [--device 麦克风名] [--threshold 0.25] [--score 1.5] [--frames 1]
  麦克风：自己起 --ffmpeg 给的录音程序（micrec 回声消除，编不了用 ffmpeg；avfoundation，16k 单声道 16 位）从标准输出读。
  标准输入（每行一个）：endstream = 唤醒后往外录的那段可以收了（listen.lua 判定说完了 / 不要了）；quit = 退出
    （11-12 删了 pause / resume / --keep-mic：麦克风进程开着就一直开着，不认唤醒词用 wake off，别人要录音用 rec）
  [--voiceprint 声纹模型.onnx --profile 声纹.json --vp-threshold 0.3 --vp-secs 1.5]
    声纹（11-07 晚用户要：只认你，别人或视频里喊「夏目」叫不醒）：认到唤醒词时拿唤醒词前 vp-secs 秒算和你的底子像不像
    （voiceprint.py），低于 vp-threshold 就报 reject、不开录；hit 里带 "voice": 相似度。没给、读不了就照旧不看声纹。
  --frames：唤醒词后面要跟几帧空白才算认到（sherpa 的 num_trailing_blanks；Hermes 那种「连续几帧过阈值」在这个模型里就是它），
    越大越不容易被半句话误触发，认到也晚一点
输出（标准输出，每行一个 JSON，中文写成 \\uXXXX，见 soniox_ws.py 的 out）：
  {"ready": 毫秒, "words": [...]}                 模型和麦克风都好了
  {"hit": "夏目", "score": 分数或 null, "t": 秒, "stream": "路径.wav"}
                                                   听到唤醒词：马上开始往这个 wav 里写，先写唤醒词前 2 秒，之后每 0.1 秒追加一块（写一块落一次盘），
                                                   Hammerspoon 拿 soniox_ws.py --live 跟着读、边说边认（11-05 第四版：命中后不停麦，
                                                   核对和听命令合成一步；以前先交 1.6 秒的小段去核对、再开录，中间 3–5 秒说的话全丢）。
                                                   写的时候不认唤醒词；最长 STREAM_MAX 秒
  {"reject": "夏目", "score": …, "voice": 相似度}   声纹不像你（11-07 晚：--voiceprint / --profile 给了才看）：当没听到，不开录
  {"streamEnd": "路径.wav", "secs": 秒, "why": …, "peak": 峰值或 null}  那段收好了（wav 头补上长度），接着认唤醒词
  {"silent": true / false}                          （重）开麦克风后头 3 秒全是 0：多半是没给麦克风权限（系统给的是全静音，不报错）；
                                                   之后有声音了再打一次 false
  {"error": "…", "detail": "…"}                    出错，随后退出

11-12 起它也是全机唯一开麦克风的程序（single-microphone-refactor.md）：别的流程要录音，不再自己起 ffmpeg / micrec，
向它要一段（mic.lua 管）。一直留最近 PRE 秒的声音，所以按下就有声音、还能往前带一点。
  [--wake on|off]  起来时认不认唤醒词（默认 on，照旧）。off：不加载 sherpa 模型，只当录音用（唤醒关着时按键录音）
  标准输入另外几个命令（一次只写一段；新的一段来了，正在写的那段先收好，why = 「让给 <新的 id>」）：
    wake on / wake off                          认不认唤醒词，麦克风不受影响；第一次 on 时才加载模型
    rec <id> <预录秒> <最长秒> <路径>              开始往路径写一段：先写缓冲里最近「预录秒」的声音，之后每 0.1 秒追加（路径放最后，可以带空格）
    recend <id>                                 收好这段（补上 wav 头）
    reccancel <id>                              不要了：收掉并删文件
  输出另外几种：
    {"rec": id, "path": 路径, "pre": 实际带了几秒}       本轮新收到的音频已经写入
    {"recEnd": id, "path": 路径, "secs": 秒, "why": …, "cancelled": true/false, "peak": 峰值或 null}
                                                   一段收好了（唤醒那段 id 是 "wake"，同时照旧打 streamEnd）
    {"wakeReady": 毫秒, "words", "skipped", "model"}  wake on 后模型加载好了
    {"wakeError": "model", "detail": …}           模型加载不了：唤醒照旧关着，麦克风和录音不受影响
为什么自己起 ffmpeg：不用另装 sounddevice / PortAudio；麦克风权限跟着 Hammerspoon 走（ffmpeg 是它的子进程），和按住右 ⌥ 录音一样。
"""
import argparse
import array
import collections
import json
import math
import os
from pathlib import Path
import select
import signal
import struct
import subprocess
import sys
import time
import wave

KWS = json.loads(Path(__file__).with_name("voice-models.json").read_text(encoding="utf-8"))["kws"]

RATE = 16000
CHUNK = 1600            # 0.1 秒（样本数）
PRE = 2.0               # 唤醒词前留多少秒
STREAM_MAX = 130.0      # 唤醒后往外录最长多少秒（listen.lua 的 wakeMax 120 秒先到；这里兜底）


def wav_head(f):
    """先写一个长度未知的 wav 头（长度先填最大），soniox_ws.py --live 只认 data 块的位置，边写边读没问题"""
    f.write(b"RIFF" + struct.pack("<I", 0xFFFFFFFF) + b"WAVE")
    f.write(b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, RATE, RATE * 2, 2, 16))
    f.write(b"data" + struct.pack("<I", 0xFFFFFFFF))


def sampled_peak(raw):
    """与原 Lua 判静音一致，只看第 0、2、4… 个样本。录音块均含偶数个样本。"""
    samples = array.array("h", raw)
    if sys.byteorder != "little":
        samples.byteswap()
    return max(map(abs, samples[::2]), default=0)


def file_peak(path):
    """旧录音没有录完事件，在子进程分块补算。"""
    peak = 0
    with wave.open(path, "rb") as wav:
        while raw := wav.readframes(CHUNK):
            peak = max(peak, sampled_peak(raw))
    return peak / 32768


def wav_close(f, n):
    """收好：补上真实长度"""
    f.flush()
    f.seek(4)
    f.write(struct.pack("<I", 36 + n))
    f.seek(40)
    f.write(struct.pack("<I", n))
    f.close()


def out(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=True) + "\n")
    sys.stdout.flush()


# 常用唤醒词直接写好记号，自定义词走通用转换。natsume 不在 en.phone 里，按「纳-苏-美」的读法拼。
BAKED = {
    "夏目": "x ià m ù",
    "natsume": "N AA2 T S UW1 M EY0",
    "控制台": "k òng zh ì t ái",
}


# 同一个唤醒词的别的念法：关键词文件里多写几行，@ 后面还是原词。natsume 用日语念（なつめ ≈ 纳-刺-梅），英语读音认不到（11-05 实测 0 次）
ALIAS = {
    # 11-05 录用户念なつめ离线扫 771 种组合，只有这 4 种对得上（c/z + 第四声 i）；原来的 c ū 那几种一次没中
    "natsume": ["n à c ì m éi", "n à z ì m éi", "n á z ì m éi", "n à z ǐ m éi"],
}


def to_tokens(model_dir, word):
    """一个唤醒词 → 模型认的记号（列表）；转不了返回 None。先查写好的，再试 sherpa 自带的 text2token，再自己转"""
    baked = BAKED.get(word) or BAKED.get(word.lower())
    if baked:
        return baked.split()
    tokens = os.path.join(model_dir, KWS["files"]["tokens"]["name"])
    lexicon = os.path.join(model_dir, "en.phone")
    try:
        import sherpa_onnx
        kw = {"tokens": tokens, "tokens_type": "phone+ppinyin"}
        if os.path.exists(lexicon):
            kw["lexicon"] = lexicon
        got = sherpa_onnx.text2token([word], **kw)
        if got and got[0]:
            return got[0]
    except Exception:  # noqa: BLE001  缺 sentencepiece / pypinyin、词典里没有：自己转
        pass
    out = []
    for part in word.split():
        if part.isascii():
            phones = None
            if os.path.exists(lexicon):
                with open(lexicon, encoding="utf-8") as f:
                    for line in f:
                        k, _, v = line.partition(" ")
                        if k.lower() == part.lower():
                            phones = v.split()
                            break
            if not phones:
                return None
            out += phones
        else:
            try:
                from pypinyin import pinyin, Style
            except ImportError:
                return None
            ini = pinyin(part, style=Style.INITIALS, strict=False)
            fin = pinyin(part, style=Style.FINALS_TONE, strict=False)
            for i, f in zip(ini, fin):
                if i[0]:
                    out.append(i[0])
                if f[0]:
                    out.append(f[0])
    return out or None


def keywords_file(model_dir, words, path):
    """唤醒词写进关键词文件：每行「记号 … :分数 #阈值 @原词」，@ 后面的原词就是命中时报回来的那个。
    转不成记号的词跳过（返回里列出来），不让一个词坏了全部"""
    have = set()
    with open(os.path.join(model_dir, KWS["files"]["tokens"]["name"]), encoding="utf-8") as f:
        for line in f:
            if line.strip():
                have.add(line.split()[0])
    lines, skipped = [], []
    for w in words:
        t = to_tokens(model_dir, w)
        if not t or any(x not in have for x in t):
            skipped.append(w)
            continue
        lines.append(" ".join(t) + " @" + w.replace(" ", "_"))
        for alt in ALIAS.get(w.lower(), []):
            if all(x in have for x in alt.split()):
                lines.append(alt + " @" + w.replace(" ", "_"))
    if not lines:
        raise RuntimeError("唤醒词一个都转不成记号：" + "、".join(words))
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    return skipped


def floats(raw):
    a = array.array("h")
    a.frombytes(raw)
    if sys.byteorder != "little":
        a.byteswap()
    return [x / 32768.0 for x in a]


def rms(raw):
    a = array.array("h")
    a.frombytes(raw)
    if not a:
        return 0.0
    return math.sqrt(sum(x * x for x in a) / len(a)) / 32768.0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--words", required=True)
    ap.add_argument("--clip-dir", required=True)
    ap.add_argument("--device", default="default")
    ap.add_argument("--ffmpeg", default="/opt/homebrew/bin/ffmpeg")
    ap.add_argument("--fallback")
    ap.add_argument("--threshold", type=float, default=0.25)
    ap.add_argument("--score", type=float, default=1.5)
    ap.add_argument("--threads", type=int, default=1)
    ap.add_argument("--frames", type=int, default=1)
    ap.add_argument("--voiceprint", default="")
    ap.add_argument("--profile", default="")
    ap.add_argument("--vp-threshold", type=float, default=0.3)
    ap.add_argument("--vp-secs", type=float, default=1.5)
    ap.add_argument("--wake", choices=["on", "off"], default="on")
    a = ap.parse_args()
    t0 = time.time()
    words = [w.strip() for w in a.words.split(",") if w.strip()]
    os.makedirs(a.clip_dir, exist_ok=True)
    m = {"kws": None, "stream": None, "skipped": [], "enc": ""}   # 唤醒词模型：用到时才加载（--wake off 起来时不加载）

    def load_model():
        if m["kws"] is not None:
            return
        if not words:
            raise RuntimeError("no_words")
        import sherpa_onnx
        kwf = os.path.join(a.clip_dir, "keywords.txt")
        m["skipped"] = keywords_file(a.model, words, kwf)
        files = {role: os.path.join(a.model, item["name"]) for role, item in KWS["files"].items()}
        m["enc"] = files["encoder"]
        m["kws"] = sherpa_onnx.KeywordSpotter(
            **files,
            num_threads=a.threads, max_active_paths=4, keywords_file=kwf,
            keywords_score=a.score, keywords_threshold=a.threshold, num_trailing_blanks=max(1, a.frames), provider="cpu")
        m["stream"] = m["kws"].create_stream()

    def wake_reset():
        if m["kws"] is not None:
            m["kws"].reset_stream(m["stream"])

    wake_on = a.wake == "on"
    if wake_on:                                     # 照旧：起来时就认唤醒词，模型加载不了直接报错退出
        if not words:
            return out({"error": "no_words"})
        try:
            load_model()
        except Exception as e:  # noqa: BLE001
            return out({"error": "model", "detail": str(e)[:200]})
    vp = None
    if a.voiceprint and a.profile:
        try:
            from voiceprint import Voiceprint
            vp = Voiceprint(a.voiceprint)
            vp.load(a.profile)
        except Exception as e:  # noqa: BLE001
            vp = None
            out({"warn": "voiceprint", "detail": str(e)[:200]})

    # 上一个没收掉的（Hammerspoon 整个重载时可能留下）：先停掉，免得两个一起占着麦克风
    pidf = os.path.join(a.clip_dir, "kws.pid")
    try:
        old = int(open(pidf).read().strip())
        cmdline = subprocess.run(["ps", "-p", str(old), "-o", "command="], capture_output=True, text=True).stdout
        if old != os.getpid() and "kws.py" in cmdline:
            os.kill(old, signal.SIGTERM)
    except Exception:  # noqa: BLE001
        pass
    with open(pidf, "w") as f:
        f.write(str(os.getpid()))

    def mic(program):
        return subprocess.Popen([program, "-loglevel", "error", "-nostdin", "-f", "avfoundation", "-i", ":" + a.device,
                                 "-ac", "1", "-ar", str(RATE), "-sample_fmt", "s16", "-f", "s16le", "-"],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)

    def close(p):
        if p is None:
            return
        try:
            p.terminate()
            p.wait(timeout=1)
        except Exception:  # noqa: BLE001
            try:
                p.kill()
            except Exception:  # noqa: BLE001
                pass

    ff = None
    recorder = a.ffmpeg

    def fallback(why):
        nonlocal ff, recorder
        if not a.fallback or a.fallback == recorder:
            return False
        close(ff)
        try:
            ff = mic(a.fallback)
        except OSError as err:
            out({"error": "mic", "detail": f"ffmpeg 启动失败：{err}"})
            return False
        recorder = a.fallback
        out({"micFallback": why})
        return True

    try:
        ff = mic(recorder)
    except OSError as err:
        if not fallback(str(err)):
            return out({"error": "mic", "detail": str(err)})

    def bye(*_):
        close(ff)
        sys.exit(0)
    signal.signal(signal.SIGTERM, bye)
    signal.signal(signal.SIGINT, bye)

    ring = collections.deque(maxlen=int(PRE * RATE / CHUNK))   # 最近 PRE 秒的声音：麦克风开着就一直在填（唤醒前 2 秒、按键预录都从这里拿）
    ready_sent, buf = False, b""
    fd_in = sys.stdin.fileno()
    rec = None           # 正在往外写的那段：{"id", "f", "path", "n": 字节数, "t": 开始时间, "max": 最长秒}；唤醒那段 id = "wake"
    inbuf = b""
    # 没权限检查：每次开麦克风后头 3 秒的最大值；全是 0 就报 silent
    probe = {"n": 0, "peak": 0, "said": None}

    def end_stream(why, cancel=False):
        nonlocal rec
        if rec is None:
            return
        r, rec = rec, None
        if not r["started"]:
            cancel = True
        try:
            wav_close(r["f"], r["n"])
        except Exception:  # noqa: BLE001
            pass
        if cancel:
            try:
                os.remove(r["path"])
            except OSError:
                pass
        secs = round(time.time() - r["t"], 1)
        peak = None if cancel else r["peak"] / 32768
        if r["id"] == "wake":
            out({"streamEnd": r["path"], "peak": peak, "secs": secs, "why": why})
        out({"recEnd": r["id"], "peak": peak, "path": r["path"], "secs": secs, "why": why, "cancelled": cancel})
        wake_reset()
        ring.clear()

    def start_rec(rid, pre, max_secs, path):
        """开始写一段：pre 是要带上的声音（字节）。返回打开了没有"""
        nonlocal rec
        if rec is not None:
            end_stream("让给 " + rid)
        f = None
        try:
            f = open(path, "wb")
            wav_head(f)
            f.write(pre)
            f.flush()
        except OSError as e:
            if f is not None:
                f.close()
                try:
                    os.remove(path)
                except OSError:
                    pass
            out({"warn": "rec", "id": rid, "detail": str(e)[:200]})
            if rid != "wake":
                out({"recEnd": rid, "path": path, "secs": 0, "why": "无法写入录音", "cancelled": True})
            return False
        rec = {"id": rid, "f": f, "path": path, "n": len(pre), "t": time.time(), "max": max_secs, "peak": sampled_peak(pre), "started": rid == "wake"}
        return True

    def check_silent(raw):
        a16 = array.array("h")
        a16.frombytes(raw)
        peak = max((abs(x) for x in a16), default=0)
        if probe["n"] < 30:
            probe["n"] += 1
            probe["peak"] = max(probe["peak"], peak)
            if probe["n"] == 30 and probe["peak"] == 0 and probe["said"] is not True:
                probe["said"] = True
                out({"silent": True})
        elif probe["said"] is True and peak > 0:
            probe["said"] = False
            out({"silent": False})

    def command(cmd):
        nonlocal wake_on
        if cmd == "quit":
            bye()
        elif cmd == "endstream":
            end_stream("说完")
        elif cmd == "wake on":
            if m["kws"] is None:
                t1 = time.time()
                try:
                    load_model()
                except Exception as e:  # noqa: BLE001
                    return out({"wakeError": "model", "detail": str(e)[:200]})
                out({"wakeReady": int((time.time() - t1) * 1000), "words": [w for w in words if w not in m["skipped"]],
                     "skipped": m["skipped"], "model": os.path.basename(m["enc"])})
            wake_on = True
            wake_reset()
        elif cmd == "wake off":
            wake_on = False
            wake_reset()
        elif cmd.startswith("rec "):
            parts = cmd.split(" ", 4)
            try:
                rid, pre_s, max_s, path = parts[1], float(parts[2]), float(parts[3]), parts[4]
            except (IndexError, ValueError):
                return out({"warn": "rec", "detail": "命令不对：" + cmd[:120]})
            n = max(0, int(pre_s * RATE / CHUNK))
            pre = b"".join(list(ring)[-n:]) if n else b""
            start_rec(rid, pre, max_s, path)
        elif cmd.startswith("recend ") or cmd.startswith("reccancel "):
            what, _, rid = cmd.partition(" ")
            if rec is not None and rec["id"] == rid:
                end_stream("不要了" if what == "reccancel" else "说完", cancel=what == "reccancel")

    try:
        while True:
            fds = [fd_in] + ([ff.stdout.fileno()] if ff is not None else [])
            r, _, _ = select.select(fds, [], [], 1.0)
            if fd_in in r:
                part = os.read(fd_in, 4096)
                if not part:
                    break                                   # Hammerspoon 那边没了
                inbuf += part
                *lines, inbuf = inbuf.split(b"\n")
                for ln in lines:
                    command(ln.decode(errors="replace").strip())
            if ff is None:
                continue
            fd_au = ff.stdout.fileno()
            if fd_au not in r:
                code = ff.poll()
                if code is not None or (recorder != a.fallback and a.fallback and not ready_sent and time.time() - t0 >= 8):
                    why = f"录音程序退出（{code}）" if code is not None else "回声消除录音启动超时"
                    if fallback(why):
                        buf = b""
                        continue
                    return out({"error": "mic", "detail": why})
                continue
            data = os.read(fd_au, CHUNK * 2 - len(buf))
            if not data:
                why = f"麦克风没有数据（录音程序退出 {ff.poll()}）"
                if fallback(why):
                    buf = b""
                    continue
                return out({"error": "mic", "detail": why})
            buf += data
            if len(buf) < CHUNK * 2:
                continue
            raw, buf = buf, b""
            check_silent(raw)
            if not ready_sent:
                ready_sent = True
                out({"ready": int((time.time() - t0) * 1000), "words": [w for w in words if w not in m["skipped"]] if m["kws"] else [],
                     "skipped": m["skipped"], "model": os.path.basename(m["enc"]), "wake": wake_on})
            if rec is not None:
                rec["f"].write(raw)
                rec["f"].flush()
                rec["peak"] = max(rec["peak"], sampled_peak(raw))
                if not rec["started"]:
                    rec["started"] = True
                    rec["t"] = time.time()
                    out({"rec": rec["id"], "path": rec["path"], "pre": round(rec["n"] / 2 / RATE, 2)})
                rec["n"] += len(raw)
                if time.time() - rec["t"] >= rec["max"]:
                    end_stream("太长")
                continue
            ring.append(raw)
            if not wake_on or m["kws"] is None:
                continue
            kws, stream = m["kws"], m["stream"]
            stream.accept_waveform(RATE, floats(raw))
            while kws.is_ready(stream):
                kws.decode_stream(stream)
                res = kws.get_result(stream)
                word = res if isinstance(res, str) else getattr(res, "keyword", "") or ""
                if word:
                    word = word.replace("_", " ")
                    score = None
                    for name in ("score", "confidence"):          # 有的版本给分数，有的不给
                        v = getattr(res, name, None) if not isinstance(res, str) else None
                        if isinstance(v, (int, float)):
                            score = round(float(v), 3)
                    kws.reset_stream(stream)
                    pre = b"".join(ring)
                    ring.clear()
                    voice, vp_dev = None, None
                    if vp is not None:
                        try:
                            voice, vp_dev = vp.score_device(floats(pre[-int(a.vp_secs * RATE) * 2:]))
                        except Exception as e:  # noqa: BLE001
                            out({"warn": "voiceprint", "detail": str(e)[:200]})
                        if voice is not None:
                            voice = round(voice, 3)
                            if voice < a.vp_threshold:
                                out({"reject": word, "score": score, "voice": voice, "vpDevice": vp_dev, "t": round(time.time(), 3)})
                                break
                    path = os.path.join(a.clip_dir, "wake-%d.wav" % int(time.time() * 1000))
                    if not start_rec("wake", pre, STREAM_MAX, path):
                        path = None
                    out({"hit": word, "score": score, "voice": voice, "vpDevice": vp_dev, "t": round(time.time(), 3), "stream": path})
                    break
    finally:
        end_stream("退出")
        close(ff)

if __name__ == "__main__":
    sys.dont_write_bytecode = True
    if len(sys.argv) == 3 and sys.argv[1] == "--file-peak":
        print(file_peak(sys.argv[2]))
    else:
        main()
