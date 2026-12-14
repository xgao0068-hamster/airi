#!/bin/zsh
# 去网页验收（--shell）：真包 + shell.json，渲染器自己跑外壳（状态机、气泡、输入判定），协议行照 Lua 的格式从 FIFO 喂。
#
# 摆法（Hammerspoon 坐标，点）：夏目窗口 (200,150) 360×378 = 气泡开着时 Lua 会给的大小（人物框 118×141·2 贴右下，
# 上面泡距 8 + 一行气泡 88）；底下垫不激活的「垫板」（tools/Backdrop.swift）接穿透下来的点击。
#
# 段：
#   截图：不动鼠标。出一句气泡（say，hold 很长）+ 角标 3 + 悬停，截一张（人物、气泡、毛玻璃、角标）
#   点击：动鼠标——只在用户空闲（hs.host.idleTime() > 60 秒）时跑，等不到就不跑；跑完（出错也一样，trap）光标放回原处
#   同帧：不动鼠标。窗口先只有人物框大（236×282），出一句气泡后照 Lua 的做法（收到 bubble 回报才改窗口：往上、往左长）
#         改窗口；录 3 秒屏（screencapture -v，屏幕变了才出一帧），逐帧看：她在屏幕上的位置每帧都不动（窗口变大那一帧没有错位），
#         气泡要么整个没有、要么整个有（没有「毛玻璃有了字还没有」或反过来的帧）
#   收起：不动鼠标。照 hookLauncher 的次序连续呼出 12 次（11-12 起是正式提裙礼：react cancel + say + gesture 提裙边；收起等礼做完再 cancel；
#         间隔 80–700 毫秒），收到 bubble 照 Lua 改窗口，录屏逐帧看有没有「她一下子变小」的帧（窗口缩小时挂着上一张大画面被压扁）；
#         先关掉修法跑一遍（NATSUME_NO_SHRINKFIX=1，应能复现），再开着跑；最后跑「藏着的时候收起、再露出来」和旧的 listen 次序（tools/collapse-bridge.cjs）
#   开关：NO_WAKE=1 用旧的外壳排法（量待机 CPU 对照）、NO_SHRINKFIX=1 关贴角和当场重画
#   下雨：不动鼠标。setWeather rain 截一张原生的，再藏起原生窗口、同一位置开真宿主页（tools/RainWeb.swift）截一张，并排存；
#         下雨时量 10 秒 CPU；setWeather none 后再截一张看擦干净没有
#   CPU：待机 30 秒（候命呼吸、光标不动），渲染器 CPU（top 每秒一次取均值）和内存（footprint）
# 用法：tools/shell_accept.sh [段…]（缺省三段都跑）
set -u
cd "${0:A:h}/.."
T="${CLAUDE_JOB_DIR:-/tmp}/tmp/外壳验收"
mkdir -p "$T"
段=("$@"); [[ $# -eq 0 ]] && 段=(截图 同帧 收起 下雨 点击 CPU)
~/.cargo/bin/cargo build --release -q || exit 1
[[ -x $T/垫板 ]] || xcrun swiftc -O $PWD/tools/Backdrop.swift -o $T/垫板 || exit 1
[[ -x $T/雨网页 ]] || xcrun swiftc -O $PWD/tools/RainWeb.swift -o $T/雨网页 || exit 1
R=$PWD/target/release/natsume-render
HS=${0:A:h:h:h:h}                                   # Hammerspoon-界面设计
PACK=${NATSUME_PACK:-$HS/语音助手/美术工作区/outputs/桌面骨骼包/0.3.8/宿主入口.local.json}
SHELLCFG=$HS/engine/core/shell.json
ENABLED=$(python3 -I -c "import json,sys;d=json.load(open(sys.argv[1]));print(json.dumps({k:d.get(k,[]) for k in ['动作','姿势','交互']},ensure_ascii=False))" $HS/hammerspoon/plugins/natsume/enabled.json)
FEEDBACK=$(tr -d '\n' < $HS/hammerspoon/plugins/natsume/feedback-table.json)
X=200; Y=150; W=360; H=378
SENT="Claude Code 跑完了，结果在 ~/LocalWorkSpace/notes.md 里。"

起() { # 起 <名字> [垫板=1] [窗口 x y w h，缺省 X Y W H]
  rm -f "$T/停" "$T/喂"; mkfifo "$T/喂"
  PAD=
  if [[ ${2:-1} == 1 ]]; then
    $T/垫板 $((X-20)) $((Y-20)) $((W+40)) $((H+40)) 1000 900 "$T/停" > "$T/垫板.log" 2>&1 &
    PAD=$!
  fi
  NATSUME_LOG_INPUT=1 NATSUME_NO_TXN=${NO_TXN:-} NATSUME_NO_PERSON=${NO_PERSON:-} NATSUME_NO_WAKE=${NO_WAKE:-} NATSUME_NO_SHRINKFIX=${NO_SHRINKFIX:-} $R --shell < "$T/喂" > "$T/$1.out" 2> "$T/$1.err" &
  REN=$!
  exec 3> "$T/喂"
  print -u3 "{\"type\":\"load\",\"pack\":\"$PACK\",\"shell\":\"$SHELLCFG\"}"
  print -u3 "{\"type\":\"install\",\"启用\":$ENABLED,\"反馈表\":$FEEDBACK}"
  for l in '{"type":"natsume","fn":"setScale","arg":{"k":2}}' '{"type":"natsume","fn":"setDouble","arg":{"ms":300}}' \
           '{"type":"natsume","fn":"world","arg":{"w":1500,"x":600}}' '{"type":"natsume","fn":"side","arg":{"left":false}}'; do print -u3 "$l"; done
  print -u3 "{\"type\":\"window\",\"x\":${3:-$X},\"y\":${4:-$Y},\"w\":${5:-$W},\"h\":${6:-$H},\"level\":1001}"
  for i in {1..100}; do grep -q '"engine","state":"ready"' "$T/$1.out" 2>/dev/null && break; sleep 0.1; done
  sleep 0.5
}
停() {
  print -u3 '{"type":"quit"}' 2>/dev/null; exec 3>&-
  touch "$T/停"; wait $REN ${PAD:-} 2>/dev/null
}
前台() { lsappinfo info "$(lsappinfo front)" | sed -n 's/.*bundleID="\(.*\)".*/\1/p' | head -1; }
等空闲() {
  local 等=0 idle
  while true; do
    idle=$(hs -c 'return hs.host.idleTime()' </dev/null | awk '{printf "%d", $1}')
    (( idle > 60 )) && { echo "  用户已空闲 ${idle} 秒，开始"; return 0; }
    (( 等 >= ${WAIT:-1800} )) && { echo "  等了 ${WAIT:-1800} 秒用户都不空闲，没跑"; return 1; }
    sleep 15; 等=$((等+15))
  done
}

if (( ${段[(I)截图]} )); then
  echo "== 截图（不动鼠标）"
  起 截图
  print -u3 "{\"type\":\"natsume\",\"fn\":\"say\",\"arg\":{\"text\":\"$SENT\",\"hold\":600000}}"
  print -u3 '{"type":"natsume","fn":"setBadge","arg":{"n":3}}'
  print -u3 '{"type":"natsume","fn":"setHover","arg":{"on":true}}'
  sleep 1.5
  screencapture -x -R "$((X-20)),$((Y-20)),$((W+40)),$((H+40))" "$T/整窗.png"
  echo "  回报：$(grep -o '"type":"\(bubble\|line\)"[^}]*' $T/截图.out | tr '\n' ' ')"
  echo "  截图 $T/整窗.png"
  停
fi

if (( ${段[(I)点击]} )); then
  echo "== 点击（动鼠标，只在空闲时）"
  if 等空闲; then
    hs -c "_G.__shellMouse = hs.mouse.absolutePosition(); return 'ok'" </dev/null >/dev/null
    放回() { hs -c "if _G.__shellMouse then hs.mouse.absolutePosition(_G.__shellMouse) end; _G.__shellMouse = nil; return 'ok'" </dev/null >/dev/null; }
    trap '放回; 停 2>/dev/null' EXIT INT TERM
    起 点击
    print -u3 "{\"type\":\"natsume\",\"fn\":\"say\",\"arg\":{\"text\":\"$SENT\",\"hold\":600000}}"
    sleep 1
    点前=$(前台)
    步() { # 步 <名字> <窗口里x> <窗口里y> <kind>
      local sx=$((X + $2)) sy=$((Y + $3)) n0=$(wc -l < $T/点击.out) p0=$(grep -c CLICK $T/垫板.log)
      hs -c "local E = hs.eventtap.event; local T = E.types; local p = {x=$sx, y=$sy}
        E.newMouseEvent(T.mouseMoved, p):post(); hs.timer.usleep(150000)
        local k = '$4'
        local function click(dn, up, mods, n) local d = E.newMouseEvent(dn, p, mods or {}); d:setProperty(E.properties.mouseEventClickState, n or 1); d:post(); hs.timer.usleep(30000)
          local u = E.newMouseEvent(up, p, mods or {}); u:setProperty(E.properties.mouseEventClickState, n or 1); u:post() end
        if k == '左' then click(T.leftMouseDown, T.leftMouseUp)
        elseif k == '双' then click(T.leftMouseDown, T.leftMouseUp, {}, 1); hs.timer.usleep(80000); click(T.leftMouseDown, T.leftMouseUp, {}, 2)
        elseif k == '右' then click(T.rightMouseDown, T.rightMouseUp)
        elseif k == 'ctrl' then click(T.leftMouseDown, T.leftMouseUp, {'ctrl'})
        elseif k == '滚' then for i = 1, 3 do local e = E.newScrollEvent({0, 1}, {'alt'}, 'line'); e:location(p); e:post(); hs.timer.usleep(20000) end
        end
        return 'ok'" </dev/null >/dev/null
      sleep 0.6
      local 回=$(tail -n +$((n0+1)) $T/点击.out | grep -v '"type":"\(metrics\|pos\|state\)"' | cut -c1-80 | tr '\n' ' ')
      local 垫=$(( $(grep -c CLICK $T/垫板.log) - p0 ))
      printf '  %-24s 渲染器回：%s  垫板收到 %d 下\n' "$1" "${回:-（无）}" $垫
    }
    # 人物框 (124,96) 236×282
    步 "她身上 单击" 242 270 左
    步 "她身上 双击" 242 270 双
    步 "她身上 右键" 242 190 右
    步 "她身上 control+左键" 242 190 ctrl
    步 "她身上 ⌥ 滚轮往上" 242 270 滚
    步 "人物框里透明处（左上）" 130 105 左
    步 "窗口里空处（人物左边）" 50 250 左
    步 "气泡上" 120 40 左
    点后=$(前台)
    echo "  前台应用：点前 $点前，点后 $点后"
    grep '^输入' $T/点击.err | sed 's/^/    /' | head -24
    停; 放回; trap - EXIT INT TERM
  fi
fi

if (( ${段[(I)同帧]} )); then
  echo "== 同帧（不动鼠标）：窗口变大和气泡出现在同一帧"
  # 人物框贴右下不动：小窗 (X+104, Y+96) 236×282 → 气泡开着 (X, Y) 360×378（宽取 340 和 236 大的再留 20 边，同上面的摆法）
  起 同帧 1 $((X+124)) $((Y+96)) 236 282
  sleep 1
  rm -f $T/同帧.mov
  screencapture -x -v -V 3 -R "$((X-20)),$((Y-20)),$((W+40)),$((H+40))" $T/同帧.mov &
  CAP=$!
  sleep 1
  n0=$(grep -c '"type":"bubble"' $T/同帧.out)
  print -u3 "{\"type\":\"natsume\",\"fn\":\"say\",\"arg\":{\"text\":\"$SENT\",\"hold\":600000}}"
  # 像 Lua：收到 bubble 回报才改窗口
  for i in {1..200}; do (( $(grep -c '"type":"bubble"' $T/同帧.out) > n0 )) && break; sleep 0.005; done
  print -u3 "{\"type\":\"window\",\"x\":$X,\"y\":$Y,\"w\":$W,\"h\":$H,\"level\":1001}"
  wait $CAP
  停
  rm -rf $T/同帧帧; mkdir -p $T/同帧帧
  # 录屏是变帧率的（屏幕变了才出一帧），逐帧原样拆，不重采样
  ffmpeg -loglevel error -i $T/同帧.mov -fps_mode passthrough $T/同帧帧/%03d.png
  python3 -I - "$T/同帧帧" <<'PY'
import os, sys
from PIL import Image, ImageChops, ImageStat
d = sys.argv[1]
fs = sorted(f for f in os.listdir(d) if f.endswith('.png'))
ims = [Image.open(os.path.join(d, f)).convert('RGB') for f in fs]
W, H = ims[0].size
k = W / 400.0                              # 截的是 400 点宽
def box(x, y, w, h): return (int(x * k), int(y * k), int((x + w) * k), int((y + h) * k))
her = box(20 + 124 + 40, 20 + 96 + 60, 150, 200)   # 人物框里中间一块（她的身子）
bub = box(20 + 20, 20 + 0, 340, 88)                 # 气泡（窗口放大以后的位置）
ref = ims[0].crop(her)
jumps, states = [], []
for i, im in enumerate(ims):
    dh = sum(ImageStat.Stat(ImageChops.difference(im.crop(her), ref)).mean) / 3
    jumps.append(dh)
    b = im.crop(bub)
    # 气泡：外框是 2 点亮色实线（#efe6d2），正文是亮字；毛玻璃是暗的。按「上边框亮不亮」「中间暗不暗」「有没有亮字」分
    top = b.crop((0, 0, b.size[0], max(1, int(2 * k)))).convert('L')
    mid = b.crop((int(60 * k), int(30 * k), int(320 * k), int(80 * k))).convert('L')
    border = ImageStat.Stat(top).mean[0] > 180
    text = max(mid.get_flattened_data()) > 200 and ImageStat.Stat(mid).mean[0] < 140
    states.append(('有' if border and text else '无' if not border and not text else '半'))
seq = ''.join(states)
print(f'  {len(ims)} 帧；她那块和第一帧的平均差 最大 {max(jumps):.1f}（呼吸动画约 1–3；错位会到几十）')
print(f'  气泡逐帧（无 / 半 / 有）：{seq}')
print('  结论：' + ('同帧 ✓（没有半截的帧，她没错位）' if '半' not in seq and max(jumps) < 15 else '有问题，看 ' + d))
PY
fi

if (( ${段[(I)收起]} )); then
  echo "== 收起（不动鼠标）：连续呼出启动器，窗口缩小时她不变小"
  NATSUME_NO_SHRINKFIX=1 node tools/collapse-bridge.cjs "$PACK" $T/垫板 $T/收起-修前 12 1 0 bow 2>&1 | grep "连续呼出"
  node tools/collapse-bridge.cjs "$PACK" $T/垫板 $T/收起 12 1 0 bow 2>&1 | grep "连续呼出"
  # 藏着的时候收起、再露出来：修前每次都复现（正常次序下修前 12 次里约 1–2 帧，不一定每遍都有）
  NATSUME_NO_SHRINKFIX=1 node tools/collapse-bridge.cjs "$PACK" $T/垫板 $T/收起-藏修前 8 1 3 bow 2>&1 | grep "连续呼出"
  node tools/collapse-bridge.cjs "$PACK" $T/垫板 $T/收起-藏 8 1 3 bow 2>&1 | grep "连续呼出"
  node tools/collapse-bridge.cjs "$PACK" $T/垫板 $T/收起-listen 12 1 0 listen 2>&1 | grep "连续呼出"
fi

if (( ${段[(I)下雨]} )); then
  echo "== 下雨（不动鼠标）：原生和宿主页并排"
  RX=$((X+124)); RY=$((Y+96)); REG="$((RX-20)),$((RY-20)),276,322"
  起 下雨 1 $RX $RY 236 282
  sleep 1
  screencapture -x -R "$REG" $T/下雨-之前.png
  print -u3 '{"type":"natsume","fn":"setWeather","arg":{"kind":"rain"}}'
  sleep 2
  screencapture -x -R "$REG" $T/下雨-原生.png
  top -l 11 -s 1 -pid $REN -stats cpu 2>/dev/null | awk '$1 ~ /^[0-9.]+$/ {n++; if (n > 1) {s += $1; c++}} END {printf "  下雨时渲染器 CPU 平均 %.2f%%（%d 次）\n", s / c, c}'
  print -u3 '{"type":"natsume","fn":"setWeather","arg":{"kind":"none"}}'
  sleep 0.6
  screencapture -x -R "$REG" $T/下雨-停了.png
  print -u3 '{"type":"hide"}'
  sleep 0.5
  screencapture -x -R "$REG" $T/下雨-背景.png
  $T/雨网页 $HS $RX $RY $(echo $REG | tr ',' ' ') $T/下雨-网页.png
  停
  python3 -I - "$T" <<'PY'
import sys
from PIL import Image, ImageChops, ImageStat
T = sys.argv[1]
L = lambda n: Image.open(f'{T}/下雨-{n}.png').convert('RGB')
a, b, pre0, bg = L('原生'), L('网页'), L('之前'), L('背景')
# 雨丝很淡（不透明度 0.22），叠在垫板的字上看不清：和没下雨的同一处相减、放大 8 倍，只剩雨丝
amp = lambda x, y: Image.eval(ImageChops.difference(x, y), lambda v: min(255, v * 8))
da, db = amp(a, pre0), amp(b, bg)
out = Image.new('RGB', (a.width * 2 + 20, a.height * 2 + 20), 'white')
out.paste(a, (0, 0)); out.paste(b, (a.width + 20, 0)); out.paste(da, (0, a.height + 20)); out.paste(db, (a.width + 20, a.height + 20))
out.save(f'{T}/下雨-并排.png')
def streak(d):
    g = d.convert('L'); px = [v for v in g.get_flattened_data() if v > 40]
    return len(px), (sum(px) / len(px) if px else 0)
(na, ma), (nb, mb) = streak(da), streak(db)
print(f'  雨丝像素（差 ×8 > 40）：原生 {na} 个、平均亮度 {ma:.0f}；宿主页 {nb} 个、平均亮度 {mb:.0f}')
pre, post = Image.open(f'{T}/下雨-之前.png').convert('RGB'), Image.open(f'{T}/下雨-停了.png').convert('RGB')
# 停雨以后和下雨之前比（呼吸动画会让人物那块有一点差）：只看人物框左上角那块透明处
k = pre.width / 276
box = (int(25 * k), int(25 * k), int(80 * k), int(120 * k))
d = sum(ImageStat.Stat(ImageChops.difference(pre.crop(box), post.crop(box))).mean) / 3
print(f'  并排图 {T}/下雨-并排.png（左原生、右宿主页；下排是和没下雨时相减放大 8 倍，只剩雨丝）；停雨后人物框透明处和下雨前的平均差 {d:.2f}（0 = 擦干净了）')
PY
fi

if (( ${段[(I)CPU]} )); then
  echo "== 待机 30 秒（候命呼吸，光标不动）：渲染器 CPU、内存"
  起 CPU 0
  sleep 5
  top -l 31 -s 1 -pid $REN -stats cpu 2>/dev/null | awk '$1 ~ /^[0-9.]+$/ {n++; if (n > 1) {s += $1; c++}} END {printf "  渲染器 CPU 平均 %.2f%%（%d 次）\n", s / c, c}'
  echo "  内存：$(footprint -p $REN 2>/dev/null | grep -o 'Footprint: [0-9.]* [KMG]B' | head -1)；图形 $(footprint -p $REN 2>/dev/null | awk '/\(graphics\)/ {s = s $1 $2 " "} END {print s}')"
  echo "  帧：$(grep '"type":"metrics"' $T/CPU.out | tail -1 | cut -c1-200)"
  停
fi
