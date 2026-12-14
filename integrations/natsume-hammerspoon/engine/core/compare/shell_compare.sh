#!/bin/zsh
# 11-12 已退役：JS 参考引擎已删（index.js 转接到 WASM 包，也是 Rust），JS 对 Rust 的对照没有意义；以后只用 compare/regress.sh 和标准结果比。
# 外壳对照：接口检查序列 + 随机序列（种子 1..N），宿主页（Node 假 DOM）和 Rust shell 各跑一遍，逐条比消息、帧描述、快照、页面状态。
# 用法：compare/shell_compare.sh <资源.json> [随机序列个数=40] [工作目录=/tmp/natsume-shell]
set -e
R=$1; N=${2:-40}; W=${3:-/tmp/natsume-shell}
C=${0:A:h:h}
mkdir -p $W
CARGO=${CARGO:-$(command -v cargo || echo ~/.cargo/bin/cargo)}
$CARGO build --release --bin shell_check --manifest-path $C/Cargo.toml 2>&1 | grep -E "^error" || true
node $C/compare/shell-reference.js config $W/shell.json > /dev/null
pass=0; fail=0
run() {
  node $C/compare/shell-reference.js run "$R" $W/$1.json $W/js-$1.json > /dev/null
  if $C/target/release/shell_check $W/shell.json "$R" $W/$1.json $W/rs-$1.json $W/js-$1.json > $W/对照-$1.txt 2>&1; then pass=$((pass+1)); else fail=$((fail+1)); echo "不同：$1（见 $W/对照-$1.txt）"; fi
  grep "^对照" $W/对照-$1.txt
}
node $C/compare/shell-reference.js script $W/接口检查.json 接口检查 > /dev/null
run 接口检查
for s in $(seq $N); do
  node $C/compare/shell-reference.js script $W/随机-$s.json 随机 $s > /dev/null
  run 随机-$s
done
echo "通过 $pass，不同 $fail"
[ $fail = 0 ]
