"""asr_server.py 的测试（#218）：请求带 retry: true（asr.lua 只给口令带）时，带提示转出复读（made_up）就只用默认提示再转一次；
不带 retry（听写、聊天卡插字）照旧报 made_up，服务不靠比对提示文字猜是哪种提示。
服务器上没有 mlx_whisper 和 numpy（test/run.sh 的 *_spec.py 只用标准库）：两个都在 sys.modules 里换成假的，
read_wav / speech_span 也换掉，请求照真的那样走 Handler.do_POST（JSON 进、JSON 出）。假解码器按 initial_prompt 里有没有额外提示决定吐什么，
照 #192 的麦克风录音：默认提示转对「打开计算器。」，带应用提示复读「打开计算器Ｂ打开计算器Ｂ……」。
跑：python3 -I asr_server_spec.py（test/run.sh 会自动找 *_spec.py）。"""
import io
import json
import os
import sys
import types

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)

fake_np = types.ModuleType("numpy")


class _Arr:
    def max(self):
        return 0.5


fake_np.abs = lambda x: _Arr()
sys.modules["numpy"] = fake_np

calls = []
replies = {}   # "hint" / "plain" → 解码器的输出 dict


def fake_transcribe(audio, **kw):
    calls.append(kw)
    prompt = kw.get("initial_prompt") or ""
    return dict(replies["hint" if "应用" in prompt or "一句普通话" in prompt else "plain"])


fake_mlx = types.ModuleType("mlx_whisper")
fake_mlx.transcribe = fake_transcribe
sys.modules["mlx_whisper"] = fake_mlx

import asr_server as S  # noqa: E402

S.read_wav = lambda path: [0.0] * 32000
S.speech_span = lambda x: (0, len(x), 1.5)

HINT = "开头常叫她的名字「夏目」，会提到这些应用：计算器、微信、Dia、备忘录。"
LOOP = {"text": "打开计算器Ｂ" * 20, "segments": [{"compression_ratio": 1.2}]}
GOOD = {"text": "打开计算器。", "segments": [{"compression_ratio": 1.0}]}

passed, failed = 0, 0


def check(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
        print("  ✓ " + name)
    else:
        failed += 1
        print("  ✗ " + name + ("：" + str(detail) if detail else ""))


def post(body):
    """照真的请求走一遍 Handler：/transcribe，JSON 进，拿回 (状态码, JSON)"""
    raw = json.dumps(body).encode("utf-8")
    h = S.Handler.__new__(S.Handler)
    h.path, h.headers, h.rfile = "/transcribe", {"Content-Length": str(len(raw))}, io.BytesIO(raw)
    got = []
    h._send = lambda code, obj: got.append((code, obj))
    h.do_POST()
    return got[0]


def run(hint, hint_reply, plain_reply, retry=None):
    calls.clear()
    replies["hint"], replies["plain"] = hint_reply, plain_reply
    body = {"path": "x.wav", "hint": hint}
    if retry is not None:
        body["retry"] = retry
    code, obj = post(body)
    return obj if code == 200 else {"http": code, **obj}


print("口令：带应用提示、请求带 retry，复读 → 只用默认提示再转一次")
r = run(HINT, LOOP, GOOD, True)
check("结果是不带提示转出的那句", r.get("text") == "打开计算器。", r)
check("不再报 made_up", "error" not in r, r)
check("返回里标明重转过（Mac 清单数次数用）", r.get("retried") == "no_hint", r)
check("一共转了两次", len(calls) == 2, len(calls))
if len(calls) == 2:
    check("第一次带应用提示", HINT in (calls[0].get("initial_prompt") or ""), calls[0].get("initial_prompt"))
    check("第二次只用默认提示，不带应用名", calls[1].get("initial_prompt") == S.PROMPT, calls[1].get("initial_prompt"))
    check("第二次照旧中文、温度 0、不接上文",
          (calls[1].get("language"), calls[1].get("temperature"), calls[1].get("condition_on_previous_text")) == ("zh", 0.0, False),
          calls[1])

print("压缩比太高（复读的另一种判法）也重转")
r = run(HINT, {"text": "访阅访问访阅访问", "segments": [{"compression_ratio": 3.1}]}, GOOD, True)
check("压缩比判成复读后重转出正确的句子", r.get("text") == "打开计算器。" and len(calls) == 2, (r, len(calls)))

print("听写：请求不带 retry，复读 → 不重转，照旧 made_up（转错了会直接打进文档，比不打还糟）")
r = run("以下是一句普通话，用简体中文，带标点。", LOOP, GOOD)
check("报 made_up", r.get("error") == "made_up", r)
check("只转一次", len(calls) == 1, len(calls))
check("没有重转标记", "retried" not in r, r)

print("带应用提示但请求没带 retry（比如聊天卡插字）：服务不看提示文字猜，不重转")
r = run(HINT, LOOP, GOOD)
check("报 made_up、只转一次", r.get("error") == "made_up" and len(calls) == 1, (r, len(calls)))
r = run(HINT, LOOP, GOOD, False)
check("retry: false 也不重转", r.get("error") == "made_up" and len(calls) == 1, (r, len(calls)))

print("两次都复读 → 照旧 made_up，只多转一次")
r = run(HINT, LOOP, LOOP, True)
check("报 made_up", r.get("error") == "made_up", r)
check("只重转一次，不会一直转下去", len(calls) == 2, len(calls))
check("标明重转过", r.get("retried") == "no_hint", r)

print("没带提示时不重转（本来就是默认提示，再转一遍结果一样），带了 retry 也一样")
r = run("", LOOP, LOOP, True)
check("报 made_up", r.get("error") == "made_up", r)
check("只转一次", len(calls) == 1, len(calls))
check("没有重转标记", "retried" not in r, r)

print("带提示一次就转对 → 不多转，提示照旧带应用名（不影响平常的口令）")
r = run(HINT, {"text": "夏目，打开计算器。", "segments": []}, GOOD, True)
check("用带提示的结果", r.get("text") == "夏目，打开计算器。", r)
check("只转一次", len(calls) == 1, len(calls))
check("提示是「默认提示，应用提示」", calls and calls[0].get("initial_prompt") == "以下是普通话的句子，" + HINT,
      calls and calls[0].get("initial_prompt"))
check("没有重转标记", "retried" not in r, r)

print("整段没说话：不转")
S.speech_span, saved = (lambda x: None), S.speech_span
r = run(HINT, LOOP, GOOD, True)
S.speech_span = saved
check("报 no_speech、一次都不转", r.get("error") == "no_speech" and len(calls) == 0, (r, len(calls)))

print("made_up 判定（原有规则，钉住不变）")
check("「打开计算器Ｂ」连着复读算编的", S.made_up("打开计算器Ｂ" * 6))
check("「谢谢观看」算编的", S.made_up("谢谢观看。"))
check("正常口令不算", not S.made_up("夏目，打开计算器。"))
check("长一点的正常句子不算", not S.made_up("请打开电脑上的计算器。"))

print(f"\n{passed} 过，{failed} 没过")
sys.exit(1 if failed else 0)
