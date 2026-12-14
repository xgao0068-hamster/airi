#!/bin/zsh
# 夏目的 Rust 渲染器（engine/renderer → target/release/natsume-render）：没有就编，代码变了就重编，没变 cargo 一眨眼就跳过。
# 11-12 用户定「另外两台 Mac 装机时自动装 Rust 并编译」：夏目默认由这个程序画（去网页以后没有它她就不显示）。
#
#   zsh ~/自定义应用样式/Hammerspoon-界面设计/renderer.sh
#
# 谁调：应用.sh（装机「应用」那步）、natsume-settings/update.sh（检查更新拉到 engine/ 有改动时）。
# 幂等：已装 Rust 不再装；编好的不重编；失败只报一行，不中断调用它的脚本（退出码 1）。
# 输出「进度 …」一行一步（夏目设置面板的「检查更新」读这种行），最后一行「渲染器 好了 / 渲染器 没编成 <原因>」。
set -uo pipefail
HERE=${0:A:h}
CRATE="$HERE/engine/renderer"
# 二进制和素材根可以用环境变量改位置（PRO-713：以后不在代码树里时用）；不设就是现在的位置。
#   NATSUME_RENDER_BIN   二进制路径，形如 <目标目录>/release/natsume-render：cargo 的目标目录跟着它走
#   NATSUME_ASSETS_ROOT  素材根，骨骼包入口（natsume.lua 的 modulePack）相对它；natsume.lua 的 assetsRoot 要填同一个
BIN="${NATSUME_RENDER_BIN:-$CRATE/target/release/natsume-render}"
TARGET="${BIN:h:h}"
[[ -n ${NATSUME_RENDER_BIN:-} ]] && export CARGO_TARGET_DIR="$TARGET"
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"   # opt/rustup/bin：Homebrew 的 rustup 是 keg-only，cargo 在那里

fail() { print -r -- "渲染器 没编成 $1"; exit 1; }
[[ -f "$CRATE/Cargo.toml" ]] || fail "找不到 $CRATE/Cargo.toml"

# 从启动器配置读取当前入口。装机脚本通过 Git LFS 下载和校验这个包。
pack_rel=$(sed -nE 's/^[[:space:]]*modulePack = "([^"]+)".*/\1/p' "$HERE/hammerspoon/plugins/natsume/natsume.lua")
[[ -n $pack_rel ]] || fail "找不到夏目桌宠的素材入口配置"
bundle_id=${ZHIMO_BUNDLE_ID:-}
[[ -n $bundle_id ]] || { [[ -r $HERE/hammerspoon/core/bundle-id.txt ]] && read -r bundle_id < "$HERE/hammerspoon/core/bundle-id.txt"; }
ASSETS=${NATSUME_ASSETS_ROOT:-}
if [[ -z $ASSETS && -n $bundle_id ]]; then
  ASSETS=$(defaults read "$bundle_id" zhimo.assetsRoot 2>/dev/null || true)
fi
[[ $ASSETS == /* ]] || fail "请在本机设置 zhimo.assetsRoot 或 NATSUME_ASSETS_ROOT 中填写绝对素材路径"
PACK="${ASSETS%/}/$pack_rel"
lfs_header='version https://git-lfs.github.com/spec/v1'
if [[ ! -s $PACK ]]; then
  [[ -n ${NATSUME_PACK_SOURCE:-} ]] || fail "缺少桌宠素材 $PACK（请先在素材检出里组装素材）"
  if ! python3 - "$NATSUME_PACK_SOURCE" "$PACK" <<'PYRESTORE'
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile

source, destination = map(Path, sys.argv[1:])
try:
    record = json.loads((destination.parent / "交付登记.json").read_text())
    expected = record["SHA256"][destination.name]
    digest = hashlib.sha256()
    with source.open("rb") as incoming, tempfile.NamedTemporaryFile(dir=destination.parent) as staged:
        while chunk := incoming.read(1024 * 1024):
            digest.update(chunk)
            staged.write(chunk)
        if digest.hexdigest() != expected:
            raise ValueError("SHA256 与交付登记不符")
        staged.flush()
        try:
            os.link(staged.name, destination)
        except FileExistsError:
            current_digest = hashlib.sha256()
            with destination.open("rb") as current:
                while chunk := current.read(1024 * 1024):
                    current_digest.update(chunk)
            if current_digest.hexdigest() != expected:
                raise ValueError("目标位置已有不同文件，请先保留并移开原件")
except (OSError, KeyError, ValueError) as error:
    sys.exit(str(error))
PYRESTORE
  then
    fail "无法恢复桌宠素材 $PACK"
  fi
  print "进度 桌宠素材已核对并恢复"
elif [[ $(head -c ${#lfs_header} "$PACK") == "$lfs_header" ]]; then
  fail "桌宠素材仍是 Git LFS 指针（请运行装机.sh 夏目素材）"
fi

# 1. Rust：有 cargo 就用；没有先看 rustup，再没有用 Homebrew 装 rustup（只装一次）
if ! command -v cargo >/dev/null; then
  if ! command -v rustup >/dev/null; then
    command -v brew >/dev/null || fail "没有 Homebrew，装不了 Rust（先跑 装机.sh 的 brew 步）"
    print "进度 第一次用：在装 Rust（rustup，约几分钟）…"
    brew install rustup >/dev/null 2>&1 || fail "brew install rustup 失败"
    export PATH="$(brew --prefix rustup)/bin:$PATH"
  fi
  print "进度 在装 Rust 稳定版工具链…"
  rustup default stable >/dev/null 2>&1 || rustup toolchain install stable >/dev/null 2>&1 || fail "rustup 装不上 stable 工具链"
  # 11-12 另一台报「装完还是找不到 cargo」：rustup 早就有（不是这次装的）就没把 Homebrew 那个目录加进 PATH；
  # 直接问 rustup cargo 在哪，把那个目录加进来——rustup 不管怎么装的都认
  if ! command -v cargo >/dev/null; then
    c=$(rustup which cargo 2>/dev/null) && [[ -x $c ]] && export PATH="${c:h}:$PATH"
  fi
  command -v cargo >/dev/null || fail "装完还是找不到 cargo（rustup which cargo：$(rustup which cargo 2>&1 | head -1)）"
fi

# 2. 编：cargo 自己判断要不要重编（代码没变时很快）
before=$( [[ -x $BIN ]] && stat -f %m "$BIN" || echo 0 )
[[ -x $BIN ]] || print "进度 第一次编夏目的渲染器（约 2–3 分钟）…"
mkdir -p "$TARGET"
if ! cargo build --release --manifest-path "$CRATE/Cargo.toml" >"$TARGET/.上次编译.log" 2>&1 </dev/null; then
  fail "cargo build 出错，日志 $TARGET/.上次编译.log"
fi
[[ -x $BIN ]] || fail "构建结束后找不到可执行的渲染器 $BIN"
after=$(stat -f %m "$BIN" 2>/dev/null || echo 0)
[[ $after != $before ]] && print "进度 渲染器编好了"
print "渲染器 好了"
