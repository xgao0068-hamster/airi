#!/bin/sh
# 跑 hammerspoon/ 下所有单元测试（插件化重构 R4）。不用 Mac，云端也能跑：要系统 lua 5.4 和 node。
#   sh Hammerspoon-界面设计/hammerspoon/test/run.sh          全部
#   sh …/test/run.sh listen settings                         只跑文件名里带这些字的（可以写多个）
# 自动找：hammerspoon/ 下任何地方名叫 *_spec.lua（用 lua 跑）、*_spec.js（用 node 跑）和 *_spec.py（用 python3 跑，只用标准库）的文件，
# 以后插件的测试跟着搬进 plugins/<名字>/ 也照样找得到。全过退出码 0，有一个没过就是 1。
# 时区固定成上海（启动器时区换算的测试按「本地是北京」写）。

cd "$(dirname "$0")/.." || exit 2
export TZ=Asia/Shanghai
LUA=$(command -v lua5.4)
# brew 装的 lua@5.4 是 keg-only、不在 PATH 里（11-07 晚：插件工坊叫开发工具跑测试时也要找得到）
if [ -z "$LUA" ] && command -v brew >/dev/null 2>&1; then
  if prefix=$(brew --prefix lua@5.4 2>/dev/null) && [ -x "$prefix/bin/lua" ]; then
    LUA=$prefix/bin/lua
  fi
fi
[ -n "$LUA" ] || LUA=$(command -v lua)
NODE=$(command -v node)
[ -n "$LUA" ] || { echo "没有 lua（要 5.4）"; exit 2; }

"$LUA" -v || exit 2

# HS_SPEC_JOBS=1 串行。沿用 find | sort 的显示顺序。
export LUA NODE
find . \( -name '*_spec.lua' -o -name '*_spec.js' -o -name '*_spec.py' \) | sort |
  python3 -I -u test/parallel_cases.py "$@"
