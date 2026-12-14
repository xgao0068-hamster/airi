"""local_live.py 的测试（#218）：边听边认（engine = whisper）把配置里的 retry 原样带给 asr_server.py。
asr.lua 只在口令那条路（叫夏目以后的命令）给 local_live 的配置带 retry: true；没带（或不是 true）就不往服务的请求里写。
服务器上没有 numpy（test/run.sh 的 *_spec.py 只用标准库）：换成假的；不连真服务：urllib.request.urlopen 换成假的，记下请求体。
跑：python3 -I local_live_spec.py。"""
import json
import os
import sys
import tempfile
import types
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)


class _A:
    """np.clip(x, -1, 1) * 32767 → .astype(np.int16) → .tobytes() 这一串用到的"""

    def __mul__(self, _):
        return self

    def astype(self, _):
        return self

    def tobytes(self):
        return b"\0\0" * 160


fake_np = types.ModuleType("numpy")
fake_np.clip = lambda x, lo, hi: _A()
fake_np.int16 = "int16"
fake_np.float32 = "float32"
sys.modules["numpy"] = fake_np

import local_live as LL  # noqa: E402

sent = []


class _Resp:
    def read(self):
        return json.dumps({"text": "打开计算器。"}).encode("utf-8")


def fake_urlopen(req, timeout=None):
    sent.append(json.loads(req.data.decode("utf-8")))
    return _Resp()


urllib.request.urlopen = fake_urlopen

passed, failed = 0, 0


def check(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
        print("  ✓ " + name)
    else:
        failed += 1
        print("  ✗ " + name + ("：" + str(detail) if detail else ""))


tmp = tempfile.mkdtemp()
HINT = "开头常叫她的名字「夏目」，会提到这些应用：计算器。"


def once(cfg):
    sent.clear()
    run = LL.make_engine(dict({"engine": "whisper", "port": 47800}, **cfg), os.path.join(tmp, "录音.wav"))
    text = run([0.0] * 160, True)
    check("正好发出一个识别请求", len(sent) == 1, len(sent))   # 没发请求时下面「没有 retry」不能空过
    return text, (sent[0] if sent else {})


print("口令（配置带 retry: true）→ 请求里带 retry: true")
text, body = once({"hint": HINT, "retry": True})
check("请求带 retry: true", body.get("retry") is True, body)
check("提示照旧带上", body.get("hint") == HINT, body)
check("识别结果照旧交回", text == "打开计算器。", text)

print("没带 retry（听写、聊天卡插字不会走到这里，但也不该默认重转）→ 请求里没有 retry")
text, body = once({"hint": HINT})
check("请求没有 retry", "retry" not in body, body)
check("提示照旧带上", body.get("hint") == HINT, body)

print("retry 不是 true（比如字符串）→ 不带")
text, body = once({"hint": HINT, "retry": "true"})
check("请求没有 retry", "retry" not in body, body)

print(f"\n{passed} 过，{failed} 没过")
sys.exit(1 if failed else 0)
