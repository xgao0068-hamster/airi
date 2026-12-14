"""soniox_ws.py 的最终结果带不带每个字的把握（PRO-692，聊天卡纠错用）。
本机起一个假 Soniox（SONIOX_FAKE），不连网、不用真密钥；录音写在临时目录。
跑：python3 soniox_ws_spec.py（test/run.sh 会自动找 *_spec.py）。"""
import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
import soniox_ws

TOKENS = [
    {"text": "开", "is_final": True, "confidence": 0.97},
    {"text": "护", "is_final": True, "confidence": 0.41234},
    {"text": "。", "is_final": True},
    {"text": "<fin>", "is_final": True, "confidence": 1},
]


def run(live, extra):
    """跑一次脚本，返回 (最终结果那一行, 假 Soniox 收到的配置)"""
    server = socket.socket()
    server.bind(("127.0.0.1", 0))
    server.listen(1)
    server.settimeout(10)
    seen = {}

    def serve():
        c, _ = server.accept()
        with c:
            c.settimeout(10)
            head = b""
            while b"\r\n\r\n" not in head:
                head += c.recv(4096)
            c.sendall(b"HTTP/1.1 101 Switching Protocols\r\n\r\n")
            seen["cfg"] = json.loads(soniox_ws.read_message(c)[1])
            while soniox_ws.read_message(c) != (0x1, b""):
                pass
            body = json.dumps({"tokens": TOKENS, "finished": True}).encode()
            c.sendall(bytes([0x81, 126]) + struct.pack("!H", len(body)) + body)
            c.recv(64)   # 等脚本发来关闭帧

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "chat-1.wav")
        with wave.open(path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(16000)
            w.writeframes(b"\0\0" * 1600)
        cfg = dict({"model": "m"}, **extra)
        stdin = "testkey\n" + json.dumps(cfg) + "\n" + ("end\n" if live else "")
        args = [sys.executable, "-I", os.path.join(HERE, "soniox_ws.py")] + (["--live"] if live else []) + [path]
        env = dict(os.environ, SONIOX_FAKE="127.0.0.1:%d" % server.getsockname()[1])
        done = subprocess.run(args, input=stdin.encode(), capture_output=True, env=env, timeout=20)
    thread.join(10)
    server.close()
    lines = done.stdout.decode().strip().splitlines()
    return json.loads(lines[-1]), seen["cfg"]


class Words(unittest.TestCase):
    def check_words(self, live):
        result, cfg = run(live, {"words": True})
        self.assertEqual(result["text"], "开护。")
        self.assertEqual(result["words"], [
            {"text": "开", "confidence": 0.97},
            {"text": "护", "confidence": 0.412},
            {"text": "。"},
        ])
        self.assertNotIn("words", cfg, "这一项不发给 Soniox")

    def check_plain(self, live):
        result, cfg = run(live, {})
        self.assertEqual(result["text"], "开护。")
        self.assertNotIn("words", result)
        self.assertNotIn("words", cfg)

    def test_whole_with_words(self):
        self.check_words(False)

    def test_live_with_words(self):
        self.check_words(True)

    def test_whole_without_words(self):
        self.check_plain(False)

    def test_live_without_words(self):
        self.check_plain(True)


if __name__ == "__main__":
    unittest.main()
