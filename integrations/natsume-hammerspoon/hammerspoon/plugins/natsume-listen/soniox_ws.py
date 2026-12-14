"""夏目的 Soniox 识别连接器，两种用法：
- 整段：把一段录好的录音整段发给 Soniox 实时识别，打印识别结果（JSON）。问大模型的测试录音、边说边认没成时用。
- 边说边认（--live，2026-10-26 用户要「语音识别改成实时模式」）：录音还在写的时候就跟着读文件，边读边发，
  每有新字就打一行 {"final": 定下来的字, "pending": 还没定的字}；收到「end」后把剩下的发完，打最终结果。
为什么要它：Soniox 要求密钥放在 WebSocket 连接的请求头里（Authorization: Bearer …）；放在第一条配置消息里的老写法
2027-01-15 起会被拒绝。Hammerspoon 自带的 hs.websocket 不能加请求头，所以用这个小脚本连。
只用 Python 标准库（系统自带的 /usr/bin/python3 就能跑），三台 Mac 不用装东西。

用法（listen.lua 调）：
  /usr/bin/python3 soniox_ws.py 录音.wav
  /usr/bin/python3 soniox_ws.py --live 录音.wav      录音由 ffmpeg 正在写（要带 -flush_packets 1，不然攒满 32KB 才落盘）
  标准输入第 1 行：密钥（不出现在命令行参数里，不写盘、不进日志）
  标准输入第 2 行：配置 JSON（model、language_hints、context 等，不含密钥）。另有一项只给本脚本、不发给 Soniox：
                    "words": true = 最终结果多带 "words"：[{"text": 一个字或词的一截, "confidence": 把握 0～1}]（聊天卡纠错用，PRO-692）
  --live 之后的标准输入：「end」= 录音写完了（ffmpeg 已退出），发完收尾；「cancel」或关掉输入 = 不要了，直接断开
输出（标准输出，每行一个 JSON）：
  整段：{"text": "...", "ms": 毫秒} 或 {"error": "…", "detail": "…"}
  --live：{"ready": 连上用的毫秒} → 若干行 {"final": "...", "pending": "..."} → {"text": "...", "ms": 收到 end 到出结果的毫秒}；
          配置里开了 enable_endpoint_detection（语音命令模式）时，说完一句停下来再多打一行 {"endpoint": true, "final": 到这里定下的全部字}；
          出错时打 {"error": "…", "detail": "…"} 并退出
"""
import base64
import json
import os
import select
import socket
import ssl
import struct
import sys
import time
import wave

HOST, PORT, PATH = "stt-rt.soniox.com", 443, "/transcribe-websocket"
CHUNK = 32000          # 每块最多 1 秒（16k 单声道 16 位）
TIMEOUT = 10
TICK = 0.05            # 边说边认时每 50 毫秒看一次录音文件长了没有
SPECIAL = ("<end>", "<fin>")   # Soniox 的控制记号，不是字


def out(obj):
    # 中文写成 \uXXXX：hs.task 的流式回调把每次读到的字节单独转成字符串，一个字被拆在两次读里就整块丢了（ds.lua 同理改走文件）
    sys.stdout.write(json.dumps(obj, ensure_ascii=True) + "\n")
    sys.stdout.flush()


def frame(op, payload=b""):
    """客户端发的帧必须加掩码"""
    head = bytes([0x80 | op])
    n = len(payload)
    if n < 126:
        head += bytes([0x80 | n])
    elif n < 65536:
        head += bytes([0x80 | 126]) + struct.pack("!H", n)
    else:
        head += bytes([0x80 | 127]) + struct.pack("!Q", n)
    mask = os.urandom(4)
    m = (mask * (n // 4 + 1))[:n]
    body = (int.from_bytes(payload, "big") ^ int.from_bytes(m, "big")).to_bytes(n, "big") if n else b""
    return head + mask + body


def read_exact(s, n):
    buf = b""
    while len(buf) < n:
        part = s.recv(n - len(buf))
        if not part:
            raise ConnectionError("连接断了")
        buf += part
    return buf


def read_message(s):
    """读一条完整消息（处理分片）；返回 (opcode, 数据)"""
    data, first_op = b"", None
    while True:
        b1, b2 = read_exact(s, 2)
        op, fin = b1 & 0x0F, b1 & 0x80
        n = b2 & 0x7F
        if n == 126:
            n = struct.unpack("!H", read_exact(s, 2))[0]
        elif n == 127:
            n = struct.unpack("!Q", read_exact(s, 8))[0]
        if b2 & 0x80:                      # 服务器的帧不该有掩码，有也照解
            mask = read_exact(s, 4)
            payload = bytes(b ^ mask[i % 4] for i, b in enumerate(read_exact(s, n)))
        else:
            payload = read_exact(s, n)
        if op == 0x9:                      # ping → pong
            s.sendall(frame(0xA, payload))
            continue
        if op in (0x1, 0x2, 0x8):
            first_op = op
        data += payload
        if fin:
            return first_op, data


def pcm_of(path):
    with wave.open(path, "rb") as w:
        if w.getsampwidth() != 2 or w.getnchannels() != 1 or w.getframerate() != 16000:
            raise ValueError("要 16kHz 单声道 16 位")
        return w.readframes(w.getnframes())


class Refused(Exception):
    """Soniox 不接（握手不是 101，或者回了 error_code）"""


def connect(key):
    """连上并握手，密钥放请求头。测试时 SONIOX_FAKE=主机:端口 连本机假服务器（不加密）。"""
    fake = os.environ.get("SONIOX_FAKE")
    if fake:
        host, port = fake.rsplit(":", 1)
        s = socket.create_connection((host, int(port)), timeout=TIMEOUT)
    else:
        host = HOST
        raw = socket.create_connection((HOST, PORT), timeout=TIMEOUT)
        s = ssl.create_default_context().wrap_socket(raw, server_hostname=HOST)
    s.settimeout(TIMEOUT)
    ws_key = base64.b64encode(os.urandom(16)).decode()
    req = (f"GET {PATH} HTTP/1.1\r\nHost: {host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
           f"Sec-WebSocket-Key: {ws_key}\r\nSec-WebSocket-Version: 13\r\n"
           f"Authorization: Bearer {key}\r\n\r\n")
    s.sendall(req.encode())
    head = b""
    while b"\r\n\r\n" not in head:
        part = s.recv(4096)
        if not part:
            raise ConnectionError("握手时连接断了")
        head += part
    status = head.split(b"\r\n", 1)[0].decode(errors="replace")
    if " 101 " not in status:
        code = status.split(" ")[1] if len(status.split(" ")) > 1 else "?"
        raise Refused(f"{code} 握手")
    return s, head.split(b"\r\n\r\n", 1)[1]   # 握手后面可能已经跟着数据


def send_config(s, cfg):
    cfg.setdefault("audio_format", "pcm_s16le")
    cfg.setdefault("sample_rate", 16000)
    cfg.setdefault("num_channels", 1)
    cfg.pop("api_key", None)           # 密钥只放请求头
    s.sendall(frame(0x1, json.dumps(cfg, ensure_ascii=False).encode()))


def refused_by(j):
    if j.get("error_code"):
        raise Refused(f"{j.get('error_code')} {j.get('error_message', '')}")


def word_of(t):
    """一个字（或词的一截）和 Soniox 对它的把握；没给把握的不带这一项"""
    c = t.get("confidence")
    return {"text": t["text"], "confidence": round(c, 3)} if isinstance(c, (int, float)) else {"text": t["text"]}


def result(text, ms, words):
    """最终结果那一行；words 是 None = 没要每个字的把握"""
    r = {"text": text, "ms": ms}
    if words is not None:
        r["words"] = words
    return r


def close(s):
    try:
        s.sendall(frame(0x8, b"\x03\xe8"))
        s.close()
    except OSError:
        pass


def whole(path, key, cfg):
    t0 = time.time()
    try:
        pcm = pcm_of(path)
    except Exception as e:  # noqa: BLE001
        return out({"error": "bad_audio", "detail": str(e)})
    words = [] if cfg.pop("words", False) else None
    s, _ = connect(key)
    send_config(s, cfg)
    for i in range(0, len(pcm), CHUNK):
        s.sendall(frame(0x2, pcm[i:i + CHUNK]))
    s.sendall(frame(0x1, b""))         # 空文本 = 说完了

    got = []
    while True:
        op, data = read_message(s)
        if op == 0x8:
            break
        if op != 0x1:
            continue
        try:
            j = json.loads(data.decode("utf-8"))
        except ValueError:
            continue
        refused_by(j)
        for t in j.get("tokens") or []:
            if t.get("is_final") and t.get("text") and t["text"] not in SPECIAL:
                got.append(t["text"])
                if words is not None:
                    words.append(word_of(t))
        if j.get("finished"):
            break
    close(s)
    out(result("".join(got).strip(), int((time.time() - t0) * 1000), words))


# ---------------------------------------------------------------- 边说边认
class Frames:
    """从收到的字节里切出完整的 WebSocket 消息（不阻塞：不够一条就留着等下次）"""

    def __init__(self):
        self.buf, self.parts, self.op = b"", b"", None

    def feed(self, data):
        self.buf += data
        msgs = []
        while True:
            b = self.buf
            if len(b) < 2:
                break
            op, fin, n, at = b[0] & 0x0F, b[0] & 0x80, b[1] & 0x7F, 2
            if n == 126:
                if len(b) < 4:
                    break
                n, at = struct.unpack("!H", b[2:4])[0], 4
            elif n == 127:
                if len(b) < 10:
                    break
                n, at = struct.unpack("!Q", b[2:10])[0], 10
            mask = None
            if b[1] & 0x80:
                mask, at = b[at:at + 4], at + 4
            if len(b) < at + n:
                break
            payload = b[at:at + n]
            if mask:
                payload = bytes(x ^ mask[i % 4] for i, x in enumerate(payload))
            self.buf = b[at + n:]
            if op >= 0x8:                  # 控制帧不分片，可以夹在分片中间
                msgs.append((op, payload))
                continue
            if op:
                self.op, self.parts = op, b""
            self.parts += payload
            if fin:
                msgs.append((self.op, self.parts))
                self.parts = b""
        return msgs


class Lines:
    """标准输入按行读（select 之后用 os.read，不经 Python 的缓冲，免得一行被缓冲吃掉 select 看不到）"""

    def __init__(self):
        self.fd, self.buf, self.eof = sys.stdin.fileno(), b"", False

    def read(self, fill):
        """已经攒下的整行；fill = select 说有新数据，先读进来（开头读密钥时可能把后面的「end」也一起读进来了）"""
        if fill:
            part = os.read(self.fd, 4096)
            if not part:
                self.eof = True
            self.buf += part
        *lines, self.buf = self.buf.split(b"\n")
        return [x.decode(errors="replace").strip() for x in lines]

    def first(self, n):
        """开头的 n 行（密钥、配置）：阻塞读"""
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


def live(path, key, cfg, inp):
    t0 = time.time()
    words = [] if cfg.pop("words", False) else None
    s, rest = connect(key)
    send_config(s, cfg)
    out({"ready": int((time.time() - t0) * 1000)})
    frames, f, pos, odd = Frames(), None, None, b""
    final, shown, ended, t_end, closed = "", None, False, None, False

    def pump(last):
        """把录音文件新长出来的部分发出去；last = 文件已经写完"""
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
        while True:
            data = f.read(CHUNK)
            if not data:
                break
            data, odd = odd + data, b""
            if len(data) % 2:              # 样本两个字节，半个先留着
                data, odd = data[:-1], data[-1:]
            if data:
                s.sendall(frame(0x2, data))
        if last:
            odd = b""

    def handle(op, data):
        nonlocal final, shown
        if op == 0x9:
            s.sendall(frame(0xA, data))
            return False
        if op == 0x8:
            raise ConnectionError("Soniox 先断开了")
        if op != 0x1:
            return False
        try:
            j = json.loads(data.decode("utf-8"))
        except ValueError:
            return False
        refused_by(j)
        pending, endpoint = [], False
        for t in j.get("tokens") or []:
            text = t.get("text") or ""
            if text == "<end>":
                endpoint = True             # 开了 enable_endpoint_detection：说完一句停下来了（语音命令模式用）
            if not text or text in SPECIAL:
                continue
            if t.get("is_final"):
                final += text
                if words is not None:
                    words.append(word_of(t))
            else:
                pending.append(text)
        now = (final, "".join(pending))
        if now != shown and not j.get("finished"):
            shown = now
            out({"final": now[0].lstrip(), "pending": now[1] if now[0].strip() else now[1].lstrip()})
        if endpoint and not j.get("finished"):
            out({"endpoint": True, "final": final.lstrip()})
        return bool(j.get("finished"))

    for op, data in frames.feed(rest):
        if handle(op, data):
            break
    while True:
        if ended and time.time() - t_end > TIMEOUT:
            close(s)
            return out({"error": "timeout", "detail": "松手后等不到最终结果"})
        watch = [s] if inp.eof else [s, inp.fd]
        ready = [s] if getattr(s, "pending", lambda: 0)() else select.select(watch, [], [], TICK)[0]
        for line in inp.read(inp.fd in ready):
            if line == "end" and not ended:
                ended, t_end = True, time.time()
            elif line == "cancel":
                return close(s)
        if inp.eof and not ended:          # Hammerspoon 那边不要了
            return close(s)
        if not closed:
            pump(ended)
            if ended:
                s.sendall(frame(0x1, b""))  # 空文本 = 说完了
                closed = True
        if s in ready:
            data = s.recv(65536)
            if not data:
                raise ConnectionError("连接断了")
            for op, msg in frames.feed(data):
                if handle(op, msg):
                    close(s)
                    return out(result(final.strip(), int((time.time() - (t_end or t0)) * 1000), words))


def main():
    args = sys.argv[1:]
    is_live = args[:1] == ["--live"]
    if is_live:
        args = args[1:]
    if not args:
        return out({"error": "usage"})
    inp = Lines()
    key, cfg_line = (x.strip() for x in inp.first(2))
    try:
        cfg = json.loads(cfg_line or "{}")
    except ValueError:
        cfg = {}
    if not key:
        return out({"error": "no_key"})
    try:
        live(args[0], key, cfg, inp) if is_live else whole(args[0], key, cfg)
    except Refused as e:
        out({"error": "soniox", "detail": str(e)})
    except (OSError, ConnectionError, ssl.SSLError) as e:
        out({"error": "net", "detail": str(e)})


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    main()
