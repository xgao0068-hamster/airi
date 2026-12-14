#!/bin/zsh
# 命中探针（按人物像素判命中的探路）：起 examples/hit_probe（软边圆 + 下层灰面板，见那个文件的开头），
# 让 Hammerspoon 发真的鼠标事件（先 mouseMoved 到点上，等一会儿，再按下抬起），看点击落在上层（她）还是下层（穿过去了）。
#   1 准不准：透明处 / 中心 / 边上 alpha≈0.43 / 边上 alpha≈0.04，移过去等 150 毫秒再点
#   2 赛跑：从透明处移到她身上（和反过来）后隔 0 / 5 / 10 / 20 / 40 毫秒就点，看切换来不来得及
#   3 扫一遍：光标横扫面板 200 步，量读像素的次数、用时，前后的内存
#   4 费多少：圆一直动（ANIM=1，30 帧/秒），光标停在面板上 / 远处各 10 秒，量探针的 CPU 时间
# 依次跑 TRACK=both / poll / monitor 三种光标来源、MAP=1（命中图），再跑 HITTEST=1（重写 hitTest 的对照组）。
# 用 release 编（CPU 数才像样；只编 example，不动渲染器本体）。
# 会动鼠标（测完放回），点击只落在探针自己的两块面板上。每轮约 10 秒，探针 DUR 秒后自己退出。
# 用法：tools/hit_probe.sh [临时目录]
set -u
cd "${0:A:h}/.."
T="${1:-${CLAUDE_JOB_DIR:-/tmp}/tmp}/命中探针"
mkdir -p "$T"
~/.cargo/bin/cargo build --release --example hit_probe -q || exit 1
探针=./target/release/examples/hit_probe
hs -c "_G.__hitProbeMouse = hs.mouse.absolutePosition(); return 'ok'" </dev/null >/dev/null

# Lua：移过去、等 d 毫秒、按下抬起
步() { # 步 <名字> <起x> <起y> <x> <y> <等毫秒>
  local 前=$(grep -c '^CLICK' "$T/探针.log")
  hs -c "local E = hs.eventtap.event
    E.newMouseEvent(E.types.mouseMoved, {x=$2, y=$3}):post(); hs.timer.usleep(150000)
    E.newMouseEvent(E.types.mouseMoved, {x=$4, y=$5}):post(); if $6 > 0 then hs.timer.usleep($6 * 1000) end
    E.newMouseEvent(E.types.leftMouseDown, {x=$4, y=$5}):post(); hs.timer.usleep(15000)
    E.newMouseEvent(E.types.leftMouseUp, {x=$4, y=$5}):post(); return 'ok'" </dev/null >/dev/null
  sleep 0.25
  local 后=$(grep -c '^CLICK' "$T/探针.log")
  if [[ $后 -gt $前 ]]; then
    local 落=$(grep '^CLICK' "$T/探针.log" | tail -1 | sed 's/.*落在\([^ ]*\).*/\1/')
  else
    local 落="谁也没收到（被吞了）"
  fi
  printf '  %-28s → %s\n' "$1" "$落"
}

一轮() { # 一轮 <说明> <环境变量…>
  echo "== $1"
  rm -f "$T/停"
  env "${@:2}" DUR=60 STOPFILE="$T/停" $探针 > "$T/探针.log" 2>&1 &
  P=$!
  for i in {1..100}; do grep -q '^READY' "$T/探针.log" && break; sleep 0.1; done
  grep -q '^READY' "$T/探针.log" || { echo "探针没起来"; cat "$T/探针.log"; kill $P; return 1; }
  sleep 0.3
  # 面板左上 (120,160)，200×120；圆心 (220,220)
  for k in 1 2 3; do   # 每个点 3 遍，看稳不稳
    步 "透明处 (20,60) #$k" 300 300 140 220 150
    步 "中心 alpha 0.85 #$k" 300 300 220 220 150
    步 "边上 r=43 alpha≈0.43 #$k" 300 300 263 220 150
    步 "边上 r=45.7 alpha≈0.04 #$k" 300 300 265.7 220 150
  done
  if [[ "$*" != *HITTEST=1* ]]; then
    for d in 0 5 10 20 40; do 步 "透明→她 隔 ${d}ms" 140 220 220 220 $d; done
    for d in 0 5 10 20 40; do 步 "她→透明 隔 ${d}ms" 220 220 140 220 $d; done
    local 内存前=$(ps -o rss= -p $P)
    hs -c "local E = hs.eventtap.event
      for i = 0, 199 do E.newMouseEvent(E.types.mouseMoved, {x=121 + i * 0.99, y=200 + (i % 40)}):post(); hs.timer.usleep(5000) end
      return 'ok'" </dev/null >/dev/null
    sleep 0.3
    echo "  扫 200 步：常驻内存 ${内存前} KB → $(ps -o rss= -p $P) KB"
  fi
  touch "$T/停"; wait $P 2>/dev/null
  grep '^STATS' "$T/探针.log" | sed 's/^STATS/ /'
  echo "  接/穿切换 $(grep -c '^HIT' "$T/探针.log") 次"
  grep -E '来源=' "$T/探针.log" | sed 's/.*来源=\([^ ]*\).*/\1/' | sort | uniq -c | awk '{printf "  切换由 %s 触发 %d 次\n", $2, $1}'
}

一轮 "TRACK=both（全局监听 + 30 帧轮询）" TRACK=both
一轮 "TRACK=poll（只每 1/30 秒看光标）" TRACK=poll
一轮 "TRACK=monitor（只靠鼠标移动监听）" TRACK=monitor
一轮 "MAP=1 TRACK=monitor（命中图 + 鼠标移动监听）" MAP=1 TRACK=monitor
一轮 "HITTEST=1（不切穿透，重写 hitTest 透明处返回 nil）" HITTEST=1
# 费多少：ANIM=1，光标停在 (x, y) 10 秒，探针的 CPU 时间（秒）
秒() { ps -o time= -p $1 | awk -F'[:.]' '{print $1*60 + $2 + $3/100}'; }
耗() { # 耗 <说明> <光标x> <光标y> <环境变量…>
  rm -f "$T/停"
  env "${@:4}" ANIM=1 DUR=60 STOPFILE="$T/停" $探针 > "$T/探针.log" 2>&1 &
  P=$!
  for i in {1..100}; do grep -q '^READY' "$T/探针.log" && break; sleep 0.1; done
  hs -c "hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, {x=$2, y=$3}):post(); return 'ok'" </dev/null >/dev/null
  sleep 2
  local a=$(秒 $P); sleep 10; local b=$(秒 $P)
  touch "$T/停"; wait $P 2>/dev/null
  printf '  %-44s CPU %.1f%%  接/穿切换 %d 次\n' "$1" "$(echo "($b - $a) * 10" | bc -l)" "$(grep -c '^HIT' "$T/探针.log")"
  grep '^STATS' "$T/探针.log" | sed 's/^STATS/    /'
}
echo "== 费多少（圆一直动，30 帧/秒；光标不动）"
耗 "光标在远处 · 同步读像素（TRACK=both）" 600 600 TRACK=both
耗 "光标在她身上 · 同步读像素（TRACK=both）" 220 220 TRACK=both
耗 "光标在远处 · 命中图（MAP=1 TRACK=monitor）" 600 600 MAP=1 TRACK=monitor
耗 "光标在她身上 · 命中图（MAP=1 TRACK=monitor）" 220 220 MAP=1 TRACK=monitor
hs -c "if _G.__hitProbeMouse then hs.mouse.absolutePosition(_G.__hitProbeMouse) end; _G.__hitProbeMouse = nil; return 'ok'" </dev/null >/dev/null
