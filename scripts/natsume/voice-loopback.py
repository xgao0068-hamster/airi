#!/usr/bin/env python3
"""Loopback chat and speech server for isolated voice tests of NatsumeAIRI.

It answers each chat request with one fixed reply, and each speech request with
one fixed WAV file. It prints one line per request, so a tester can count how
many times the app asked for speech. It listens on 127.0.0.1 only and needs no
key. Request text is never printed.

Usage: voice-loopback.py [--port N] [--reply TEXT] [--speech-file WAV] [--delay SECONDS]
"""

import argparse
import io
import json
import math
import struct
import sys
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "natsume-loopback"
# The speech settings list only the model IDs that contain "tts".
SPEECH_MODEL = "natsume-loopback-tts"
DEFAULT_REPLY = "Loopback reply number forty two."


def tone_wav(seconds=1.0, rate=24000, hertz=440.0):
    """A short mono 16-bit tone, used when no speech file is given."""
    frames = b"".join(
        struct.pack("<h", int(8000 * math.sin(2 * math.pi * hertz * i / rate)))
        for i in range(int(seconds * rate))
    )
    out = io.BytesIO()
    with wave.open(out, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(rate)
        wav.writeframes(frames)
    return out.getvalue()


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, reply=DEFAULT_REPLY, speech=None, log=sys.stdout, delay=0.0):
        super().__init__(("127.0.0.1", port), Handler)
        self.reply = reply
        self.delay = delay
        self.speech = speech if speech is not None else tone_wav()
        self.log = log
        self.counts = {}
        self.lock = threading.Lock()

    def note(self, kind):
        with self.lock:
            self.counts[kind] = self.counts.get(kind, 0) + 1
            print(f"{kind} request #{self.counts[kind]}", file=self.log, flush=True)


class Handler(BaseHTTPRequestHandler):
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

    def do_OPTIONS(self):
        self.send(204, "text/plain", b"")

    def do_GET(self):
        if self.path.split("?")[0] == "/v1/models":
            data = [{"id": name, "object": "model", "owned_by": "local"} for name in (MODEL, SPEECH_MODEL)]
            self.send_json({"object": "list", "data": data})
        else:
            self.send_json({"error": "not found"}, 404)

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            self.send_json({"error": "bad json"}, 400)
            return
        path = self.path.split("?")[0]
        if path == "/v1/chat/completions":
            self.server.note("chat")
            time.sleep(self.server.delay)
            try:
                self.chat(bool(body.get("stream")))
            except (BrokenPipeError, ConnectionResetError):
                pass  # The app cancelled the request while it waited.
        elif path == "/v1/audio/speech":
            self.server.note("speech")
            self.send(200, "audio/wav", self.server.speech)
        else:
            self.send_json({"error": "not found"}, 404)

    def chat(self, stream):
        base = {"id": "loopback", "created": 0, "model": MODEL}
        usage = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
        if not stream:
            message = {"role": "assistant", "content": self.server.reply}
            self.send_json({**base, "object": "chat.completion", "usage": usage,
                            "choices": [{"index": 0, "message": message, "finish_reason": "stop"}]})
            return
        chunk = {**base, "object": "chat.completion.chunk"}
        events = [
            {**chunk, "choices": [{"index": 0, "delta": {"role": "assistant", "content": self.server.reply}, "finish_reason": None}]},
            {**chunk, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": usage},
        ]
        data = "".join(f"data: {json.dumps(event)}\n\n" for event in events) + "data: [DONE]\n\n"
        self.send(200, "text/event-stream", data.encode())


def main(argv=None):
    parser = argparse.ArgumentParser(description="Loopback chat and speech server for NatsumeAIRI voice tests.")
    parser.add_argument("--port", type=int, default=18765)
    parser.add_argument("--reply", default=DEFAULT_REPLY, help="the fixed reply text")
    parser.add_argument("--speech-file", help="WAV file that answers each speech request (default: a 1 second tone)")
    parser.add_argument("--delay", type=float, default=0.0, help="seconds to wait before each chat reply")
    args = parser.parse_args(argv)

    speech = None
    if args.speech_file:
        try:
            with open(args.speech_file, "rb") as handle:
                speech = handle.read()
        except OSError as error:
            print(f"voice-loopback: cannot read the speech file: {error.strerror}", file=sys.stderr)
            return 1
    try:
        server = Server(args.port, args.reply, speech, delay=args.delay)
    except OSError as error:
        print(f"voice-loopback: cannot listen on port {args.port}: {error.strerror}", file=sys.stderr)
        return 1
    print(f"voice-loopback: http://127.0.0.1:{server.server_address[1]}/v1/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
