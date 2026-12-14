#!/bin/zsh
# 面板探针（去网页方案第 11 节第 6 条）：起 examples/panel_probe（NSPanel nonactivatingPanel + wgpu surface，屏幕左上 200×120，
# wgpu 只画右半边、左半边全透明；底下垫一块灰的不激活面板接穿下来的点击，不会点到用户的窗口），
# 让 Hammerspoon 真点两下（hs.eventtap.leftClick，走窗口服务器，和人点一样）：第 1 下点右半边（有画的地方），第 2 下点左半边（透明处），看：
#   面板收没收到 mouseDown、透明处的点击是不是穿到下层、点前点后前台应用变没变、本进程有没有变成活动应用、wgpu 每点一下换的颜色截图对不对。
# 测完鼠标放回原处，探针自己退出（第 2 下后 0.8 秒；最多 15 秒）。会短暂动一下鼠标，所以不要在用户正操作时跑。
# 用法：tools/panel_probe.sh [临时目录，默认 $CLAUDE_JOB_DIR/tmp 或 /tmp]
set -u
cd "${0:A:h}/.."
T="${1:-${CLAUDE_JOB_DIR:-/tmp}/tmp}/面板探针"
mkdir -p "$T"
~/.cargo/bin/cargo build --example panel_probe -q || exit 1
./target/debug/examples/panel_probe > "$T/探针.log" 2>&1 &
P=$!
for i in {1..100}; do grep -q '^READY' "$T/探针.log" && break; sleep 0.1; done
grep -q '^READY' "$T/探针.log" || { echo "探针没起来"; cat "$T/探针.log"; kill $P; exit 1; }
read -r _ X Y _ < <(grep '^READY' "$T/探针.log")
前台() { lsappinfo info "$(lsappinfo front)" | sed -n 's/.*bundleID="\(.*\)".*/\1/p' | head -1; }
点前=$(前台)
sleep 0.3
screencapture -x -R "$((X-100)),$((Y-60)),200,120" "$T/0.png"
hs -c "_G.__probeMouse = hs.mouse.absolutePosition(); hs.eventtap.leftClick({x=$((X+50)), y=$Y}); return 'ok'" </dev/null >/dev/null
sleep 0.3
点一下后=$(前台)
screencapture -x -R "$((X-100)),$((Y-60)),200,120" "$T/1.png"
hs -c "hs.eventtap.leftClick({x=$((X-50)), y=$Y}); hs.mouse.absolutePosition(_G.__probeMouse); _G.__probeMouse = nil; return 'ok'" </dev/null >/dev/null
sleep 0.2
screencapture -x -R "$((X-100)),$((Y-60)),200,120" "$T/2.png"
点两下后=$(前台)
wait $P; 退出码=$?
cat "$T/探针.log"
echo "前台应用：点前 $点前 / 点一下后 $点一下后 / 点两下后 $点两下后"
echo "探针退出码 $退出码（0 = 收到两下自己退的）"
# 截图右半边（wgpu 画的）：0 绿、1 红、2 蓝（85% 不透明，透一点下层的灰）；左半边应该是下层的灰
python3 -I -c "
import sys
from PIL import Image
for k in range(3):
    im = Image.open(f'$T/{k}.png').convert('RGB'); w, h = im.size
    print(f'截图 {k} 右半边', im.getpixel((w * 3 // 4, h // 2)), '左半边', im.getpixel((w // 4, h // 2)))
"
