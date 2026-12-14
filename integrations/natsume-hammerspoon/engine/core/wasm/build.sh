#!/bin/bash
# 编 WASM 并打包成 natsume-engine.js（给美术的预览页 / 检查脚本用）
#   ./build.sh
# 带事件同步回调（--cfg nmw_js_events：onEvent 在推进中途回调，同 JS 引擎）；单独的 target 目录，
# 不影响 core/target/wasm32-unknown-unknown 里给 wasm-benchmark.js 用的那份（那份没有导入函数）。
# Cargo.toml 只出 rlib，cdylib 在这里指定（原生构建不产出动态库）；导出的只有 wasm.rs 的 nmw_* 和 memory。
# 要 Rust 的 wasm32 目标：rustup target add wasm32-unknown-unknown
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$PATH"
repo_root=$(git rev-parse --show-toplevel)
# Cargo's encoded separator preserves paths containing spaces. The last matching prefix wins.
printf -v wasm_rustflags '%s\x1f' --cfg nmw_js_events \
  "--remap-path-prefix=$HOME=/build/home" \
  "--remap-path-prefix=$repo_root=/build/source"
wasm_rustflags=${wasm_rustflags%$'\x1f'}
if [[ -n ${CARGO_ENCODED_RUSTFLAGS:-} ]]; then
  wasm_rustflags=$CARGO_ENCODED_RUSTFLAGS$'\x1f'$wasm_rustflags
fi
( cd .. && CARGO_ENCODED_RUSTFLAGS="$wasm_rustflags" cargo rustc --lib --release --target wasm32-unknown-unknown --target-dir target/art --crate-type cdylib )
node bundle.cjs ../target/art/wasm32-unknown-unknown/release/natsume_core.wasm natsume-engine.js
