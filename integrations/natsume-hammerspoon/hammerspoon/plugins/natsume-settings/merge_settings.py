#!/usr/bin/env python3
# 夏目共享偏好的 git 合并驱动（#145）：prefs 分支上的 settings.json、voice-vocabulary.json、context-menu.json 按项三方合并。
# 只由 update.sh 用 -c merge.zhimo-prefs.driver=… 注入（prefs 分支的 .gitattributes 写 merge=zhimo-prefs）；别处没定义这个驱动时 git 照旧按行合并。
# update.sh 第一次迁移时也直接调它，把代码树里旧位置的文件合进 prefs（%P 给文件名）。
#   用法：python3 -I merge_settings.py %O %A %B %P     结果写回 %A；有没解决的冲突时退出码 1
# 规则：对象逐键递归；数组、数字、字符串整体比较；两边改成一样的不算冲突；一边删、一边改算冲突。
# 环境变量：
#   ZHIMO_PREFS_REPORT  冲突逐行追加到这个文件：路径 \t 键路径 \t 这台的值 \t GitHub 上的值（值是一行 JSON，删掉的写 null）
#   ZHIMO_PREFS_PREFER  ours / theirs：冲突的项一律用这台的 / GitHub 上的，退出码 0；冲突照样写进报告
#                       （update.sh 拿报告和用户看过的那批比，不一样就不落盘，#145 Mac 验收）
# 输出先试 git merge-file 的按行结果：干净、且读出来和按键合并的一样，就用它（手写的排版不变）；否则按文件的格式重排。
# 要兼容 macOS 自带的 python3（3.9），只用标准库。
import json
import os
import subprocess
import sys

MISSING = object()


def load(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    if not text.strip():
        return {}
    return json.loads(text)


def same(a, b):
    # MISSING（这一边没有这个键）只和 MISSING 相等
    if a is MISSING or b is MISSING:
        return a is b
    return a == b


def normalize(path, value):
    if os.path.basename(path) == "settings.json" and isinstance(value, dict):
        if "description" not in value and "说明" in value:
            value["description"] = value["说明"]
        value.pop("说明", None)
    return value


def merge(base, ours, theirs, keypath, conflicts, prefer):
    if same(ours, theirs):
        return ours
    if same(base, ours):
        return theirs
    if same(base, theirs):
        return ours
    if isinstance(ours, dict) and isinstance(theirs, dict) and (base is MISSING or isinstance(base, dict)):
        b = base if isinstance(base, dict) else {}
        out = {}
        keys = list(ours) + [k for k in theirs if k not in ours]
        for k in keys:
            v = merge(b.get(k, MISSING), ours.get(k, MISSING), theirs.get(k, MISSING), keypath + [k], conflicts, prefer)
            if v is not MISSING:
                out[k] = v
        return out
    conflicts.append((keypath, ours, theirs))
    return theirs if prefer == "theirs" else ours


def compact(v):
    return json.dumps(v, ensure_ascii=False)


def pretty(v, indent=0):
    # 对象一键一行；全是标量的数组写在一行（词表里「应用」那种），其余数组一项一行
    pad, inner = "  " * indent, "  " * (indent + 1)
    if isinstance(v, dict):
        if not v:
            return "{}"
        rows = [inner + compact(k) + ": " + pretty(x, indent + 1) for k, x in v.items()]
        return "{\n" + ",\n".join(rows) + "\n" + pad + "}"
    if isinstance(v, list):
        if not v or all(not isinstance(x, (dict, list)) for x in v):
            return compact(v)
        return "[\n" + ",\n".join(inner + compact(x) for x in v) + "\n" + pad + "]"
    return compact(v)


def render(path, merged):
    notes_key = "说明" if os.path.basename(path) == "设置.json" else "description"  # rename:keep-legacy
    if os.path.basename(path) in ("settings.json", "设置.json") and isinstance(merged, dict):  # rename:keep-legacy
        # 和 core/settings.lua 写的一样：一键一行，值写成一行 JSON（「说明」在最前）
        keys = ([notes_key] if notes_key in merged else []) + [k for k in merged if k != notes_key]
        return "{\n" + ",\n".join("  " + compact(k) + ": " + compact(merged[k]) for k in keys) + "\n}\n"
    return pretty(merged) + "\n"


def textual(base_path, ours_path, theirs_path):
    r = subprocess.run(["git", "merge-file", "-p", ours_path, base_path, theirs_path],
                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if r.returncode != 0:
        return None
    try:
        return r.stdout.decode("utf-8")
    except UnicodeDecodeError:
        return None


def report(path, conflicts):
    out = os.environ.get("ZHIMO_PREFS_REPORT")
    if not out:
        return
    with open(out, "a", encoding="utf-8") as f:
        for keypath, ours, theirs in conflicts:
            key = " › ".join(keypath) if keypath else "（整个文件）"
            vals = [None if v is MISSING else v for v in (ours, theirs)]
            f.write("\t".join([path, key.replace("\t", " ").replace("\n", " "), compact(vals[0]), compact(vals[1])]) + "\n")


def main():
    if len(sys.argv) != 5:
        sys.stderr.write("用法：merge_settings.py %O %A %B %P\n")
        return 2
    base_path, ours_path, theirs_path, path = sys.argv[1:5]
    # 两台分别从旧名复制时，Git 给 add/add 的 base 是空文件。
    # 用分叉点的同一份旧名文件，才能区分复制来的值和真正改过的值。
    base_dir = os.environ.get("ZHIMO_PREFS_ADD_BASE")
    if base_dir and os.path.getsize(base_path) == 0:
        candidate = os.path.join(base_dir, path)
        if os.path.isfile(candidate):
            base_path = candidate
    prefer = os.environ.get("ZHIMO_PREFS_PREFER", "")
    if prefer not in ("", "ours", "theirs"):
        prefer = ""
    try:
        base, ours, theirs = (normalize(path, load(src)) for src in (base_path, ours_path, theirs_path))
    except (ValueError, OSError):
        # 有一边不是合法 JSON：退回按行合并，合不了就整份算冲突
        text = textual(base_path, ours_path, theirs_path)
        if text is not None:
            with open(ours_path, "w", encoding="utf-8") as f:
                f.write(text)
            return 0
        report(path, [([], MISSING, MISSING)])
        if prefer == "theirs":
            with open(theirs_path, encoding="utf-8") as src, open(ours_path, "w", encoding="utf-8") as f:
                f.write(src.read())
            return 0
        if prefer == "ours":
            return 0
        return 1
    conflicts = []
    merged = merge(base, ours, theirs, [], conflicts, prefer)
    if conflicts:
        report(path, conflicts)
        if not prefer:
            return 1
    text = None if conflicts else textual(base_path, ours_path, theirs_path)
    if text is not None:
        try:
            if json.loads(text) != merged:
                text = None
        except ValueError:
            text = None
    if text is None:
        text = render(path, merged)
    with open(ours_path, "w", encoding="utf-8") as f:
        f.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
