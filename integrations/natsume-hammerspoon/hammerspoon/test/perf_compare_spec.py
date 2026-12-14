"""core/perf_compare.py 的测试（#222）：读 perf.jsonl 的段，按（提交, 场景）分组，合并时从计数桶重算分位数；去敏、坏行、轮转的文件。
跑：python3 -I test/perf_compare_spec.py（test/run.sh 会自动找 *_spec.py）。只用标准库。"""
import atexit
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "core", "perf_compare.py")

passed, failed = 0, []

# 临时目录跑完都删掉（服务器磁盘紧）
_dirs = []
_mkdtemp = tempfile.mkdtemp


def _tracked_mkdtemp(*a, **k):
    d = _mkdtemp(*a, **k)
    _dirs.append(d)
    return d


tempfile.mkdtemp = _tracked_mkdtemp
atexit.register(lambda: [shutil.rmtree(d, ignore_errors=True) for d in _dirs])


def it(name):
    def deco(fn):
        global passed
        try:
            fn()
            passed += 1
            print("  ✓ " + name)
        except Exception as e:  # noqa: BLE001
            import traceback
            failed.append(name)
            print("  ✗ " + name + "\n      " + traceback.format_exc().replace("\n", "\n      ") + str(e))
        return fn
    return deco


def load():
    spec = importlib.util.spec_from_file_location("性能对照", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


try:
    M = load()
except Exception as e:  # noqa: BLE001
    M = None
    print("载不进来：%s" % e)


def need():
    if M is None:
        raise AssertionError("没有 core/perf_compare.py")
    return M


def buckets(values):
    """按脚本的上沿把一串毫秒数装桶（测试自己装，不借脚本的函数，免得一起错）。"""
    E = need().EDGES
    b = [0] * (len(E) + 1)
    for v in values:
        i = 0
        while i < len(E) and v > E[i]:
            i += 1
        b[i] += 1
    while b and b[-1] == 0:
        b.pop()
    return b


def hist(values):
    if not values:
        return {"n": 0, "sum": 0, "max": 0}
    return {"n": len(values), "sum": sum(values), "max": max(values), "b": buckets(values)}


def seg(t0, minutes=10, commit="11e17ba7", scene="日用", hists=None, counts=None, peaks=None, **extra):
    m = need()
    s = {"v": 1, "scheme": m.SCHEME, "edges": m.EDGES, "t0": t0, "t1": t0 + minutes * 60,
         "from": "x", "to": "y", "commit": commit, "scene": scene,
         "hist": {k: hist(v) for k, v in (hists or {}).items()},
         "counts": counts or {}, "peaks": peaks or {}}
    s.update(extra)
    return s


def write(dirpath, name, segs, tail=""):
    with open(os.path.join(dirpath, name), "w", encoding="utf-8") as f:
        for s in segs:
            f.write(json.dumps(s, ensure_ascii=False) + "\n")
        f.write(tail)


T0 = 1764460800

print("\n计数桶和分位数")


@it("分位数从桶算（最近秩）：取桶的上沿、不超过最大值；落在溢出桶报「超过上限」，不给具体数（PR #238 验收 3）")
def _():
    m = need()
    b = buckets([2.6] * 20 + [7000])
    assert m.quantile(b, 21, 7000, 0.5) == 3
    assert m.quantile(b, 21, 7000, 0.95) == 3
    b = buckets([45] * 9 + [20000])
    assert m.quantile(b, 10, 20000, 0.5) == 50
    assert m.quantile(b, 10, 20000, 0.95) == ">10000", m.quantile(b, 10, 20000, 0.95)
    assert m.quantile(buckets([41]), 1, 41, 0.95) == 41
    assert m.quantile([], 0, 0, 0.5) is None


@it("两段合并：P95 从桶重算——第一段 P95 40、第二段 2，合并后 2（不是取最大 40、也不是平均 21）")
def _():
    m = need()
    a = seg(T0, hists={"roam.foreground-window": [2] * 90 + [40] * 10})
    b = seg(T0 + 600, hists={"roam.foreground-window": [2] * 100})
    g = m.merge([m.check(a), m.check(b)])
    s = m.summarize(g)["hist"]["roam.foreground-window"]
    assert s["n"] == 200, s
    assert s["p95"] == 2, s
    assert s["max"] == 40, s
    # 单看各段：各自的 P95 和时间窗都在
    per = [m.summarize(m.merge([m.check(x)])) for x in (a, b)]
    assert per[0]["hist"]["roam.foreground-window"]["p95"] == 40
    assert per[1]["hist"]["roam.foreground-window"]["p95"] == 2


print("\n分组、对照、样本不足")


@it("按（提交, 场景）分组；时段、段数、合计分钟；第二组对第一组 P95 变慢标出来；样本少的写「样本不足以判定」")
def _():
    m = need()
    d = tempfile.mkdtemp()
    base = [seg(T0 + i * 600, hists={"roam.foreground-window": [2] * 50, "roam.window-enumeration": [30] * 40, "roam.round": [3] * 50},
                counts={"roam.effective-rounds": 50, "roam.foreground-queries": 50, "roam.enumeration-queries": 40}, peaks={"roam.foreground-queries-per-round": 1, "roam.queries-per-round": 2})
            for i in range(3)]
    cand = [seg(T0 + 7200 + i * 600, commit="abcdef12", hists={"roam.foreground-window": [10] * 50, "roam.window-enumeration": [30] * 5,
                                                                "launcher.show": [20]},
                counts={"roam.effective-rounds": 50, "roam.foreground-queries": 60, "roam.repeated-foreground-rounds": 4, "roam.deferred": 2},
                peaks={"roam.foreground-queries-per-round": 3})
            for i in range(2)]
    write(d, "perf.jsonl", base + cand)
    rep = m.report([d])
    gs = rep["groups"]
    assert [g["commit"] for g in gs] == ["11e17ba7", "abcdef12"], gs
    assert gs[0]["segments"] == 3 and gs[0]["minutes"] == 30
    assert gs[1]["segments"] == 2 and gs[1]["minutes"] == 20
    assert gs[0]["hist"]["roam.foreground-window"]["n"] == 150
    assert gs[0]["derived"]["每轮前台查询"] == 1.0
    text = json.dumps(rep, ensure_ascii=False)
    assert "变慢" in text and "roam.foreground-window" in text, text
    assert "样本不足以判定" in text, "B 的窗口枚举只有 10 个、呼出只有 2 个"
    assert "重复前台轮" in text
    md = m.render(rep)
    for w in ("11e17ba7", "abcdef12", "roam.foreground-window", "样本不足以判定", "P95"):
        assert w in md, w


@it("--segments：各段单独列出，带各自的时间窗")
def _():
    m = need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl", [seg(T0, hists={"roam.foreground-window": [2] * 10}), seg(T0 + 600, hists={"roam.foreground-window": [40] * 10})])
    rep = m.report([d], segments=True)
    rows = rep["segments"]
    assert len(rows) == 2
    assert rows[0]["t0"] == T0 and rows[1]["t0"] == T0 + 600
    assert rows[0]["hist"]["roam.foreground-window"]["p95"] == 2 and rows[1]["hist"]["roam.foreground-window"]["p95"] == 40
    assert "各段" in m.render(rep)


print("\n去敏、坏行、轮转")


@it("去敏：不认的场景、提交、类别、字段一律不回显（场景记「其他」）；输出里没有路径")
def _():
    m = need()
    d = tempfile.mkdtemp()
    bad = seg(T0, scene="张三的工作", commit="Safari 窗口", hists={"roam.foreground-window": [2] * 5},
              title="秘密窗口标题", app="com.secret.Example")
    bad["hist"]["微信 聊天"] = {"n": 1, "sum": 1, "max": 1, "b": [1]}
    bad["counts"]["pid 4242"] = 1
    write(d, "perf.jsonl", [bad])
    rep = m.report([d])
    out = json.dumps(rep, ensure_ascii=False) + m.render(rep)
    for w in ("张三", "Safari", "秘密", "com.secret", "微信", "4242", d):
        assert w not in out, w
    assert rep["groups"][0]["scene"] == "其他"
    assert rep["groups"][0]["commit"] == "其他"


@it("坏行、写了一半的最后一行、格式不认识的段：跳过并计数，不出错；目录里的 .1 .2 轮转文件一起读")
def _():
    m = need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl.2", [seg(T0, hists={"roam.foreground-window": [2] * 5})])
    write(d, "perf.jsonl.1", [seg(T0 + 600, hists={"roam.foreground-window": [2] * 5})], tail="不是 JSON\n")
    odd = seg(T0 + 1200, hists={"roam.foreground-window": [2]})
    odd["edges"] = [1, 2, 3]
    wrong = seg(T0 + 1800, hists={"roam.foreground-window": [2] * 3})
    wrong["hist"]["roam.foreground-window"]["n"] = 99                 # 桶加起来对不上 n
    write(d, "perf.jsonl", [seg(T0 + 2400, hists={"roam.foreground-window": [2] * 5}), odd, wrong], tail='{"v":1,"sch')
    rep = m.report([d])
    r = rep["read"]
    assert r["files"] == 3, r
    assert r["segments"] == 3, r
    assert r["bad"] == 2, r                                  # 不是 JSON、写了一半
    assert r["unknown"] == 2, r                              # 桶的上沿不一样、桶和 n 对不上
    assert rep["groups"][0]["hist"]["roam.foreground-window"]["n"] == 15


@it("--since / --scene 过滤；没读到段时退出码 1、说一句")
def _():
    m = need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl", [seg(T0, hists={"roam.foreground-window": [2]}), seg(T0 + 600, scene="暂停前台", hists={"roam.foreground-window": [3]})])
    rep = m.report([d], scene="暂停前台")
    assert [g["scene"] for g in rep["groups"]] == ["暂停前台"]
    rep = m.report([d], since=T0 + 300)
    assert len(rep["groups"]) == 1
    e = tempfile.mkdtemp()
    p = subprocess.run([sys.executable, "-I", SCRIPT, e], capture_output=True, text=True)
    assert p.returncode == 1, p
    assert e not in p.stdout + p.stderr


@it("命令行：python3 -I 跑得起来，退出码 0，Markdown 和 --json 都不回显路径")
def _():
    need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl", [seg(T0, hists={"roam.foreground-window": [2] * 40})])
    p = subprocess.run([sys.executable, "-I", SCRIPT, d], capture_output=True, text=True)
    assert p.returncode == 0, p.stderr
    assert "roam.foreground-window" in p.stdout
    assert d not in p.stdout + p.stderr
    p = subprocess.run([sys.executable, "-I", SCRIPT, "--json", os.path.join(d, "perf.jsonl")], capture_output=True, text=True)
    assert p.returncode == 0, p.stderr
    assert json.loads(p.stdout)["groups"][0]["hist"]["roam.foreground-window"]["n"] == 40
    assert d not in p.stdout


@it("醒着的时间：每小时次数按 awake 算（合盖睡过去的不算），合计和醒着分开列；没有 awake 的老段按时间窗")
def _():
    m = need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl", [seg(T0, minutes=60, awake=1800, hists={"roam.foreground-window": [2] * 40}, counts={"roam.deferred": 3}),
                            seg(T0 + 3600, minutes=30, hists={"roam.foreground-window": [2] * 40})])
    g = m.report([d])["groups"][0]
    assert g["minutes"] == 90, g
    assert g["awake_minutes"] == 60, g
    assert g["derived"]["延期每小时"] == 3, g
    assert "醒着" in m.render(m.report([d]))


@it("--min-n 0：一组有样本、另一组 0 个，不出错，写「样本不足以判定」")
def _():
    m = need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl", [seg(T0, hists={"launcher.show": [20] * 3}), seg(T0 + 600, commit="abcdef12", hists={"roam.round": [3]})])
    rep = m.report([d], min_n=0)
    rows = {r["cat"]: r["verdict"] for r in rep["compare"][0]["rows"]}
    assert rows["launcher.show"] == "样本不足以判定", rows
    m.render(rep)


@it("溢出桶不误报变慢：基线 100 个 11 秒，候选 99 个 11 秒加 1 个 30 秒，判「超过上限」不判变慢；Markdown 写「超过上限（>10000 ms）」")
def _():
    m = need()
    d = tempfile.mkdtemp()
    write(d, "perf.jsonl", [seg(T0, hists={"roam.round": [11000] * 100}),
                            seg(T0 + 600, commit="abcdef12", hists={"roam.round": [11000] * 99 + [30000]})])
    rep = m.report([d], min_n=10)
    g = rep["groups"][1]["hist"]["roam.round"]
    assert g["p95"] == ">10000", g
    row = [r for r in rep["compare"][0]["rows"] if r["cat"] == "roam.round"][0]
    assert row["verdict"] != "变慢", row
    assert "超过上限" in row["verdict"], row
    md = m.render(rep)
    assert "超过上限（>10000 ms）" in md, md


@it("多台合并：同一时间窗、其余都一样、机器不同的两段都算（不去重）；同一台的才去重；机器标识不认得写「其他」（PR #238 验收 2）")
def _():
    m = need()
    d = tempfile.mkdtemp()
    a = seg(T0, hists={"roam.foreground-window": [2] * 103}, host="1a2b3c4d")
    b = seg(T0, hists={"roam.foreground-window": [2] * 103}, host="5e6f7a8b")
    write(d, "perf.jsonl", [a, b, dict(a)])                 # a 拷了两份
    g = m.report([d])["groups"][0]
    assert g["hist"]["roam.foreground-window"]["n"] == 206, g["hist"]["roam.foreground-window"]
    assert g["hosts"] == 2, g
    e = tempfile.mkdtemp()
    write(e, "perf.jsonl", [seg(T0, hists={"roam.foreground-window": [2]}, host="张三的Mac")])
    rep = m.report([e])
    out = json.dumps(rep, ensure_ascii=False) + m.render(rep)
    assert "张三" not in out


@it("旧探针和新探针读成同一组，新名优先")
def _():
    m = need()
    old = "漫游 前台窗口"  # rename:keep-legacy
    s = seg(T0, hists={old: [2, 3]}, counts={"漫游 延期": 4})  # rename:keep-legacy
    assert m.check(s)["hist"]["roam.foreground-window"]["n"] == 2
    assert m.check(s)["counts"]["roam.deferred"] == 4
    s["hist"]["roam.foreground-window"] = s["hist"][old].copy()
    s["hist"][old]["n"] = -1
    assert m.check(s)["hist"]["roam.foreground-window"]["n"] == 2


print("\n%d 过，%d 失败" % (passed, len(failed)))
sys.exit(1 if failed else 0)
