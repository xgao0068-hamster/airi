"""夏目口令 · 声纹（11-07 晚用户要：只认你的声音，别人或视频里喊「夏目」叫不醒她）。

本机 sherpa-onnx 的说话人向量（3D-Speaker CAM++ 中英，模型在 ~/Library/Caches/zhimo-natsume/speaker/，不进 git），
声音不出电脑。kws.py 认到唤醒词时调这里的 Voiceprint.score 看像不像你；这个文件也能单独跑，录底子、看分数：

  python voiceprint.py enroll --model 模型.onnx --out 声纹.json [--device 麦克风名] [--base 旧的声纹.json] [--drop 0.5] 文件.wav …
      用几段你的录音做底子（每段取向量、归一化、取平均）；--drop：和平均的相似度低于它的那几段去掉再平均（录进了别的声音、几乎没声音的）。
      --device：这份底子是哪个麦克风录的；--base：把旧声纹里别的麦克风的底子带过来，只换这一个
  python voiceprint.py score  --model 模型.onnx --profile 声纹.json 文件.wav …  每段和底子的相似度（余弦，-1~1，越大越像）和最像的是哪个麦克风的

声纹.json 每个麦克风一份平均向量（几百个小数），不存录音；放在 ~/Library/Application Support/zhimo-natsume/（这台 Mac 自己的）。
  {"version": 2, "model": …, "devices": {"Built-in Microphone": {"emb": […], "n": 5, "date": "…"}, …}}
  （11-07 晚用户：不同输入设备录出来差得多，按设备分开存；打分时和每一份比、取最像的。第一版只有一份 {"emb", "n", "date"}，读的时候当作「未知设备」）
录音不是 16k 单声道时先用 ffmpeg 转。
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
import wave

import numpy as np


def read_wav(path, ffmpeg="/opt/homebrew/bin/ffmpeg"):
    """读成 16k 单声道 float32；不是这个格式就先用 ffmpeg 转。"""
    try:
        with wave.open(path, "rb") as w:
            if w.getframerate() == 16000 and w.getnchannels() == 1 and w.getsampwidth() == 2:
                return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    except (wave.Error, EOFError):
        pass
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as t:
        tmp = t.name
    try:
        subprocess.run([ffmpeg, "-loglevel", "error", "-nostdin", "-y", "-i", path, "-ac", "1", "-ar", "16000",
                        "-sample_fmt", "s16", tmp], check=True)
        with wave.open(tmp, "rb") as w:
            return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    finally:
        os.unlink(tmp)


class Voiceprint:
    def __init__(self, model, threads=1):
        import sherpa_onnx
        cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=model, num_threads=threads)
        if not cfg.validate():
            raise ValueError("声纹模型配置不对：" + model)
        self.ex = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)
        self.profile = None

    def embed(self, samples):
        """一段声音（16k float32）→ 归一化的向量；太短（不到 0.5 秒）回 None。"""
        if samples is None or len(samples) < 8000:
            return None
        s = self.ex.create_stream()
        s.accept_waveform(16000, np.ascontiguousarray(samples, dtype=np.float32))
        s.input_finished()
        if not self.ex.is_ready(s):
            return None
        v = np.array(self.ex.compute(s), dtype=np.float32)
        n = np.linalg.norm(v)
        return v / n if n > 0 else None

    def load(self, path):
        j = read_profile(path)
        self.profiles = {}
        for name, d in j["devices"].items():
            v = np.array(d["emb"], dtype=np.float32)
            n = np.linalg.norm(v)
            if n > 0:
                self.profiles[name] = v / n
        self.profile = next(iter(self.profiles.values()), None)   # 兼容：只有一份时就是它
        return j

    def score_device(self, samples):
        """(和最像的那份底子的余弦相似度, 哪个麦克风的)；没有底子、声音太短回 (None, None)。"""
        if not getattr(self, "profiles", None):
            return None, None
        v = self.embed(samples)
        if v is None:
            return None, None
        best = max(self.profiles.items(), key=lambda kv: float(np.dot(v, kv[1])))
        return float(np.dot(v, best[1])), best[0]

    def score(self, samples):
        """和最像的那份底子的余弦相似度；没有底子、声音太短回 None。"""
        return self.score_device(samples)[0]


def read_profile(path):
    """读声纹.json，统一成第二版 {"devices": {名字: {emb, n, date}}}；第一版那一份当作「未知设备」。"""
    with open(path, encoding="utf-8") as f:
        j = json.load(f)
    if isinstance(j.get("devices"), dict):
        return j
    return {"version": 2, "model": j.get("model"), "devices": {"未知设备": {"emb": j["emb"], "n": j.get("n"), "date": j.get("date")}}}


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("enroll")
    e.add_argument("--model", required=True)
    e.add_argument("--out", required=True)
    e.add_argument("--drop", type=float, default=None)
    e.add_argument("--device", default="未知设备")
    e.add_argument("--base", default="")
    e.add_argument("files", nargs="+")
    s = sub.add_parser("score")
    s.add_argument("--model", required=True)
    s.add_argument("--profile", required=True)
    s.add_argument("files", nargs="+")
    a = ap.parse_args()
    vp = Voiceprint(a.model)
    if a.cmd == "enroll":
        vs = []
        for f in a.files:
            v = vp.embed(read_wav(f))
            if v is not None:
                vs.append(v)
        if not vs:
            print(json.dumps({"error": "没有能用的录音"}, ensure_ascii=False))
            return 1
        m = np.mean(vs, axis=0)
        m = m / np.linalg.norm(m)
        dropped = 0
        if a.drop is not None:
            keep = [v for v in vs if float(np.dot(v, m)) >= a.drop]
            dropped = len(vs) - len(keep)
            if keep:
                vs = keep
                m = np.mean(vs, axis=0)
                m = m / np.linalg.norm(m)
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        devices = {}
        if a.base and os.path.exists(a.base):
            try:
                devices = read_profile(a.base)["devices"]          # 别的麦克风的底子留着，只换这一个
            except Exception:  # noqa: BLE001
                devices = {}
        devices[a.device] = {"n": len(vs), "date": time.strftime("%Y-%m-%d %H:%M"), "emb": [round(float(x), 6) for x in m]}
        with open(a.out, "w", encoding="utf-8") as f:
            json.dump({"version": 2, "model": os.path.basename(a.model), "devices": devices}, f, ensure_ascii=False)
        # 底子里每段和平均的相似度：差得多的那段可能不是你（录进了别的声音）
        self_scores = sorted(round(float(np.dot(v, m)), 3) for v in vs)
        print(json.dumps({"ok": True, "device": a.device, "devices": sorted(devices), "n": len(vs), "dropped": dropped, "dim": len(m),
                          "self": self_scores}, ensure_ascii=False))
        return 0
    vp.load(a.profile)
    for f in a.files:
        sc, dev = vp.score_device(read_wav(f))
        print(json.dumps({"file": os.path.basename(f), "score": None if sc is None else round(sc, 3), "device": dev}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
