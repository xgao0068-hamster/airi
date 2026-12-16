#!/usr/bin/env python3
"""Tests for voice-loopback.py. Run: python3 -I -B scripts/natsume/voice-loopback_spec.py"""

import importlib.util
import io
import json
import os
import threading
import time
import unittest
import urllib.error
import urllib.request
import wave

_spec = importlib.util.spec_from_file_location(
    "voice_loopback", os.path.join(os.path.dirname(os.path.abspath(__file__)), "voice-loopback.py"))
loopback = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(loopback)


class LoopbackTest(unittest.TestCase):
    def setUp(self):
        self.log = io.StringIO()
        self.server = loopback.Server(0, reply="fixed reply", log=self.log)
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def request(self, path, body=None, method=None, headers=None):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.base + path, data=data, method=method, headers=headers or {})
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(request, timeout=5) as response:
            return response.status, response.headers, response.read()

    def test_listens_on_loopback_only(self):
        self.assertEqual(self.server.server_address[0], "127.0.0.1")

    def test_models(self):
        _, _, body = self.request("/v1/models")
        ids = [model["id"] for model in json.loads(body)["data"]]
        self.assertEqual(ids, [loopback.MODEL, loopback.SPEECH_MODEL])

    def test_chat_returns_the_fixed_reply(self):
        _, _, body = self.request("/v1/chat/completions", {"model": loopback.MODEL, "messages": []})
        self.assertEqual(json.loads(body)["choices"][0]["message"]["content"], "fixed reply")

    def test_chat_waits_for_the_delay(self):
        self.server.delay = 0.2
        started = time.monotonic()
        self.request("/v1/chat/completions", {"messages": []})
        self.assertGreaterEqual(time.monotonic() - started, 0.2)

    def test_chat_stream_ends_with_done_and_carries_the_reply_once(self):
        _, headers, body = self.request("/v1/chat/completions", {"stream": True, "messages": []})
        self.assertEqual(headers["Content-Type"], "text/event-stream")
        lines = [line[len("data: "):] for line in body.decode().splitlines() if line.startswith("data: ")]
        self.assertEqual(lines[-1], "[DONE]")
        deltas = [json.loads(line)["choices"][0]["delta"].get("content", "") for line in lines[:-1]]
        self.assertEqual("".join(deltas), "fixed reply")

    def test_speech_returns_a_playable_wav_and_counts_each_request(self):
        for _ in range(2):
            _, headers, body = self.request("/v1/audio/speech", {"input": "private words", "voice": "v"})
        self.assertEqual(headers["Content-Type"], "audio/wav")
        with wave.open(io.BytesIO(body)) as wav:
            self.assertGreater(wav.getnframes(), 0)
        self.assertEqual(self.log.getvalue(), "speech request #1\nspeech request #2\n")

    def test_preflight_allows_the_app_origin(self):
        status, headers, _ = self.request("/v1/audio/speech", method="OPTIONS",
                                          headers={"Access-Control-Request-Headers": "authorization,content-type"})
        self.assertEqual(status, 204)
        self.assertEqual(headers["Access-Control-Allow-Origin"], "*")
        self.assertEqual(headers["Access-Control-Allow-Headers"], "authorization,content-type")

    def test_unknown_path_and_bad_json(self):
        with self.assertRaises(urllib.error.HTTPError) as missing:
            self.request("/v1/nothing", {})
        self.assertEqual(missing.exception.code, 404)
        request = urllib.request.Request(self.base + "/v1/chat/completions", data=b"{")
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with self.assertRaises(urllib.error.HTTPError) as bad:
            opener.open(request, timeout=5)
        self.assertEqual(bad.exception.code, 400)


if __name__ == "__main__":
    unittest.main()
