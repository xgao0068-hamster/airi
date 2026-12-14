"""夏目的本机边听边认（11-07，用户定「Whisper 管命令、SenseVoice 管确认」；Soniox 留作可选）。
跟 soniox_ws.py --live 一样的用法和输出，listen.lua 的 liveStart 换个脚本就能用：录音还在写的时候跟着读文件，
自己按音量找「一句说完了」（停顿 end 秒），说完一句就整句交给本机模型认，打 {"endpoint": true, "final": 到这里的全部字}。
- engine = sensevoice：SenseVoice-Small（sherpa-onnx，int8，一句二三十毫秒）。语音确认用：「好的 / 算了 / 确定结束」11-07 真声 8 条全对，
  静音、敲键盘只吐一个标点（不会编句子）；英文应用名不行，所以不拿它认命令。说着的时候每 0.4 秒认一遍当「还没定的字」。
- engine = whisper：把这一句写成临时 wav 交给 asr_server.py（本机 Whisper，要已经起来）。叫夏目以后的命令那屏用。
用法（listen.lua 调，用 natsume 项目的 .venv，那里有 sherpa_onnx、numpy）：
  <python> local_live.py --live 录音.wav      录音由 ffmpeg / kws.py 正在写（要带 -flush_packets 1）
  标准输入第 1 行：占位（soniox_ws.py 这里是密钥，本机不用）
  标准输入第 2 行：配置 JSON {"engine": "sensevoice"|"whisper", "end": 停顿几秒算说完, "port": asr_server 的端口, "hint": 给 Whisper 的提示,
                             "retry": true = 带提示转出复读时让 asr_server 只用默认提示再转一次（#218，只口令带）,
                             "lang": SenseVoice 按什么语言认（zh / auto / en……，不给就 zh）}
  之后：「end」= 录音写完了，认完剩下的打最终结果；「cancel」或关掉输入 = 不要了
输出（每行一个 JSON，中文写成 \\uXXXX）：{"ready": 毫秒} → {"final", "pending"} / {"endpoint": true, "final", "secs": 这段说了几秒, "seg": 这段的字}
  → {"text", "ms"}；出错 {"error", "detail"}。Whisper 那种：说着的时候不出 pending；一段够响就报 endpoint，没认出字也报（seg 是空的）
模型在 ~/Library/Caches/zhimo-natsume/asr/（不进 git）。
"""
import json
import os
from pathlib import Path
import re
import select
import struct
import sys
import time
import urllib.request
import wave

import numpy as np

SENSEVOICE = json.loads(Path(__file__).with_name("voice-models.json").read_text(encoding="utf-8"))["asr"]

RATE = 16000
FRAME = int(0.03 * RATE)   # 30 毫秒一帧
TICK = 0.05
MIN_LEVEL = 0.004          # 和 asr_server.py 一样：再安静的房间，比这还小的不算说话
MIN_SPEECH = 0.25          # 一句里在说话的帧加起来不到这么多秒，当没说
STRONG = 0.02              # 一句里至少 STRONG_N 帧比这（约 -34dB）和底噪的 10 倍都响，才算有人在说话：
STRONG_N = 4               #   11-07 真声每句都有 5 帧以上过 -30dB；敲键盘、按回车只有 1 帧（底噪约 -48dB）
TAIL_DROP = 0.15           # 比这一句最响处低这么多（约 16dB）就算停了：键盘声（约 -40dB）不会把一句拖长
# 一段最长几秒（配置 maxSeg 可改）：背景一直有声（放着歌说「夏目，暂停」，11-07 用户的真录音）等不到停顿，到点先把这段认了；
# 音乐太响、底噪跟着抬高，连「开始说话」都找不到时，也是攒够这么多秒、整段都比安静房间响，就把这整段交给模型
MAX_SEG = 4.0
LOUD_BG = 0.01             # 约 -40dB：一整段的中位数比这还响，算「一直有声」（安静房间约 -48dB）
PAD = 0.2
PARTIAL = 0.4              # 说着的时候隔多久认一遍「还没定的字」（只 sensevoice）
TIMEOUT = 10


def out(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=True) + "\n")
    sys.stdout.flush()


class Input:
    """标准输入按行读（select 之后 os.read，不经 Python 缓冲）。和 soniox_ws.py 的一样"""

    def __init__(self):
        self.fd, self.buf, self.eof = sys.stdin.fileno(), b"", False

    def read(self, fill):
        if fill:
            part = os.read(self.fd, 4096)
            if not part:
                self.eof = True
            self.buf += part
        *lines, self.buf = self.buf.split(b"\n")
        return [x.decode(errors="replace").strip() for x in lines]

    def first(self, n):
        while self.buf.count(b"\n") < n and not self.eof:
            part = os.read(self.fd, 4096)
            if not part:
                self.eof = True
            self.buf += part
        got = []
        for _ in range(n):
            line, _, self.buf = self.buf.partition(b"\n")
            got.append(line.decode(errors="replace"))
        return got


def audio_start(f):
    """wav 里声音从第几个字节开始；头还没写全就返回 None"""
    f.seek(0)
    head = f.read(4096)
    if len(head) < 12 or head[:4] != b"RIFF" or head[8:12] != b"WAVE":
        return None
    at = 12
    while at + 8 <= len(head):
        cid, size = head[at:at + 4], struct.unpack("<I", head[at + 4:at + 8])[0]
        if cid == b"data":
            return at + 8
        at += 8 + size + (size & 1)
    return None


def clean(text):
    """去掉模型的控制记号；只剩标点（静音、键盘声时 SenseVoice 吐一个「.」）就当没字"""
    text = re.sub(r"<\|[^|]*\|>", "", text or "").strip()
    return text if re.search(r"[\w一-鿿]", text) else ""


def make_engine(cfg, path):
    if cfg.get("engine") == "whisper":
        port, hint = int(cfg.get("port") or 47800), cfg.get("hint") or ""
        body = {"hint": hint, **({"retry": True} if cfg.get("retry") is True else {})}
        tmp = path + ".seg.wav"

        def run(x, final):
            if not final:
                return ""           # Whisper 一句要几百毫秒，说着的时候不认
            with wave.open(tmp, "wb") as w:
                w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
                w.writeframes((np.clip(x, -1, 1) * 32767).astype(np.int16).tobytes())
            try:
                req = urllib.request.Request(f"http://127.0.0.1:{port}/transcribe",
                                             json.dumps({"path": tmp, **body}).encode("utf-8"),
                                             {"Content-Type": "application/json"})
                j = json.loads(urllib.request.urlopen(req, timeout=TIMEOUT).read() or b"{}")
            finally:
                try:
                    os.remove(tmp)
                except OSError:
                    pass
            if j.get("error") in ("no_speech", "made_up"):
                return ""
            if j.get("error"):
                raise RuntimeError("asr_server " + str(j.get("error")) + " " + str(j.get("detail") or "")[:80])
            return j.get("text") or ""
        return run
    import sherpa_onnx as so
    directory = cfg.get("svDir") or os.path.expanduser("~/Library/Caches/zhimo-natsume/asr/" + SENSEVOICE["directory"])
    rec = so.OfflineRecognizer.from_sense_voice(
        model=os.path.join(directory, SENSEVOICE["files"]["model"]["name"]),
        tokens=os.path.join(directory, SENSEVOICE["files"]["tokens"]["name"]),
        num_threads=2, language=cfg.get("lang") or "zh", use_itn=True)
    # 语言按中文认（11-07 晚用户：叫「夏目，打开微信」开头那段常被 auto 判成英文，认出一串像 Natsume 的英文）；
    # Lua 那边 L.config.svLang 可以改回 "auto"

    def run(x, final):
        s = rec.create_stream()
        s.accept_waveform(RATE, x)
        rec.decode_stream(s)
        return s.result.text
    run(np.zeros(RATE // 2, dtype=np.float32), True)   # 预热
    return run


class Ear:
    """跟着录音找一句一句的话：够响的帧连起来是说话，停顿 end 秒算一句说完"""

    def __init__(self, end, max_seg=MAX_SEG):
        self.x = np.zeros(0, dtype=np.float32)
        self.levels = []
        self.end_frames = max(1, int(end / 0.03))
        self.max_frames = max(self.end_frames + 1, int(max_seg / 0.03))
        self.start = None        # 这一句第一帧响的帧号
        self.last = None         # 这一句最后一帧响的帧号
        self.loud = 0            # 这一句在说话的帧数
        self.strong = 0          # 这一句明显响的帧数
        self.peak = 0.0          # 这一句最响的一帧
        self.done_to = 0         # 前面已经认过的到第几帧

    def feed(self, data):
        self.x = np.concatenate([self.x, np.frombuffer(data, dtype=np.int16).astype(np.float32) / 32768])
        while (len(self.levels) + 1) * FRAME <= len(self.x):
            i = len(self.levels)
            seg = self.x[i * FRAME:(i + 1) * FRAME]
            self.levels.append(float(np.sqrt((seg ** 2).mean())))

    def noise(self):
        lv = np.sort(np.array(self.levels[-400:]))   # 最近 12 秒最安静的那 10%
        return float(lv[len(lv) // 10]) if len(lv) else 0.0

    def threshold(self):
        return max(MIN_LEVEL, self.noise() * 3)

    def step(self):
        """看新帧：返回 "speaking"（正在说）/ "ended"（一句说完了）/ None"""
        if not self.levels:
            return None
        th = self.threshold()
        strong = max(STRONG, th / 3 * 10)
        i0 = max(self.done_to, (self.last + 1) if self.last is not None else self.done_to)
        for i in range(i0, len(self.levels)):
            # 说话是连着响的：最近 5 帧（150 毫秒）里至少 3 帧响才算；敲键盘、点鼠标一下一下的不算，不会把一句拖长
            t = max(th, self.peak * TAIL_DROP) if self.start is not None else th
            if sum(v > t for v in self.levels[max(0, i - 4):i + 1]) >= 3:
                if self.start is None:
                    self.start = i
                self.last = i
                self.loud += 1
                self.strong += self.levels[i] > strong
                self.peak = max(self.peak, self.levels[i])
        if self.start is None:
            span = self.levels[self.done_to:]
            if len(span) >= self.max_frames and float(np.median(span)) > LOUD_BG:   # 一直有声、分不出哪段是话：整段算一段
                self.start, self.last = self.done_to, len(self.levels) - 1
                self.loud = len(span)
                self.strong = sum(v > STRONG for v in span)
                self.peak = max(span)
                return "ended"
            if not span or float(np.median(span[-self.end_frames:])) <= LOUD_BG:
                self.done_to = len(self.levels)       # 安静：前面的不用留
            return None
        if len(self.levels) - 1 - self.last >= self.end_frames:
            return "ended"
        # 一直没停顿、背景本身就吵（最安静的时候也比 -40dB 响，放着歌）：到点就当这段说完。安静时说长句不切
        if len(self.levels) - self.start >= self.max_frames and self.noise() > LOUD_BG:
            self.last = len(self.levels) - 1
            return "ended"
        return "speaking"

    def take(self, upto_end=False):
        """取出这一句的声音（前后多留一点）；不够长就返回 None。取完从这一句后面接着找"""
        if self.start is None:
            return None
        a = max(0, self.start * FRAME - int(PAD * RATE))
        b = min(len(self.x), (self.last + 1) * FRAME + int(PAD * RATE))
        enough = self.loud * FRAME >= MIN_SPEECH * RATE and self.strong >= STRONG_N
        self.done_to = len(self.levels) if upto_end else self.last + 1
        self.start = self.last = None
        self.loud = self.strong = 0
        self.peak = 0.0
        return self.x[a:b] if enough else None

    def current(self):
        if self.start is None:
            return None
        a = max(0, self.start * FRAME - int(PAD * RATE))
        return self.x[a:]


def live(path, cfg, inp):
    t0 = time.time()
    try:
        run = make_engine(cfg, path)
    except Exception as e:  # noqa: BLE001
        return out({"error": "local", "detail": "模型加载不了：" + str(e)[:160]})
    out({"ready": int((time.time() - t0) * 1000)})
    ear = Ear(float(cfg.get("end") or 0.6), float(cfg.get("maxSeg") or MAX_SEG))
    whisper = cfg.get("engine") == "whisper"   # Whisper 说着的时候不出「还没定的字」，一段说完才出
    f, pos, odd = None, None, b""
    final, shown, last_partial = "", None, 0.0
    ended, t_end = False, None

    def show(pending):
        nonlocal shown
        now = (final, pending)
        if now != shown:
            shown = now
            out({"final": final, "pending": pending})

    def pump():
        nonlocal f, pos, odd
        if f is None:
            try:
                f = open(path, "rb")
            except OSError:
                return
        if pos is None:
            pos = audio_start(f)
            if pos is None:
                return
            f.seek(pos)
        data = f.read()
        if data:
            data, odd = odd + data, b""
            if len(data) % 2:
                data, odd = data[:-1], data[-1:]
            ear.feed(data)

    def utterance(x):
        nonlocal final
        text = clean(run(x, True)) if x is not None else ""
        if text:
            final += ("" if not final or re.match(r"[一-鿿，。]", text[:1]) else " ") + text
        show("")
        return text

    while True:
        if ended and time.time() - t_end > TIMEOUT:
            return out({"error": "timeout", "detail": "收尾太久"})
        ready = select.select([] if inp.eof else [inp.fd], [], [], TICK)[0]
        for line in inp.read(inp.fd in ready):
            if line == "end" and not ended:
                ended, t_end = True, time.time()
            elif line == "cancel":
                return
        if inp.eof and not ended:          # Hammerspoon 那边不要了
            return
        pump()
        try:
            if ended:
                if ear.step() is not None:
                    utterance(ear.take(upto_end=True))
                # Whisper：收尾时整段再认一次当结果（叫夏目那一段；11-07）。一段一段认时，短的一小段没上下文常认错
                # （回声消除的录音字间被压成静音，「暂停」单独一段认成「谢谢」；放着歌时找不到哪段是话，一个字都没有），
                # 整段认对得多（「示例误读 打开Dia 暂停」）。一段一段拼的放在 parts（listen.lua「第一小段当名字」用）。
                # asr_server 自己会看有没有人说话、丢掉编出来的句子；认出的不是叫她，listen.lua 照旧悄悄收
                if whisper and len(ear.x) > RATE // 2:
                    whole = clean(run(ear.x, True))
                    if whole or not final.strip():
                        return out({"text": whole, "parts": final.strip(), "ms": int((time.time() - t_end) * 1000)})
                return out({"text": final.strip(), "ms": int((time.time() - t_end) * 1000)})
            state = ear.step()
            if state == "ended":
                secs = round(ear.loud * 0.03, 2)
                x = ear.take()
                text = utterance(x)
                # Whisper：这一段够响就报一次说完，没认出字也报（叫完名字停一下，单独的「夏目」它常认不出，listen.lua 要知道有过这一小段）
                if text or (x is not None and whisper):
                    out({"endpoint": True, "final": final, "secs": secs, "seg": text})
            elif state == "speaking" and not whisper and ear.strong >= 2 and time.time() - last_partial >= PARTIAL:
                last_partial = time.time()
                cur = ear.current()
                p = clean(run(cur, False)) if cur is not None and len(cur) > RATE // 4 else ""
                show(p or "…")
        except Exception as e:  # noqa: BLE001
            return out({"error": "local", "detail": str(e)[:160]})


def recognize_file(path, cfg):
    t0 = time.monotonic()
    try:
        with wave.open(path, "rb") as w:
            if (w.getnchannels(), w.getsampwidth(), w.getframerate()) != (1, 2, RATE):
                return out({"error": "bad_audio"})
            x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0
        text = clean(make_engine({"lang": cfg.get("lang"), "svDir": cfg.get("svDir")}, path)(x, True)) if len(x) else ""
        if not text:
            return out({"error": "no_speech"})
        out({"text": text, "ms": int((time.monotonic() - t0) * 1000)})
    except Exception as err:
        out({"error": "local_unavailable", "detail": str(err)[:160]})


def main():
    args = sys.argv[1:]
    if len(args) != 2 or args[0] not in ("--live", "--file"):
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    inp = Input()
    _, cfg_line = inp.first(2)
    try:
        cfg = json.loads(cfg_line or "{}")
    except ValueError:
        cfg = {}
    if args[0] == "--file":
        recognize_file(args[1], cfg)
    else:
        live(args[1], cfg, inp)


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    main()
