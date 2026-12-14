#!/usr/bin/env python3
"""夏目桌面互动 · 盯着 Claude Code：把三个钩子合并进用户级 ~/.claude/settings.json（不碰项目级 .claude/settings.json）。

    python3 install_hooks.py            装（已经装好就什么都不改）
    python3 install_hooks.py --check    只看装没装，退出码 0 = 装好了
    python3 install_hooks.py --dry-run  只说会改什么

合并，不覆盖：原来的设置、你自己的钩子原样留着，只往 hooks 里追加缺的那几条（同一条命令已经在了就不重复加）；
要改时先备份成 settings.json.bak-<日期时间>。三条都是 async、timeout 5，不拖慢、不挡 Claude Code。
Hammerspoon-界面设计/应用.sh 调它（装机.sh 的「应用」一步），另外两台 Mac 跑 装机.sh 就装上。
"""
import argparse
import json
import os
import shutil
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
SETTINGS = os.path.expanduser("~/.claude/settings.json")
# 钩子命令里写 $HOME 开头的路径：三台 Mac 的仓库都在 ~/自定义应用样式
HOOK = os.path.join(HERE, "claude-hook.sh")
if HOOK.startswith(os.path.expanduser("~") + "/"):
    HOOK = "$HOME" + HOOK[len(os.path.expanduser("~")):]

# 事件 → (matcher, 参数)。Notification 的 matcher 名 11-02 对过官方文档 code.claude.com/docs/en/hooks
WANT = {
    "UserPromptSubmit": (None, "start"),
    "Notification": ("permission_prompt|elicitation_dialog|agent_needs_input", "wait"),
    "Stop": (None, "done"),
}


def command(arg):
    return f'sh "{HOOK}" {arg}'


def missing(cfg):
    """返回还没装的 [(事件, matcher, 参数)]"""
    hooks = cfg.get("hooks") or {}
    out = []
    for ev, (matcher, arg) in WANT.items():
        cmd = command(arg)
        have = False
        for group in hooks.get(ev) or []:
            for h in group.get("hooks") or []:
                if h.get("command") == cmd:
                    have = True
        if not have:
            out.append((ev, matcher, arg))
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--replace-from")
    args = parser.parse_args()
    if os.path.exists(SETTINGS):
        with open(SETTINGS, encoding="utf-8") as f:
            text = f.read()
        try:
            cfg = json.loads(text) if text.strip() else {}
        except json.JSONDecodeError as e:
            print(f"  注意  {SETTINGS} 不是合法 JSON（{e}），没改，先手动修好")
            return 1
    else:
        text, cfg = None, {}
    replaced = []
    if args.replace_from:
        old_paths = {args.replace_from}
        home = os.path.expanduser("~") + "/"
        if args.replace_from.startswith(home):
            old_paths.add("$HOME/" + args.replace_from[len(home):])
        for event, (_, arg) in WANT.items():
            group_list = (cfg.get("hooks") or {}).get(event) or []
            new = command(arg)
            have_new = any(hook.get("command") == new for group in group_list for hook in group["hooks"])
            old = {f'sh "{path}" {arg}' for path in old_paths}
            for group in list(group_list):
                for hook in list(group["hooks"]):
                    if hook.get("command") not in old:
                        continue
                    if have_new:
                        group["hooks"].remove(hook)
                    else:
                        hook["command"] = new
                        have_new = True
                    replaced.append(event)
                if not group["hooks"]:
                    group_list.remove(group)
    todo = missing(cfg)
    if not todo and not replaced:
        print("  不变  Claude Code 钩子（夏目盯着 Claude）已装")
        return 0
    if args.check:
        print("  需更新  Claude Code 钩子：" + "、".join([ev for ev, _, _ in todo] + replaced))
        return 1
    if args.dry_run:
        for event in replaced:
            print(f"  会换  {event} 的夏目钩子")
        for ev, matcher, arg in todo:
            print(f"  会加  {ev}{' [' + matcher + ']' if matcher else ''} → {command(arg)}")
        return 0
    hooks = cfg.setdefault("hooks", {})
    for ev, matcher, arg in todo:
        group = {"hooks": [{"type": "command", "command": command(arg), "async": True, "timeout": 5}]}
        if matcher:
            group = {"matcher": matcher, **group}
        hooks.setdefault(ev, []).append(group)
    os.makedirs(os.path.dirname(SETTINGS), exist_ok=True)
    if text is not None:
        bak = SETTINGS + ".bak-" + time.strftime("%Y%m%d-%H%M%S")
        shutil.copy2(SETTINGS, bak)
        print(f"  备份  {bak}")
    tmp = SETTINGS + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, SETTINGS)
    print("  已更新  Claude Code 钩子：" + "、".join([ev for ev, _, _ in todo] + replaced))
    return 0


if __name__ == "__main__":
    sys.exit(main())
