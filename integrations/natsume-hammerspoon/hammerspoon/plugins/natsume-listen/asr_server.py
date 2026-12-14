"""夏目的耳朵：本机中文识别小服务（Whisper large-v3-turbo，mlx，Apple 芯片 GPU）。
由 Hammerspoon 的 natsume/listen.lua 在需要时用 natsume 项目的 .venv 启动（那里已装 mlx_whisper、模型已下载），常驻、只听 127.0.0.1。
做法照 natsume 项目 natsume/voice/asr.py（只读参考）和 语音助手/语音交互建议-来自Undersong.md 第 2、3 节：
- 先按房间底噪找出说话的那段，整段没说话就不识别（Whisper 对静音会编句子）；
- 提示「以下是普通话的句子。」让它写简体；编出来的句子（谢谢观看、字幕由……）丢掉；
- 模型启动时就加载并预热，第一句不用等。
接口：
  GET  /health                         → {"ok": true}
  POST /transcribe {"path": "x.wav", "hint": "应用名 应用名 ……", "retry": true}
       → {"text": "...", "ms": 识别耗时, "speech_s": 说话秒数} 或 {"error": "no_speech" | "made_up" | "bad_audio", ...}
       请求带 "retry": true 且有 hint 时，转出来是编的（复读）就只用默认提示再转一次，返回里多一个 "retried": "no_hint"（#218）
用法：<natsume>/.venv/bin/python asr_server.py --port 47800
"""
import argparse
import json
import os
import re
import sys
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock

import numpy as np

os.environ["HF_HUB_OFFLINE"] = "1"  # 模型只从磁盘加载，由设置面板显式下载

RATE = 16000
MODEL = "mlx-community/whisper-large-v3-turbo"
PROMPT = "以下是普通话的句子。"
MADE_UP = ("ご視聴ありがとうございました", "チャンネル登録", "thanksforwatching", "thankyouforwatching", "pleasesubscribe",
           "amaraorg", "不吝点赞", "不吝點贊", "明镜与点点", "字幕由", "字幕提供", "谢谢观看", "謝謝觀看", "谢谢收看", "謝謝收看",
           "词曲", "作词", "作曲", "编曲")   # 2026-10-24 实测：听到音乐或自己的回话时编出「词曲 李宗盛李宗盛……」
FRAME = int(0.03 * RATE)      # 30 毫秒一帧
MIN_LEVEL = 0.004             # 再安静的房间，比这还小的不算说话
MIN_SPEECH = 0.25             # 说话总长不到这么多秒，当没说
PAD = 0.2                     # 说话段前后多留一点
lock = Lock()


def read_wav(path):
    with wave.open(path, "rb") as w:
        if w.getsampwidth() != 2 or w.getnchannels() != 1 or w.getframerate() != RATE:
            raise ValueError(f"要 16kHz 单声道 16 位：{w.getframerate()} {w.getnchannels()} {w.getsampwidth()}")
        data = w.readframes(w.getnframes())
    return np.frombuffer(data, dtype=np.int16).astype(np.float32) / 32768.0


def speech_span(x):
    n = len(x) // FRAME
    if n == 0:
        return None
    levels = np.sqrt((x[: n * FRAME].reshape(n, FRAME) ** 2).mean(axis=1))
    ordered = np.sort(levels)
    noise, peak = ordered[len(ordered) // 10], ordered[-1]
    threshold = max(MIN_LEVEL, min(noise * 3, peak * 0.3))
    loud = np.nonzero(levels > threshold)[0]
    if len(loud) * FRAME < MIN_SPEECH * RATE:
        return None
    pad = int(PAD * RATE)
    return max(0, loud[0] * FRAME - pad), min(len(x), (loud[-1] + 1) * FRAME + pad), len(loud) * FRAME / RATE


def made_up(text, segments=()):
    plain = re.sub(r"[\s\W_]+", "", text.lower())
    if any(m in plain for m in MADE_UP):
        return True
    # 复读：同一小段（2–6 个字）连着出现 4 次以上，是 Whisper 卡住编出来的
    if re.search(r"(.{2,6})\1{3,}", plain):
        return True
    # 压缩比太高（字很多但重复）也是复读
    return any((s.get("compression_ratio") or 0) > 2.4 for s in segments)


def transcribe(path, hint="", retry=False):
    import mlx_whisper
    try:
        x = read_wav(path)
    except Exception as e:  # noqa: BLE001
        return {"error": "bad_audio", "detail": str(e)}
    peak = float(np.abs(x).max()) if len(x) else 0.0
    span = speech_span(x)
    if span is None:
        return {"error": "no_speech", "peak": round(peak, 4)}
    a, b, speech_s = span
    t0 = time.time()

    def once(prompt):
        with lock:
            out = mlx_whisper.transcribe(x[a:b], path_or_hf_repo=MODEL, language="zh", temperature=0.0,
                                         condition_on_previous_text=False, initial_prompt=prompt, verbose=None)
        text = (out.get("text") or "").strip()
        return text, not text or made_up(text, out.get("segments") or ())

    text, bad = once(PROMPT[:-1] + "，" + hint if hint else PROMPT)   # 「以下是普通话的句子，会提到这些应用：……。」
    retried = None
    # #218：带上应用提示后，录音前头有点杂声或声音被回声消除弄花了，Whisper 会照着提示里的应用名复读
    # （某台 Mac 11-29：同一份麦克风录音，默认提示转对「打开计算器。」，带应用提示复读「打开计算器Ｂ打开计算器Ｂ……」）。
    # 判成编的就只用默认提示再转一次（多花一次识别，只在出事时）；还不行才当没听清。没带提示的再转也一样，不重转。
    # 只有请求里明说 retry 才重转（asr.lua 只给口令带）：听写、聊天卡插字转错了会直接打进去，比不打还糟（11-30 统筹定）；
    # 不靠比对提示文字猜是哪种提示
    if bad and hint and retry:
        retried = "no_hint"
        text, bad = once(PROMPT)
        print(f"带提示转出复读，只用默认提示重转：{'还是编的' if bad else '转出来了'}", flush=True)
    ms = int((time.time() - t0) * 1000)
    tag = {"retried": retried} if retried else {}
    if bad:
        return {"error": "made_up", "text": text, "ms": ms, **tag}
    return {"text": text, "ms": ms, "speech_s": round(speech_s, 2), **tag}


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._send(200, {"ok": True}) if self.path == "/health" else self._send(404, {"error": "not_found"})

    def do_POST(self):
        if self.path != "/transcribe":
            return self._send(404, {"error": "not_found"})
        try:
            req = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
            self._send(200, transcribe(req["path"], req.get("hint", ""), req.get("retry") is True))
        except Exception as e:  # noqa: BLE001
            self._send(500, {"error": "asr_error", "detail": str(e)})

    def log_message(self, *a):  # 不往 stderr 打每个请求
        pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=47800)
    args = ap.parse_args()
    import mlx_whisper
    t0 = time.time()
    mlx_whisper.transcribe(np.zeros(RATE, dtype=np.float32), path_or_hf_repo=MODEL, language="zh", verbose=None)  # 预热
    print(f"模型就绪 {time.time() - t0:.1f}s，听 127.0.0.1:{args.port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    main()
