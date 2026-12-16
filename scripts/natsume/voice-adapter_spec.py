#!/usr/bin/env python3
"""Tests for voice-adapter.py. Run: python3 -I -B scripts/natsume/voice-adapter_spec.py

A stub takes the place of GPT-SoVITS. All config values and texts are invented.
"""

import importlib.util
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock
from urllib.parse import parse_qs, urlsplit

_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "voice-adapter.py")
_spec = importlib.util.spec_from_file_location("voice_adapter", _path)
adapter = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(adapter)

KEY = "test-key"
JA_TEXT = "テスト用の架空の文です。"
ZH_TEXT = "这是一句虚构的测试台词。"


def wav_bytes(frames=800):
    out = io.BytesIO()
    with wave.open(out, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(8000)
        wav.writeframes(b"\x00\x00" * frames)
    return out.getvalue()


class StubHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body, headers=None):
        self.send_response(status)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body) + self.server.missing_bytes))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlsplit(self.path)
        self.server.calls.append((url.path, parse_qs(url.query)))
        self.reply(self.server.weights_status, b"ok")

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.calls.append((self.path, body))
        with self.server.lock:
            self.server.active += 1
            self.server.most_active = max(self.server.most_active, self.server.active)
        time.sleep(self.server.delay)
        with self.server.lock:
            self.server.active -= 1
        try:
            self.reply(self.server.status, self.server.audio, self.server.headers)
        except OSError:
            pass  # The adapter gave up after its timeout.


def serve(server):
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


class AdapterTest(unittest.TestCase):
    def setUp(self):
        self.stub = ThreadingHTTPServer(("127.0.0.1", 0), StubHandler)
        self.stub.daemon_threads = True
        self.stub.calls, self.stub.headers = [], {}
        self.stub.status, self.stub.weights_status = 200, 200
        self.stub.audio, self.stub.missing_bytes = wav_bytes(), 0
        self.stub.delay, self.stub.active, self.stub.most_active = 0, 0, 0
        self.stub.lock = threading.Lock()
        serve(self.stub)
        self.addCleanup(self.close, self.stub)
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.log = io.StringIO()
        self.start(self.load())

    def close(self, server):
        server.shutdown()
        server.server_close()

    def config_file(self, value):
        path = os.path.join(self.directory.name, "config.json")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(value if isinstance(value, str) else json.dumps(value))
        return path

    def values(self, **extra):
        return {"api_key": KEY, "ref_audio_path": "/home/user/voice/sample.wav", "prompt_text": "架空の参照文です。",
                "prompt_lang": "ja", "upstream_port": self.stub.server_address[1], "timeout": 5, **extra}

    def load(self, **extra):
        return adapter.load_config(self.config_file(self.values(**extra)))

    def start(self, config):
        self.server = serve(adapter.Server(0, config, log=self.log))
        self.addCleanup(self.close, self.server)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def open(self, path, data=None, headers=None, method=None):
        request = urllib.request.Request(self.base + path, data=data, headers=headers or {}, method=method)
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(request, timeout=10) as response:
                return response.status, response.headers, response.read()
        except urllib.error.HTTPError as error:
            with error:
                return error.code, error.headers, error.read()

    def speak(self, body=None, key=KEY, headers=None):
        if body is None:
            body = {"model": adapter.SPEECH_MODEL, "input": JA_TEXT, "voice": "natsume-ja"}
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        return self.open("/v1/audio/speech", data, {"Authorization": f"Bearer {key}", **(headers or {})})

    def assert_failure(self, result, status, code):
        self.assertEqual(result[0], status)
        self.assertEqual(json.loads(result[2])["error"]["code"], code)
        self.assertEqual(self.log.getvalue().splitlines()[-1].split(": ", 1)[1], f"error {code}")

    def test_listens_on_loopback_only(self):
        self.assertEqual(self.server.server_address[0], "127.0.0.1")

    def test_both_languages_send_the_contract_of_voice_lua(self):
        for voice, lang, text in (("natsume-ja", "ja", JA_TEXT), ("natsume-zh", "zh", ZH_TEXT)):
            status, headers, audio = self.speak({"input": text, "voice": voice})
            self.assertEqual((status, headers["Content-Type"]), (200, "audio/wav"))
            self.assertEqual(audio, self.stub.audio)
            self.assertEqual(self.stub.calls[-1], ("/tts", {
                "text": text, "text_lang": lang, "ref_audio_path": "/home/user/voice/sample.wav",
                "prompt_text": "架空の参照文です。", "prompt_lang": "ja", "text_split_method": "cut5",
                "speed_factor": 1.0, "top_k": 15, "top_p": 1.0, "temperature": 1.0,
                "media_type": "wav", "streaming_mode": False,
            }))
        self.assertEqual(self.log.getvalue(), "speech request #1: ok natsume-ja\nspeech request #2: ok natsume-zh\n")

    def test_request_fields_cannot_set_paths_weights_or_the_upstream(self):
        status, _, _ = self.speak({
            "input": JA_TEXT, "voice": "natsume-ja", "ref_audio_path": "/home/user/other.wav",
            "gpt_weights_path": "/home/user/other.ckpt", "upstream_port": 1, "url": "http://192.0.2.1/",
        })
        self.assertEqual(status, 200)
        self.assertEqual([path for path, _ in self.stub.calls], ["/tts"])
        self.assertEqual(self.stub.calls[0][1]["ref_audio_path"], "/home/user/voice/sample.wav")
        self.assertNotIn("gpt_weights_path", self.stub.calls[0][1])
        for path in ("/set_gpt_weights", "/control?command=restart"):
            self.assertEqual(self.open(path)[0], 404)
            self.assertEqual(self.open(path, b"{}")[0], 404)
        self.assertEqual(len(self.stub.calls), 1)

    def test_weights_from_the_config_load_once(self):
        self.start(self.load(gpt_weights_path="/home/user/a b.ckpt", sovits_weights_path="/home/user/s&s.pth"))
        self.speak()
        self.speak()
        self.assertEqual(self.stub.calls[:2], [
            ("/set_gpt_weights", {"weights_path": ["/home/user/a b.ckpt"]}),
            ("/set_sovits_weights", {"weights_path": ["/home/user/s&s.pth"]}),
        ])
        self.assertEqual([path for path, _ in self.stub.calls[2:]], ["/tts", "/tts"])

    def test_failed_weights_stop_the_synthesis(self):
        self.start(self.load(gpt_weights_path="/home/user/a.ckpt", sovits_weights_path="/home/user/s.pth"))
        self.stub.weights_status = 400
        self.assert_failure(self.speak(), 502, "weights_failed")
        self.assertNotIn("/tts", [path for path, _ in self.stub.calls])
        self.stub.weights_status = 200
        self.assertEqual(self.speak()[0], 200)

    def test_redirect_is_not_followed(self):
        self.stub.status, self.stub.headers = 307, {"Location": "http://192.0.2.1/tts"}
        self.assert_failure(self.speak(), 502, "upstream_error")
        self.assertEqual(len(self.stub.calls), 1)

    def test_proxy_settings_are_ignored(self):
        with mock.patch.dict(os.environ, {"http_proxy": "http://192.0.2.1:9", "HTTP_PROXY": "http://192.0.2.1:9"}):
            self.assertEqual(self.speak()[0], 200)

    def test_bad_voice_text_format_and_body(self):
        cases = [
            ({"input": JA_TEXT, "voice": "alloy"}, 400, "bad_voice"),
            ({"input": JA_TEXT, "voice": ["natsume-ja"]}, 400, "bad_voice"),
            ({"input": "……。", "voice": "natsume-ja"}, 400, "bad_text"),
            ({"input": "a" * (adapter.MAX_TEXT_CHARS + 1), "voice": "natsume-ja"}, 400, "bad_text"),
            ({"input": 5, "voice": "natsume-ja"}, 400, "bad_text"),
            ({"input": JA_TEXT, "voice": "natsume-ja", "response_format": "mp3"}, 400, "bad_format"),
            (b"{", 400, "bad_request"),
            (b"[]", 400, "bad_request"),
            (b" " * (adapter.MAX_BODY_BYTES + 1), 413, "too_large"),
        ]
        for body, status, code in cases:
            with self.subTest(code=code):
                if code == "too_large":
                    # The adapter does not read this body, so the client can see a reset.
                    try:
                        self.assert_failure(self.speak(body), status, code)
                    except (ConnectionError, urllib.error.URLError):
                        pass
                else:
                    self.assert_failure(self.speak(body), status, code)
        self.assertEqual(self.stub.calls, [])

    def test_wrong_key_and_foreign_host(self):
        self.assert_failure(self.speak(key="wrong"), 401, "bad_key")
        self.assert_failure(self.speak(headers={"Host": "example.com"}), 403, "bad_host")
        self.assertEqual(self.open("/v1/models", headers={"Host": "example.com"})[0], 403)
        self.assertEqual(self.stub.calls, [])

    def test_missing_config_gives_a_named_error(self):
        self.start(None)
        self.assert_failure(self.speak(), 503, "no_config")

    def test_config_errors_name_the_problem_and_no_value(self):
        with self.assertRaisesRegex(adapter.ConfigError, "cannot read") as missing:
            adapter.load_config(os.path.join(self.directory.name, "absent.json"))
        self.assertNotIn(self.directory.name, str(missing.exception))
        cases = [
            ("{", "not JSON"),
            ("[]", "not a JSON object"),
            (self.values(prompt_text=" "), "prompt_text"),
            (self.values(api_key="架空"), "api_key"),
            (self.values(gpt_weights_path="/home/user/a.ckpt"), "sovits_weights_path"),
            (self.values(upstream_port="example.com:80"), "upstream_port"),
            (self.values(timeout=0), "timeout"),
        ]
        for value, message in cases:
            with self.subTest(message=message), self.assertRaisesRegex(adapter.ConfigError, message):
                adapter.load_config(self.config_file(value))

    def test_stopped_upstream(self):
        self.stub.shutdown()
        self.stub.server_close()
        self.assert_failure(self.speak(), 503, "upstream_down")

    def test_slow_upstream_times_out(self):
        self.start(self.load(timeout=0.2))
        self.stub.delay = 1
        self.assert_failure(self.speak(), 504, "upstream_timeout")

    def test_invalid_audio(self):
        cases = {"empty": b"", "not wav": b"not a wav file", "no frames": wav_bytes(0),
                 "short data": wav_bytes()[:-100]}
        for name, audio in cases.items():
            with self.subTest(name):
                self.stub.audio = audio
                self.assert_failure(self.speak(), 502, "invalid_audio")

    def test_connection_that_closes_early(self):
        self.stub.missing_bytes = 100
        self.assert_failure(self.speak(), 502, "invalid_audio")

    def test_upstream_error_body_is_not_passed_on(self):
        self.stub.status, self.stub.audio = 400, b'{"message": "/home/user/voice/sample.wav not found"}'
        result = self.speak()
        self.assert_failure(result, 502, "upstream_error")
        self.assertNotIn(b"/home/user", result[2])
        self.assertNotIn("/home/user", self.log.getvalue())

    def test_one_inference_at_a_time(self):
        self.stub.delay = 0.1
        threads = [threading.Thread(target=self.speak) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual((len(self.stub.calls), self.stub.most_active), (4, 1))

    def test_models_and_preflight_for_the_app(self):
        _, _, body = self.open("/v1/models")
        self.assertEqual([model["id"] for model in json.loads(body)["data"]], ["natsume-sovits-tts"])
        status, headers, _ = self.open("/v1/audio/speech", method="OPTIONS",
                                       headers={"Access-Control-Request-Headers": "authorization,content-type"})
        self.assertEqual(status, 204)
        self.assertEqual(headers["Access-Control-Allow-Headers"], "authorization,content-type")

    def test_sigterm_stops_the_process(self):
        process = subprocess.Popen(
            [sys.executable, "-I", "-B", _path, "--port", "0", "--config", self.config_file(self.values())],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            self.assertIn("voice-adapter: http://127.0.0.1:", process.stdout.readline())
            process.send_signal(signal.SIGTERM)
            out, _ = process.communicate(timeout=10)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
        self.assertEqual((process.returncode, out), (0, "voice-adapter: stopped\n"))


if __name__ == "__main__":
    unittest.main()
