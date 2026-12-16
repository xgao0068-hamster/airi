#!/usr/bin/env python3
"""OpenAI-compatible speech adapter for a GPT-SoVITS server on this Mac.

NatsumeAIRI posts `/v1/audio/speech`. This adapter turns the request into the
`/tts` request that `plugins/natsume/voice.lua` sends, and returns the WAV.

It listens on 127.0.0.1 and calls 127.0.0.1 only. A request gives the text and
one of the fixed voices, and nothing else. The reference audio, the reference
text, and the optional weights come from a private config file of the user.
It never starts, stops, or restarts the GPT-SoVITS server.

It prints one line per speech request. The line has no text and no path.

Usage: voice-adapter.py [--port N] [--config FILE]
"""

import argparse
import hmac
import http.client
import io
import json
import os
import signal
import socket
import sys
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote

HOST = "127.0.0.1"
DEFAULT_PORT = 18766
DEFAULT_CONFIG = "~/.config/natsume-voice/config.json"
# The speech settings list only the model IDs that contain "tts".
SPEECH_MODEL = "natsume-sovits-tts"
# Voice ID in the app -> `text_lang` of GPT-SoVITS.
VOICES = {"natsume-zh": "zh", "natsume-ja": "ja"}
MAX_BODY_BYTES = 16 * 1024
MAX_TEXT_CHARS = 500
MAX_AUDIO_BYTES = 32 * 1024 * 1024

# Error code -> (HTTP status, message). The app shows the message, so it names no path and no text.
ERRORS = {
    "bad_host": (403, "the Host header is not this adapter"),
    "no_config": (503, "there is no usable voice config, see the adapter terminal"),
    "bad_key": (401, "the API key does not match the voice config"),
    "bad_request": (400, "the request is not a JSON object with a length"),
    "too_large": (413, "the request is too large"),
    "bad_voice": (400, "the voice must be natsume-zh or natsume-ja"),
    "bad_text": (400, "the text is empty, too long, or has no letters"),
    "bad_format": (400, "only the wav response format is available"),
    "upstream_down": (503, "the GPT-SoVITS server does not answer"),
    "upstream_timeout": (504, "the GPT-SoVITS server took too long"),
    "upstream_error": (502, "the GPT-SoVITS server refused the request"),
    "weights_failed": (502, "the GPT-SoVITS server did not load the weights"),
    "invalid_audio": (502, "the GPT-SoVITS server returned no usable WAV"),
}


class Failure(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


class ConfigError(Exception):
    pass


def load_config(path):
    """Read the private config. An error names the problem and the field, not a value."""
    try:
        with open(os.path.expanduser(path), "rb") as handle:
            data = json.loads(handle.read())
    except OSError:
        raise ConfigError("cannot read the config file") from None
    except ValueError:
        raise ConfigError("the config file is not JSON") from None
    if not isinstance(data, dict):
        raise ConfigError("the config file is not a JSON object")

    def text(name):
        value = data.get(name)
        if not isinstance(value, str) or not value.strip():
            raise ConfigError(f"the field {name} is missing or empty")
        return value

    config = {name: text(name) for name in ("api_key", "ref_audio_path", "prompt_text", "prompt_lang")}
    if not (config["api_key"].isascii() and config["api_key"].isprintable()):
        raise ConfigError("the field api_key must be printable ASCII")

    weights = ("gpt_weights_path", "sovits_weights_path")
    if any(name in data for name in weights):
        config.update({name: text(name) for name in weights})

    port = data.get("upstream_port", 9880)
    if type(port) is not int or not 0 < port < 65536:
        raise ConfigError("the field upstream_port must be a port number")
    timeout = data.get("timeout", 60)
    if type(timeout) not in (int, float) or not 0 < timeout <= 600:
        raise ConfigError("the field timeout must be 1 to 600 seconds")
    config.update(upstream_port=port, timeout=timeout)
    return config


def check_wav(audio):
    try:
        with wave.open(io.BytesIO(audio)) as wav:
            size = wav.getnframes() * wav.getnchannels() * wav.getsampwidth()
            if size <= 0 or len(wav.readframes(wav.getnframes())) != size:
                raise Failure("invalid_audio")
    except (wave.Error, EOFError):
        raise Failure("invalid_audio") from None


class Upstream:
    """The GPT-SoVITS server. `http.client` follows no redirect and reads no proxy setting."""

    def __init__(self, config):
        self.config = config
        self.weights_loaded = False
        # One inference at a time. The app sends up to four requests together,
        # and the timeout of one must not count the wait for the others.
        self.lock = threading.Lock()

    def request(self, method, path, body=None):
        deadline = time.monotonic() + self.config["timeout"]
        connection = http.client.HTTPConnection(HOST, self.config["upstream_port"], timeout=self.config["timeout"])
        try:
            headers = {} if body is None else {"Content-Type": "application/json"}
            connection.request(method, path, body=body, headers=headers)
            response = connection.getresponse()
            chunks, size = [], 0
            while True:
                chunk = response.read1(65536)
                if not chunk:
                    break
                size += len(chunk)
                if size > MAX_AUDIO_BYTES:
                    raise Failure("invalid_audio")
                if time.monotonic() > deadline:
                    raise Failure("upstream_timeout")
                chunks.append(chunk)
            # `read1` returns what arrived when the connection closes early.
            if response.length:
                raise Failure("invalid_audio")
            return response.status, b"".join(chunks)
        except socket.timeout:
            raise Failure("upstream_timeout") from None
        except (OSError, http.client.HTTPException):
            # A restarted server has its default weights again.
            self.weights_loaded = False
            raise Failure("upstream_down") from None
        finally:
            connection.close()

    def load_weights(self):
        """The same two calls as voice.lua, only when the config names the weights."""
        if self.weights_loaded or "gpt_weights_path" not in self.config:
            return
        for route, name in (("/set_gpt_weights", "gpt_weights_path"), ("/set_sovits_weights", "sovits_weights_path")):
            status, _ = self.request("GET", f"{route}?weights_path={quote(self.config[name], safe='')}")
            if status != 200:
                raise Failure("weights_failed")
        self.weights_loaded = True

    def synthesize(self, text, lang):
        body = json.dumps({
            "text": text,
            "text_lang": lang,
            "ref_audio_path": self.config["ref_audio_path"],
            "prompt_text": self.config["prompt_text"],
            "prompt_lang": self.config["prompt_lang"],
            "text_split_method": "cut5",
            "speed_factor": 1.0,
            "top_k": 15,
            "top_p": 1.0,
            "temperature": 1.0,
            "media_type": "wav",
            "streaming_mode": False,
        }).encode()
        with self.lock:
            self.load_weights()
            status, audio = self.request("POST", "/tts", body)
        if status != 200:
            raise Failure("upstream_error")
        check_wav(audio)
        return audio


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, config=None, log=sys.stdout):
        super().__init__((HOST, port), Handler)
        self.config = config
        self.upstream = None if config is None else Upstream(config)
        self.log = log
        self.count = 0
        self.log_lock = threading.Lock()

    def note(self, outcome):
        with self.log_lock:
            self.count += 1
            print(f"speech request #{self.count}: {outcome}", file=self.log, flush=True)

    def handle_error(self, request, client_address):
        # The default prints a traceback, which has local paths.
        print("voice-adapter: a connection failed", file=sys.stderr, flush=True)


class Handler(BaseHTTPRequestHandler):
    # A client that sends less than its Content-Length cannot hold a thread.
    timeout = 10

    def log_message(self, *args):
        pass

    def send(self, status, content_type, body):
        self.send_response(status)
        # The app page has another origin, so the browser needs these headers.
        self.send_header("Access-Control-Allow-Origin", "*")
        # A "*" value does not cover the Authorization header, so repeat the requested names.
        requested = self.headers.get("Access-Control-Request-Headers")
        self.send_header("Access-Control-Allow-Headers", requested or "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_json(self, value, status=200):
        self.send(status, "application/json", json.dumps(value).encode())

    def send_failure(self, code):
        status, message = ERRORS[code]
        self.send_json({"error": {"code": code, "message": f"natsume voice: {message}"}}, status)

    def check_host(self):
        """A web page that points its own domain at 127.0.0.1 sends that domain as the Host."""
        port = self.server.server_address[1]
        if self.headers.get("Host") not in (f"127.0.0.1:{port}", f"localhost:{port}"):
            raise Failure("bad_host")

    def do_OPTIONS(self):
        self.send(204, "text/plain", b"")

    def do_GET(self):
        try:
            self.check_host()
        except Failure as failure:
            self.send_failure(failure.code)
            return
        if self.path.split("?")[0] == "/v1/models":
            data = [{"id": SPEECH_MODEL, "object": "model", "owned_by": "local"}]
            self.send_json({"object": "list", "data": data})
        else:
            self.send_json({"error": "not found"}, 404)

    def do_POST(self):
        if self.path.split("?")[0] != "/v1/audio/speech":
            # Read a short body first, for the same reason as in `speech`.
            try:
                self.read_body()
            except Failure:
                pass
            self.send_json({"error": "not found"}, 404)
            return
        try:
            voice, audio = self.speech()
        except Failure as failure:
            self.server.note(f"error {failure.code}")
            self.send_failure(failure.code)
            return
        self.server.note(f"ok {voice}")
        self.send(200, "audio/wav", audio)

    def read_body(self):
        length = self.headers.get("Content-Length", "")
        if not (length.isascii() and length.isdigit()):
            raise Failure("bad_request")
        if int(length) > MAX_BODY_BYTES:
            raise Failure("too_large")
        return self.rfile.read(int(length))

    def speech(self):
        # Read the body first. Closing with unread data can reset the connection before the app reads the error.
        raw = self.read_body()
        self.check_host()
        config = self.server.config
        if config is None:
            raise Failure("no_config")
        given = self.headers.get("Authorization", "").encode("utf-8", "replace")
        if not hmac.compare_digest(given, f"Bearer {config['api_key']}".encode()):
            raise Failure("bad_key")
        try:
            body = json.loads(raw)
        except (ValueError, RecursionError):
            raise Failure("bad_request") from None
        if not isinstance(body, dict):
            raise Failure("bad_request")
        # Every other field of the request is ignored.
        voice = body.get("voice")
        if not isinstance(voice, str) or voice not in VOICES:
            raise Failure("bad_voice")
        if body.get("response_format", "wav") != "wav":
            raise Failure("bad_format")
        text = body.get("input")
        if not isinstance(text, str) or len(text) > MAX_TEXT_CHARS or not any(char.isalnum() for char in text):
            raise Failure("bad_text")
        return voice, self.server.upstream.synthesize(text, VOICES[voice])


def stop(signum, frame):
    raise KeyboardInterrupt


def main(argv=None):
    parser = argparse.ArgumentParser(description="OpenAI-compatible speech adapter for a local GPT-SoVITS server.")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--config", default=DEFAULT_CONFIG, help=f"private voice config (default: {DEFAULT_CONFIG})")
    args = parser.parse_args(argv)

    config = None
    try:
        config = load_config(args.config)
    except ConfigError as error:
        print(f"voice-adapter: no usable config: {error}. Each speech request gets an error.", file=sys.stderr, flush=True)
    try:
        server = Server(args.port, config)
    except (OSError, OverflowError):
        print(f"voice-adapter: cannot listen on port {args.port}", file=sys.stderr)
        return 1
    signal.signal(signal.SIGTERM, stop)
    print(f"voice-adapter: http://127.0.0.1:{server.server_address[1]}/v1/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    print("voice-adapter: stopped", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
