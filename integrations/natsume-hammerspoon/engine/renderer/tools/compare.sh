#!/bin/zsh
# 画面对照一条命令。打印两张每帧差异表，参考都是 Chrome 里用真的 render.js 画的 JS 引擎结果（ANGLE-Metal，本机 GPU）：
#   1) 渲染器：同一组 JS 绘制项由原生渲染器画（只验渲染）
#   2) 核心 + 渲染器：按每帧的帧描述经 natsume_core 重算再画（验整条原生路径，含取消接续的内部段）
# 用法：zsh compare.sh [工作目录=$TMPDIR/natsume-对照]；开关用环境变量传给原生渲染器（如 NATSUME_MSAA=4）；PACK= 换包。
# 图只解到工作目录（本机临时目录），不进仓库。转储和网页参考已存在就不重做（删掉工作目录可重来）。
set -e
H=${0:A:h}
R=$H/../target/release/natsume-render
W=${1:-${TMPDIR:-/tmp}/natsume-对照}
PACK=${PACK:-$H/../../../语音助手/美术工作区/outputs/桌面骨骼包/0.3.8/宿主入口.local.json}
mkdir -p $W
(cd $H/.. && ~/.cargo/bin/cargo build --release 2>&1 | tail -1)
[ -f $W/转储/帧.json ] || PACK=$PACK node $H/dump.cjs $W/转储 对照 >/dev/null 2>&1
[ -f $W/网页/清单.json ] || GL=metal node $H/web-compare.cjs $W/转储 $W/网页 2>/dev/null
echo "== 1) 渲染器（JS 绘制项）"
$R 对照 $W/转储 $W/原生 2>/dev/null
node $H/compare-pixels.cjs $W/网页 $W/原生 $W/差异图-渲染器 2>&1 >/dev/null
echo "== 2) 核心 + 渲染器（帧描述经 natsume_core 重算）"
$R 核心对照 $W/转储 $PACK $W/核心 2>/dev/null
node $H/compare-pixels.cjs $W/网页 $W/核心 $W/差异图-核心 2>&1 >/dev/null
echo "差异图（左网页、中原生、右差×8）：$W/差异图-渲染器、$W/差异图-核心"
