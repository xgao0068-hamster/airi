"""性能对照（#222）：读 core/perf.lua 写的性能段（~/Library/Logs/zhimo-core/perf.jsonl 和轮转出来的 .1 .2 .3），
按（运行提交, 场景）分组，生成一份去敏的对照：样本量、时段、各类别 P50 / P95 / 最大值、漫游单轮查询次数、异常和「样本不足以判定」。

用法（只用标准库，python3 -I 能跑；Python 3.9 起）：
  python3 -I core/perf_compare.py                         读本机的 ~/Library/Logs/zhimo-core（Markdown 打到命令行，可以直接贴进 issue）
  python3 -I core/perf_compare.py 目录或文件 …             读别处拷来的（目录里找 perf.jsonl*；可以给多台的）
  python3 -I core/perf_compare.py --since "2026-11-30 09:00" --until "2026-11-30 12:00"
  python3 -I core/perf_compare.py --scene 暂停前台          只看这个场景（日用 / 双屏 / 冷重载 / 暂停前台）
  python3 -I core/perf_compare.py --commit 11e17ba7        只看这个提交
  python3 -I core/perf_compare.py --host 1a2b3c4d          只看这台（机器标识：电脑名的 8 位散列，hs -c 'return require("core.perf").host'）
  python3 -I core/perf_compare.py --base 2                 拿第 2 组当基线（默认第 1 组，按时间先后）
  python3 -I core/perf_compare.py --segments               另外逐段列出（各段 P95 带各自的时间窗）
  python3 -I core/perf_compare.py --min-n 30               一个类别少于这么多样本就写「样本不足以判定」（默认 30）
  python3 -I core/perf_compare.py --json                   输出 JSON（给别的脚本）
退出码：0 有结果；1 没读到段；2 参数不对。

读之前先在 Mac 上把这一段写掉（不然最后不到 10 分钟的还在内存里）：hs -c 'return require("core.perf").flushNow()'

时长：「合计」是各段时间窗（墙上时间）加起来，「醒着」按单调时钟（合盖睡眠不算）；每小时的次数按醒着算。
同一提交、同一场景的几次记录会并成一组，要分开就用 --since / --until。

分位数：每段带计数桶（上沿见 EDGES），合并几段时把桶加起来再按最近秩取（第 ⌈q·n⌉ 个样本所在桶的上沿，不超过最大值），
不是把各段的 P95 取最大或平均。所以 P95 是「不超过这个桶的上沿」，精度是相邻上沿之差（约 1.25–1.5 倍）。
落在最后一个上沿（10000 ms）之外的溢出桶时只写「超过上限（>10000 ms）」，不给具体数，对照也判「无法比较」。

几台的记录可以放在一起读：每段带机器标识，同一时间窗的两台各算各的；完全一样的段（同一台拷了两份）只算一次。

去敏：只回显白名单里的类别、场景，十六进制的提交号和数字；别的字段不看，不认的场景、提交写「其他」；不打印文件路径。
"""
import argparse
import datetime
import glob
import json
import math
import os
import re
import sys

SCHEME = "ms-v1"
EDGES = [0.5, 1, 1.5, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50, 60, 80, 100, 120, 150, 200, 250, 300, 400,
         500, 600, 800, 1000, 1500, 2000, 3000, 5000, 7500, 10000]
HIST = ["roam.foreground-window", "roam.window-enumeration", "roam.round", "launcher.show", "launcher.main-thread-delay", "launcher.slow-callback", "slowCallback"]
COUNTS = ["roam.effective-rounds", "roam.foreground-queries", "roam.enumeration-queries", "roam.repeated-foreground-rounds", "roam.slow-rounds", "roam.deferred", "launcher.stalls"]
PEAKS = ["roam.foreground-queries-per-round", "roam.enumerations-per-round", "roam.queries-per-round"]
LEGACY_METRICS = {
    "launcher.main-thread-delay": "启动器 主线程延迟",  # rename:keep-legacy
    "launcher.show": "启动器 呼出",  # rename:keep-legacy
    "launcher.slow-callback": "启动器 慢回调",  # rename:keep-legacy
    "launcher.stalls": "启动器 卡顿",  # rename:keep-legacy
    "roam.deferred": "漫游 延期",  # rename:keep-legacy
    "roam.effective-rounds": "漫游 有效轮",  # rename:keep-legacy
    "roam.enumeration-queries": "漫游 枚举查询",  # rename:keep-legacy
    "roam.enumerations-per-round": "漫游 单轮枚举",  # rename:keep-legacy
    "roam.foreground-queries": "漫游 前台查询",  # rename:keep-legacy
    "roam.foreground-queries-per-round": "漫游 单轮前台查询",  # rename:keep-legacy
    "roam.foreground-window": "漫游 前台窗口",  # rename:keep-legacy
    "roam.queries-per-round": "漫游 单轮查询",  # rename:keep-legacy
    "roam.repeated-foreground-rounds": "漫游 重复前台轮",  # rename:keep-legacy
    "roam.round": "漫游 一轮",  # rename:keep-legacy
    "roam.slow-rounds": "漫游 慢轮",  # rename:keep-legacy
    "roam.window-enumeration": "漫游 窗口枚举",  # rename:keep-legacy
    "slowCallback": "慢回调",  # rename:keep-legacy
}
SCENES = ["日用", "双屏", "冷重载", "暂停前台"]
COMMIT_RE = re.compile(r"^[0-9a-f]{7,40}$")

SLOWER, MIN_DIFF = 1.5, 2       # P95 比基线大 1.5 倍以上、且至少多 2 毫秒才算变慢（反过来算变快）


def default_dir():
    return os.path.join(os.path.expanduser("~"), "Library", "Logs", "zhimo-core")


def r1(x):
    v = round(x * 10) / 10
    return int(v) if v == int(v) else v


OVER = ">%g" % EDGES[-1]          # 落在溢出桶：只知道超过上限，不给具体数（拿最大值充数会误报变慢，PR #238 验收 3）
HOST_RE = re.compile(r"^[0-9a-f]{8}$")


def quantile(b, n, mx, q):
    """最近秩：第 ⌈q·n⌉ 个样本所在桶的上沿，不超过最大值；落在溢出桶返回 OVER（">10000"）。"""
    if n <= 0:
        return None
    rank, cum = max(1, math.ceil(q * n)), 0
    for i, c in enumerate(b[:len(EDGES)]):
        cum += c
        if cum >= rank:
            return r1(min(EDGES[i], mx))
    return OVER


def _num(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool) and x == x and abs(x) < 1e15


def check(s):
    """一段：认得就返回去敏后的 dict（只留白名单里的东西），不认得返回 None。"""
    if not isinstance(s, dict) or s.get("v") != 1 or s.get("scheme") != SCHEME or s.get("edges") != EDGES:
        return None
    t0, t1 = s.get("t0"), s.get("t1")
    if not (_num(t0) and _num(t1)) or t1 < t0:
        return None
    commit = s.get("commit")
    commit = commit if commit == "unknown" or (isinstance(commit, str) and COMMIT_RE.match(commit)) else "其他"
    scene = s.get("scene")
    scene = scene if scene in SCENES else "其他"
    host = s.get("host", "unknown")          # 机器标识（电脑名的 8 位散列）；老的段没有
    host = host if host == "unknown" or (isinstance(host, str) and HOST_RE.match(host)) else "其他"
    awake = s.get("awake")
    awake = min(int(awake), int(t1 - t0)) if _num(awake) and awake >= 0 else int(t1 - t0)   # 老的段没有：按墙上时间
    out = {"t0": int(t0), "t1": int(t1), "awake": awake, "host": host, "commit": commit, "scene": scene, "boot": s.get("boot") is True,
           "hist": {}, "counts": {}, "peaks": {}}
    hist = s.get("hist") if isinstance(s.get("hist"), dict) else {}
    for cat in HIST:
        h = hist.get(cat, hist.get(LEGACY_METRICS[cat]))
        if h is None:
            continue
        if not isinstance(h, dict):
            return None
        n, mx, total = h.get("n"), h.get("max", 0), h.get("sum", 0)
        b = h.get("b", [])
        if isinstance(b, dict):            # 空表编成了 {}
            b = [] if not b else None
        if not (isinstance(n, int) and n >= 0 and _num(mx) and _num(total) and isinstance(b, list)
                and len(b) <= len(EDGES) + 1 and all(isinstance(c, int) and c >= 0 for c in b) and sum(b) == n):
            return None
        out["hist"][cat] = {"n": n, "sum": total, "max": mx, "b": b + [0] * (len(EDGES) + 1 - len(b))}
    for key, names in (("counts", COUNTS), ("peaks", PEAKS)):
        d = s.get(key) if isinstance(s.get(key), dict) else {}
        for cat in names:
            v = d.get(cat, d.get(LEGACY_METRICS[cat]))
            if _num(v):
                out[key][cat] = v
    return out


def read(paths):
    """读文件和目录（目录里找 perf.jsonl*）。返回 段的列表, 统计。"""
    files, seen = [], set()
    for p in paths:
        cand = sorted(glob.glob(os.path.join(p, "perf.jsonl*"))) if os.path.isdir(p) else [p]
        for f in cand:
            real = os.path.realpath(f)
            if os.path.isfile(real) and real not in seen:
                seen.add(real)
                files.append(real)
    segs, bad, unknown = [], 0, 0
    for f in files:
        with open(f, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    raw = json.loads(line)
                except ValueError:
                    bad += 1
                    continue
                s = check(raw)
                if s is None:
                    unknown += 1
                else:
                    segs.append(s)
    segs.sort(key=lambda s: (s["t0"], s["t1"]))
    # 同一段读到两次（拷了两份）只算一次。键里带机器标识：两台同一时间窗、数字碰巧一样的段都要算（PR #238 验收 2）
    uniq, keys = [], set()
    for s in segs:
        k = json.dumps(s, sort_keys=True, ensure_ascii=False)
        if k not in keys:
            keys.add(k)
            uniq.append(s)
    return uniq, {"files": len(files), "segments": len(uniq), "bad": bad, "unknown": unknown}


def merge(segs):
    g = {"segs": len(segs), "t0": min(s["t0"] for s in segs), "t1": max(s["t1"] for s in segs),
         "seconds": sum(s["t1"] - s["t0"] for s in segs), "awake": sum(s["awake"] for s in segs),
         "hosts": len(set(s["host"] for s in segs)), "boots": sum(1 for s in segs if s["boot"]),
         "hist": {}, "counts": {c: 0 for c in COUNTS}, "peaks": {c: 0 for c in PEAKS}}
    for s in segs:
        for cat, h in s["hist"].items():
            m = g["hist"].setdefault(cat, {"n": 0, "sum": 0, "max": 0, "b": [0] * (len(EDGES) + 1)})
            m["n"] += h["n"]
            m["sum"] += h["sum"]
            m["max"] = max(m["max"], h["max"])
            m["b"] = [x + y for x, y in zip(m["b"], h["b"])]
        for cat, v in s["counts"].items():
            g["counts"][cat] += v
        for cat, v in s["peaks"].items():
            g["peaks"][cat] = max(g["peaks"][cat], v)
    return g


def summarize(g, min_n=30):
    out = {"segments": g["segs"], "t0": g["t0"], "t1": g["t1"], "minutes": r1(g["seconds"] / 60),
           "awake_minutes": r1(g["awake"] / 60), "hosts": g["hosts"], "boots": g["boots"],
           "hist": {}, "counts": dict(g["counts"]), "peaks": dict(g["peaks"]), "derived": {}, "notes": []}
    for cat in HIST:
        h = g["hist"].get(cat, {"n": 0, "sum": 0, "max": 0, "b": []})
        n = h["n"]
        out["hist"][cat] = {"n": n, "p50": quantile(h["b"], n, h["max"], 0.5), "p95": quantile(h["b"], n, h["max"], 0.95),
                            "max": r1(h["max"]) if n else None, "mean": r1(h["sum"] / n) if n else None}
    c, hours = g["counts"], g["awake"] / 3600         # 每小时按醒着的时间算（合盖睡过去的不算）
    rounds = c["roam.effective-rounds"]
    if rounds:
        out["derived"]["每轮前台查询"] = r1(c["roam.foreground-queries"] / rounds)
        out["derived"]["每轮窗口枚举"] = r1(c["roam.enumeration-queries"] / rounds)
    if hours > 0:
        out["derived"]["延期每小时"] = r1(c["roam.deferred"] / hours)
        out["derived"]["慢轮每小时"] = r1(c["roam.slow-rounds"] / hours)
        out["derived"]["启动器卡顿每小时"] = r1(c["launcher.stalls"] / hours)
    notes = out["notes"]
    if c["roam.repeated-foreground-rounds"] > 0 or g["peaks"]["roam.foreground-queries-per-round"] > 1:
        notes.append("异常：漫游重复前台轮 %d 轮、单轮前台查询最多 %d 次（#169 PR-2 之后应为 0 轮、最多 1 次）"
                     % (c["roam.repeated-foreground-rounds"], g["peaks"]["roam.foreground-queries-per-round"]))
    fw = out["hist"]["roam.foreground-window"]
    if fw["n"] and fw["max"] >= 200:
        notes.append("异常：漫游前台窗口单次最长 %s ms（≥200 会延期那个应用）" % fw["max"])
    if c["roam.slow-rounds"]:
        notes.append("异常：漫游一轮超过 300 ms 的 %d 轮" % c["roam.slow-rounds"])
    if c["roam.deferred"]:
        notes.append("延期：前台应用被延期 %d 次" % c["roam.deferred"])
    if out["hist"]["slowCallback"]["n"]:
        notes.append("异常：300 ms 以上的回调 %d 次，最长 %s ms（插件和位置看 core.log 的 core.slow）"
                     % (out["hist"]["slowCallback"]["n"], out["hist"]["slowCallback"]["max"]))
    if c["launcher.stalls"]:
        notes.append("异常：启动器卡顿检测 %d 次超过 300 ms" % c["launcher.stalls"])
    if g["awake"] < 1800:
        notes.append("醒着 %s 分钟，不到 30 分钟（短时对照可以，当基线不够）" % out["awake_minutes"])
    if rounds < min_n:
        notes.append("样本不足以判定：漫游有效轮 %d（少于 %d）" % (rounds, min_n))
    thin = [cat for cat in ("roam.foreground-window", "roam.window-enumeration", "roam.round", "launcher.show")
            if out["hist"][cat]["n"] < min_n]
    if thin:
        notes.append("样本不足以判定：" + "、".join("%s（%d）" % (cat, out["hist"][cat]["n"]) for cat in thin))
    return out


def compare(base, cand, min_n=30):
    """候选组对基线组：P95 变慢 / 变快，样本不够的写「样本不足以判定」。"""
    rows = []
    for cat in HIST:
        a, b = base["hist"][cat], cand["hist"][cat]
        if a["n"] == 0 and b["n"] == 0:
            continue
        row = {"cat": cat, "base_p95": a["p95"], "cand_p95": b["p95"], "base_n": a["n"], "cand_n": b["n"]}
        if a["n"] == 0 or b["n"] == 0 or a["n"] < min_n or b["n"] < min_n:
            row["verdict"] = "样本不足以判定"
        elif isinstance(a["p95"], str) or isinstance(b["p95"], str):
            row["verdict"] = "超过上限（%s ms），无法比较" % OVER
        elif b["p95"] > a["p95"] * SLOWER and b["p95"] - a["p95"] >= MIN_DIFF:
            row["verdict"] = "变慢"
        elif a["p95"] > b["p95"] * SLOWER and a["p95"] - b["p95"] >= MIN_DIFF:
            row["verdict"] = "变快"
        else:
            row["verdict"] = "持平"
        rows.append(row)
    return rows


def report(paths, since=None, until=None, scene=None, commit=None, base=1, segments=False, min_n=30, host=None):
    segs, stat = read(paths)
    segs = [s for s in segs if (since is None or s["t0"] >= since) and (until is None or s["t1"] <= until)
            and (scene is None or s["scene"] == scene) and (commit is None or s["commit"].startswith(commit))
            and (host is None or s["host"] == host)]
    stat["used"] = len(segs)
    groups, order = {}, []
    for s in segs:
        k = (s["commit"], s["scene"])
        if k not in groups:
            groups[k] = []
            order.append(k)
        groups[k].append(s)
    out = {"read": stat, "groups": [], "compare": [], "min_n": min_n}
    for i, k in enumerate(order):
        g = summarize(merge(groups[k]), min_n)
        g["name"] = chr(ord("A") + i) if i < 26 else str(i + 1)
        g["commit"], g["scene"] = k
        out["groups"].append(g)
    if len(out["groups"]) > 1 and 1 <= base <= len(out["groups"]):
        b = out["groups"][base - 1]
        for g in out["groups"]:
            if g is not b:
                out["compare"].append({"base": b["name"], "cand": g["name"], "rows": compare(b, g, min_n)})
    if segments:
        out["segments"] = []
        for s in segs:
            one = summarize(merge([s]), min_n)
            out["segments"].append({"t0": s["t0"], "t1": s["t1"], "commit": s["commit"], "scene": s["scene"], "boot": s["boot"],
                                    "hist": one["hist"], "counts": one["counts"], "peaks": one["peaks"]})
    return out


def _t(ts, fmt="%m-%d %H:%M"):
    return datetime.datetime.fromtimestamp(ts).strftime(fmt)


def _v(x):
    if isinstance(x, str) and x.startswith(">"):
        return "超过上限（%s ms）" % x
    return "–" if x is None else str(x)


def render(rep):
    r, L = rep["read"], []
    L.append("## 性能对照（去敏：只有类别、数字、场景和提交）")
    L.append("")
    L.append("读了 %d 个文件、%d 段（用了 %d 段；坏行 %d、格式不认识 %d）。P50 / P95 从计数桶算，是「不超过这个桶的上沿」；样本少于 %d 写「样本不足以判定」。"
             % (r["files"], r["segments"], r.get("used", r["segments"]), r["bad"], r["unknown"], rep["min_n"]))
    gs = rep["groups"]
    if not gs:
        L.append("")
        L.append("没有可用的段。")
        return "\n".join(L) + "\n"
    L += ["", "### 记录", "", "| 组 | 提交 | 场景 | 机器数 | 段数 | 时段 | 合计（醒着） | 含载入 |", "|---|---|---|---|---|---|---|---|"]
    for g in gs:
        L.append("| %s | %s | %s | %d | %d | %s – %s | %s 分钟（%s） | %d |" % (g["name"], g["commit"], g["scene"], g["hosts"],
                 g["segments"], _t(g["t0"]), _t(g["t1"]), g["minutes"], g["awake_minutes"], g["boots"]))
    head = "| 类别 | " + " | ".join("%s 样本 | %s P50 | %s P95 | %s 最大" % ((g["name"],) * 4) for g in gs) + " |"
    L += ["", "### 耗时（毫秒）", "", head, "|---|" + "---|" * (4 * len(gs))]
    for cat in HIST:
        if all(g["hist"][cat]["n"] == 0 for g in gs):
            continue
        cells = []
        for g in gs:
            h = g["hist"][cat]
            cells += [str(h["n"]), _v(h["p50"]), _v(h["p95"]), _v(h["max"])]
        L.append("| %s | %s |" % (cat, " | ".join(cells)))
    L += ["", "### 漫游单轮查询、延期、卡顿", "", "| 项 | " + " | ".join(g["name"] for g in gs) + " |", "|---|" + "---|" * len(gs)]
    for cat in COUNTS:
        L.append("| %s | %s |" % (cat, " | ".join(str(g["counts"][cat]) for g in gs)))
    for cat in PEAKS:
        L.append("| %s（最多）| %s |" % (cat, " | ".join(str(g["peaks"][cat]) for g in gs)))
    for key in ("每轮前台查询", "每轮窗口枚举", "延期每小时", "慢轮每小时", "启动器卡顿每小时"):
        L.append("| %s | %s |" % (key, " | ".join(_v(g["derived"].get(key)) for g in gs)))
    if rep["compare"]:
        L += ["", "### 对照（P95，候选对基线）", ""]
        for c in rep["compare"]:
            L.append("%s 对 %s：" % (c["cand"], c["base"]))
            L.append("")
            L += ["| 类别 | 基线 P95（样本） | 候选 P95（样本） | 判定 |", "|---|---|---|---|"]
            for row in c["rows"]:
                L.append("| %s | %s（%d） | %s（%d） | %s |" % (row["cat"], _v(row["base_p95"]), row["base_n"],
                         _v(row["cand_p95"]), row["cand_n"], row["verdict"]))
            L.append("")
    L += ["", "### 异常和要补测的", ""]
    any_note = False
    for g in gs:
        for n in g["notes"]:
            L.append("- %s：%s" % (g["name"], n))
            any_note = True
    if not any_note:
        L.append("- 没有")
    if "segments" in rep:
        L += ["", "### 各段（各自的时间窗）", "",
              "| 时间窗 | 提交 | 场景 | 前台窗口 样本/P95 | 窗口枚举 样本/P95 | 一轮 P95 | 呼出 样本/P95 | 有效轮 | 延期 |",
              "|---|---|---|---|---|---|---|---|---|"]
        for s in rep["segments"]:
            h = s["hist"]
            L.append("| %s – %s%s | %s | %s | %d / %s | %d / %s | %s | %d / %s | %d | %d |" % (
                _t(s["t0"]), _t(s["t1"], "%H:%M"), "（载入）" if s["boot"] else "", s["commit"], s["scene"],
                h["roam.foreground-window"]["n"], _v(h["roam.foreground-window"]["p95"]), h["roam.window-enumeration"]["n"], _v(h["roam.window-enumeration"]["p95"]),
                _v(h["roam.round"]["p95"]), h["launcher.show"]["n"], _v(h["launcher.show"]["p95"]),
                s["counts"]["roam.effective-rounds"], s["counts"]["roam.deferred"]))
    return "\n".join(L) + "\n"


def _when(text):
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            return int(datetime.datetime.strptime(text, fmt).timestamp())
        except ValueError:
            pass
    raise argparse.ArgumentTypeError("时间写成 2026-11-30 或 2026-11-30 09:00")


def main(argv=None):
    ap = argparse.ArgumentParser(description="性能对照：读 perf.jsonl，按（提交, 场景）分组，生成去敏的对照")
    ap.add_argument("paths", nargs="*", help="目录（找 perf.jsonl*）或文件；不给就读 ~/Library/Logs/zhimo-core")
    ap.add_argument("--since", type=_when)
    ap.add_argument("--until", type=_when)
    ap.add_argument("--scene", choices=SCENES)
    ap.add_argument("--commit", type=lambda s: s if re.match(r"^([0-9a-f]{4,40}|unknown)$", s) else
                    (_ for _ in ()).throw(argparse.ArgumentTypeError("提交号写十六进制")))
    ap.add_argument("--host", type=lambda s: s if HOST_RE.match(s) or s == "unknown" else
                    (_ for _ in ()).throw(argparse.ArgumentTypeError("机器标识是 8 位十六进制（status() 里的 host）")))
    ap.add_argument("--base", type=int, default=1)
    ap.add_argument("--segments", action="store_true")
    ap.add_argument("--min-n", type=int, default=30)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    rep = report(a.paths or [default_dir()], a.since, a.until, a.scene, a.commit, a.base, a.segments, a.min_n, a.host)
    if not rep["groups"]:
        print("没有读到性能段（读了 %d 个文件）。先在 Mac 上 hs -c 'return require(\"core.perf\").flushNow()'。" % rep["read"]["files"])
        return 1
    if a.json:
        print(json.dumps(rep, ensure_ascii=False, indent=1))
    else:
        sys.stdout.write(render(rep))
    return 0


if __name__ == "__main__":
    sys.exit(main())
