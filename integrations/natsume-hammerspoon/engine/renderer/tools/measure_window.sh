#!/bin/zsh
# 窗口画面性能实测（不要 sudo），30 帧，先跑 5 秒，再量 12 秒：natsume-render 播放 <转储>，直接画转储里 JS 算好的绘制项
# （不含骨骼计算、不经外壳；含外壳的真实待机 CPU / 内存用 tools/shell_accept.sh CPU）。
#   CPU   top 每秒一次取 12 次均值（渲染器、WindowServer）
#   GPU   ioreg 里每个进程的 accumulatedGPUTime（纳秒）前后相减 ÷ 12 秒 = GPU 忙的比例（渲染器、WindowServer）
#   内存  footprint（含图形）
# 每轮前后各量一次「没有渲染器」的基线。只结束本脚本自己起的进程。
# 用法：zsh measure_window.sh <转储目录（node dump.cjs <目录> 播放 生成）> [轮=2]；渲染器的开关用环境变量传（如 NATSUME_SKIP_PX=0，见 readme.md）
R=${0:A:h:h}/target/release/natsume-render
D=${1:?转储目录}; ROUNDS=${2:-2}
T=$(mktemp -d "${TMPDIR:-/tmp}/natsume-measure.XXXX")
WS=$(pgrep -x WindowServer | head -1)
cpu() { top -l 13 -s 1 -pid $1 -stats pid,cpu 2>/dev/null | awk -v p=$1 '$1==p {print $2}' | tail -12 | awk '{s+=$1;n++} END {if(n) printf "%.2f", s/n; else print "?"}'; }
# ioreg 每个客户端一块，属性按字母排：AppUsage 在 IOUserClientCreator 前面，所以先记下、见到创建者再算
gpu_ns() { ioreg -r -c IOAccelerator -l 2>/dev/null | awk -v p="pid $1," '
  /\+-o/ { pend = 0 }
  /"AppUsage"/ { pend = 0; s = $0; while (match(s, /accumulatedGPUTime"=[0-9]+/)) { pend += substr(s, RSTART + 20, RLENGTH - 20); s = substr(s, RSTART + RLENGTH) } }
  /IOUserClientCreator/ { if (index($0, p) > 0) t += pend; pend = 0 }
  END { printf "%.0f", t }'; }
pct() { awk -v a=$1 -v b=$2 'BEGIN { printf "%.2f", (b - a) / 12e9 * 100 }'; }
meas() { # $1 渲染器 pid（可空）
  local g0=$(gpu_ns $WS) r0=0; [ -n "$1" ] && r0=$(gpu_ns $1)
  ( cpu $WS > $T/ws ) & local W=$!; if [ -n "$1" ]; then cpu $1 > $T/p; fi; wait $W
  echo "$(pct $g0 $(gpu_ns $WS))" > $T/wsg; [ -n "$1" ] && echo "$(pct $r0 $(gpu_ns $1))" > $T/pg
}
base() { meas; printf "%-12s WindowServer CPU %5s%% GPU %5s%%\n" "基线" "$(cat $T/ws)" "$(cat $T/wsg)"; }
echo "用户空闲 $(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1e9); exit}') 秒；开关：$(env | grep '^NATSUME_' | tr '\n' ' ')"
for r in $(seq $ROUNDS); do
  echo "== 第 $r 轮 $(date +%H:%M:%S)"
  base
  $R 播放 $D 30 0 40 140 </dev/null > $T/out 2> $T/err & P=$!; Q=$P
  sleep 5; meas $P
  f=$(footprint -p $P 2>&1 | grep -o 'Footprint: [0-9.]* [KMG]B' | head -1)
  g=$(footprint -p $P 2>&1 | awk '/\(graphics\)/ {s = s $1 $2 " "} END {print s}')
  kill $P 2>/dev/null; wait $P 2>/dev/null
  printf "%-12s WindowServer CPU %5s%% GPU %5s%%  渲染器 CPU %5s%% GPU %5s%%  内存 %s（图形 %s）\n" "播放" "$(cat $T/ws)" "$(cat $T/wsg)" "$(cat $T/p)" "$(cat $T/pg)" "${f#Footprint: }" "$g"
  grep metrics $T/out | tail -1
  sleep 2
done
base
echo "用户空闲 $(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1e9); exit}') 秒"
rm -rf $T
