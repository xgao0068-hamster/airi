#!/bin/bash
# 把 JS 工具层（不属于引擎计算的部分：校验、数学、渲染器、调试挂载 …）从 plugins/动作引擎 拷到 toolkit/（宿主接口 1 已经接 Rust，不拷）。
# JS 参考引擎删掉以前，那边改了这些文件就再跑一次（再跑 build.sh）；删掉以后 toolkit/ 就是正本，直接在这里改。
# 不拷：模型.js 求值.js 五官.js 几何.js 播放.js 运行.js 帧缓存.js 宿主.js（这些由 Rust 引擎 + appearance.js 代替）
set -euo pipefail
cd "$(dirname "$0")"
SRC=../../../hammerspoon/plugins/动作引擎
if [ ! -d "$SRC" ]; then echo "没有 $SRC（JS 引擎已删）：toolkit/ 已是正本，不用同步"; exit 0; fi
mkdir -p toolkit/third-party
cp "$SRC/第三方/twgl.min.js" toolkit/third-party/
for pair in 数学:math 投影蒙皮:projection-skinning 仿射接续:affine-continuation 格式:format 资源:assets 参数:params 取消接续:cancel-continuation GPU缓存:gpu-cache 渲染:render 约束:constraints 诊断:diagnostics 可见性:visibility 挂载:mount; do
  cp "$SRC/${pair%%:*}.js" "toolkit/${pair#*:}.js"      # 来源（动作引擎/，旧美术文件）是中文名，toolkit/ 里是英文名
done
echo "已同步 $(ls toolkit/*.js | wc -l | tr -d ' ') 个文件"
