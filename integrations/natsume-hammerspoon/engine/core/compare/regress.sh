#!/bin/zsh
# 标准结果回归：Rust 每次改动都和 compare/golden/ 比。11-12 JS 参考引擎退役前用它录了第一版；之后补的、改的都是录时的 Rust 输出（固定现状）。
# 规格、怎么读结果、什么时候更新，见 compare-readme.md「标准结果回归」。
#
#   compare/regress.sh [资源.json]                     和 compare/golden/ 比（只跑 Rust，约 1 分钟）：数值（指纹 + 抽样摘要）、播放调度、外壳
#   compare/regress.sh --更新 --理由 "…" [选项] [资源.json]
#       --来源 js     （默认，JS 参考引擎还在时）用 JS 参考端录：数值先全量 check verify，播放 / 外壳录 JS 的日志；录之前 Rust 必须和 JS 对上
#       --来源 rust   （JS 退役以后）用现在的 Rust 录：只在「有意改了行为」、并且确认新行为是对的时候用
#       --从HEAD      录的是 git HEAD（已提交的引擎和 JS），不是工作区；用这次工作区里的回归工具
#       --随机 N      播放、外壳各录几条随机序列（默认 20，种子 1..N）。--来源 rust 不写时沿用 description.json 的条数；
#                     写了就把缺的种子补上（脚本由 compare/sequence.js 生成）
#       --只加序列    （--来源 rust）只补缺的随机序列：输入、数值、已有序列原样留着，description.json 只改条数、记一笔「序列补录」。
#                     数值指纹和平台有关（Mac / Linux 的 libm 不同），已有日志也不用重录时用这个
#       --允许不同    （JS 来源）播放 / 外壳哪条 Rust 和 JS 对不上也照录 JS 的（记进 description.json 的「已知不同」）；以后比的时候这几条会报不同，
#                     直到 Rust 改对，或者确认 Rust 才对时 --来源 rust 更新
#       --快          （JS 来源）跳过录前的全量 check verify（约 2 分钟）；数值抽样帧照样和 JS 核对，播放 / 外壳每条照样先对 JS
#   资源默认用 golden/description.json 里记录的仓库内路径（字节须通过 SHA-256 校验）。
set -e
setopt null_glob
C=${0:A:h:h}                       # …/engine/core
APP=${C:h:h}                       # …/Hammerspoon-界面设计
STD=$C/compare/golden
typeset -A KD; KD=(播放 play 外壳 shell)     # 序列种类 → golden/ 下的子目录名
T=$C/compare/regress-tools.js
CARGO=${CARGO:-$(command -v cargo || echo ~/.cargo/bin/cargo)}

UPDATE=0; SRC=js; FROMHEAD=0; N=20; NSET=0; ONLYSEQ=0; WHY=""; R=""; OUT=$STD; FAST=0; LOOSE=0; KNOWN=()
while [ $# -gt 0 ]; do
  case $1 in
    --更新) UPDATE=1 ;;
    --来源) SRC=$2; shift ;;
    --从HEAD) FROMHEAD=1 ;;
    --随机) N=$2; NSET=1; shift ;;
    --只加序列) ONLYSEQ=1 ;;
    --快) FAST=1 ;;
    --允许不同) LOOSE=1 ;;
    --理由) WHY=$2; shift ;;
    --输出) OUT=$2; shift ;;          # 内部用：--从HEAD 时把结果写回工作区的 golden/
    *) R=$1 ;;
  esac
  shift
done

W=$(mktemp -d "${TMPDIR:-/tmp}/natsume-回归.XXXXXXXX")
trap 'rm -rf $W' EXIT

# ---------------------------------------------------------------- 资源
if [ -z "$R" ]; then
  [ -f "$STD/description.json" ] || { echo "缺少回归登记 $STD/description.json，请提供资源路径"; exit 2; }
  R=$(node "$T" get "$STD/description.json" 资源)
  [ -n "$R" ] || { echo "回归登记缺少资源路径"; exit 2; }
  case $R in /*) ;; *) R="$APP/$R" ;; esac
fi
R=${R:A}
if [ ! -f "$R" ] || [[ $(head -c 42 "$R") == "version https://git-lfs.github.com/spec/v1"* ]]; then
  echo "缺少回归素材：$R（仓库素材请先运行 git lfs pull）"
  exit 2
fi

# ---------------------------------------------------------------- 更新：从 HEAD 录
if [ $UPDATE = 1 ] && [ $FROMHEAD = 1 ]; then
  [ -n "$WHY" ] || { echo "更新标准结果要写 --理由（提交信息里也写上）"; exit 2; }
  ROOT=$(git -C $C rev-parse --show-toplevel)
  REL=${APP#$ROOT/}
  echo "导出 HEAD（$(git -C $ROOT rev-parse --short HEAD)）到 $W/head"
  mkdir -p $W/head
  git -C $ROOT archive HEAD "$REL/hammerspoon/plugins/动作引擎" "$REL/hammerspoon/plugins/natsume" "$REL/语音助手/桌面宿主.html" "$REL/engine/core" | tar -x -C $W/head
  H=$W/head/$REL/engine/core
  # 回归工具用这次工作区里的（HEAD 里可能还没有）
  rm -rf $H/compare/regress-core && cp -R $C/compare/regress-core $H/compare/
  cp $C/compare/package.json $C/compare/regress.sh $C/compare/regress-tools.js $C/compare/sequence.js $H/compare/
  [ -d $STD ] && { rm -rf $H/compare/golden; cp -R $STD $H/compare/; }
  FASTARG=(); [ $FAST = 1 ] && FASTARG=(--快); [ $LOOSE = 1 ] && FASTARG+=(--允许不同); [ $ONLYSEQ = 1 ] && FASTARG+=(--只加序列)
  NARG=(); [ $NSET = 1 ] && NARG=(--随机 $N)
  REGRESS_GIT="$(git -C $ROOT rev-parse --short HEAD)（HEAD 导出）" REGRESS_APP="$APP" CARGO_TARGET_DIR=$W/target $H/compare/regress.sh --更新 --来源 $SRC ${NARG[@]} ${FASTARG[@]} --理由 "$WHY" --输出 $OUT ${R:+$R}
  exit $?
fi

RSHA=$(node $T sha "$R")
if [ $UPDATE = 0 ]; then
  [ -f $STD/description.json ] || { echo "还没有标准结果：先跑 compare/regress.sh --更新 --理由 \"…\""; exit 2; }
  want=$(node $T get $STD/description.json 资源sha256)
  if [ "$RSHA" != "$want" ]; then
    echo "资源不是录标准时那份（sha256 $RSHA，标准是 $want）：换回那份资源，或者有意换资源时 --更新"
    exit 2
  fi
fi

# ---------------------------------------------------------------- 编译（核心的 play_check / shell_check、回归核的 regress_num）
TD=${CARGO_TARGET_DIR:-$C/target}
echo "编译…"
"$CARGO" build --release --locked --bin play_check --bin shell_check --bin check --manifest-path "$C/Cargo.toml" --target-dir "$TD" > "$W/build.log" 2>&1 || { cat "$W/build.log"; exit 1; }
# 回归核单独一个目标目录：和核心的 bin 共用一个时，check 会因为 natsume_core / serde_json 被当成两份编不过（11-12 遇到）
"$CARGO" build --release --locked --manifest-path "$C/compare/regress-core/Cargo.toml" --target-dir "$TD/regress-core" > "$W/build.log" 2>&1 || { cat "$W/build.log"; exit 1; }
PLAY=$TD/release/play_check; SHELL_=$TD/release/shell_check; NUM=$TD/regress-core/release/regress_num; CHECK=$TD/release/check

# 播放 / 外壳读的 enabled.json、feedback-table.json：比的时候固定用录标准时那两份（只测引擎，不随名单变）
pin() {
  mkdir -p $W/固定/hammerspoon/plugins/动作引擎 $W/固定/hammerspoon/plugins/natsume
  cp $1/enabled.json $1/feedback-table.json $W/固定/hammerspoon/plugins/natsume/
  export NATSUME_HOME=$W/固定 NATSUME_ENGINE_DIR=$W/固定/hammerspoon/plugins/动作引擎
}

# ================================================================ 和标准结果比
if [ $UPDATE = 0 ]; then
  pin $STD/input
  pass=0; fail=0; FIRST=""
  note() { if [ -z "$FIRST" ]; then FIRST="$1"; fi; }
  echo "标准结果：$(node $T get $STD/description.json 录于) 录，来源 $(node $T get $STD/description.json 来源)，git $(node $T get $STD/description.json git)"
  [ "$(node $T sha $C/shell.json)" = "$(node $T get $STD/description.json 外壳配置sha256)" ] || echo "注意：core/shell.json 和录标准时不同（外壳那几条按现在的配置跑）"

  # ---- 数值
  echo "━━ 数值（全部帧的指纹 + 抽样帧的摘要）"
  mkdir -p $W/数值
  for f in 任务.json:tasks.json 指纹.bin:fingerprint.bin 抽样.json:sampling.json; do node $T unpack $STD/numeric/${f#*:}.br $W/数值/${f%%:*}; done
  if $NUM compare "$R" $W/数值 > $W/数值.txt 2>&1; then pass=$((pass+1)); else fail=$((fail+1)); note "数值：$(grep -m1 '^不同' $W/数值.txt)"; fi
  cat $W/数值.txt

  # ---- 播放调度 / 外壳：每条序列 Rust 跑一遍，和标准日志逐条比
  seqs() {   # $1 = 播放 / 外壳
    local kind=$1 sp name
    echo "━━ $kind（逐条日志）"
    for sp in $STD/${KD[$kind]}/*.script.json.br; do
      name=${${sp:t}%.script.json.br}
      node $T unpack-contract $sp $W/$kind-$name.脚本.json
      node $T unpack-contract $STD/${KD[$kind]}/$name.log.json.br $W/$kind-$name.标准.json
      if [ $kind = 播放 ]; then
        $PLAY "$R" $W/$kind-$name.脚本.json $W/$kind-$name.rs.json $W/$kind-$name.标准.json > $W/$kind-$name.txt 2>&1 && ok=1 || ok=0
      else
        $SHELL_ $C/shell.json "$R" $W/$kind-$name.脚本.json $W/$kind-$name.rs.json $W/$kind-$name.标准.json > $W/$kind-$name.txt 2>&1 && ok=1 || ok=0
      fi
      line=$(grep -m1 "^对照" $W/$kind-$name.txt | sed 's/JS \([0-9]*\) 条/标准 \1 条/')
      if [ $ok = 1 ]; then pass=$((pass+1)); echo "  $name：$line"
      else
        fail=$((fail+1)); echo "  $name：不同  $line"
        grep -m3 "^第" $W/$kind-$name.txt | sed 's/^/      /' || true
        note "$kind $name：$(grep -m1 '^第' $W/$kind-$name.txt || echo $line)"
      fi
      if [ -f $STD/${KD[$kind]}/$name.inner-segments.json.br ]; then
        node $T unpack $STD/${KD[$kind]}/$name.inner-segments.json.br $W/$kind-$name.内部段.json
        if $PLAY clips "$R" $W/$kind-$name.内部段.json > $W/$kind-$name.clips.txt 2>&1; then pass=$((pass+1)); echo "  $name 内部段：$(grep -m1 '^对照' $W/$kind-$name.clips.txt)"
        else fail=$((fail+1)); echo "  $name 内部段：不同  $(grep -m1 '^对照' $W/$kind-$name.clips.txt)"; note "$kind $name 内部段"; fi
      fi
    done
  }
  seqs 播放
  seqs 外壳
  echo "━━ 回归：通过 $pass，不同 $fail"
  [ -n "$FIRST" ] && echo "第一处不同：$FIRST"
  [ $fail = 0 ]
  exit $?
fi

# ================================================================ 更新标准结果
[ -n "$WHY" ] || { echo "更新标准结果要写 --理由（提交信息里也写上）"; exit 2; }
NEW=$W/新; mkdir -p $NEW/numeric $NEW/play $NEW/shell $NEW/input
started=$(date +%s)
if [ $SRC = js ]; then
  ED=$APP/hammerspoon/plugins/动作引擎
  [ -f $ED/index.js ] || { echo "JS 参考引擎不在（$ED）：JS 退役以后用 --来源 rust"; exit 2; }
  export NATSUME_HOME=$APP NATSUME_ENGINE_DIR=$ED NATSUME_ENGINE=$ED/index.js
  cp $APP/hammerspoon/plugins/natsume/enabled.json $APP/hammerspoon/plugins/natsume/feedback-table.json $NEW/input/
  if [ $FAST = 0 ]; then
    echo "━━ 数值：先全量对 JS（check verify，约 2 分钟）"
    $CHECK verify "$R" --shards 8 --node $C/compare/reference.js --out $W/results.txt > $W/verify.txt 2>&1 || { tail -30 $W/verify.txt; echo "Rust 和 JS 对不上，不能录"; exit 1; }
    grep -E "^合计" $W/verify.txt
  else
    echo "━━ 数值：--快，跳过全量 check verify（只在抽样帧上核对 JS）"; WHY="$WHY（--快：录前没跑全量 check verify）"
  fi
  node $C/compare/reference.js tasks "$R" $W/任务-js.json > /dev/null
  $NUM record "$R" $W/任务-js.json $W/数值 --js $C/compare/reference.js
  echo "━━ 播放：录 JS 日志（接口检查 + 随机 1..$N），录之前 Rust 要对得上"
  rec_js() {   # $1 = 播放 / 外壳, $2 = 名, 其余 = 生成脚本的参数
    local kind=$1 name=$2; shift 2
    local ref=$C/compare/play-reference.js; [ $kind = 外壳 ] && ref=$C/compare/shell-reference.js
    node $ref script $W/$kind-$name.脚本.json "$@" > /dev/null
    node $ref run "$R" $W/$kind-$name.脚本.json $W/$kind-$name.js.json > /dev/null
    local ok=1
    if [ $kind = 播放 ]; then $PLAY "$R" $W/$kind-$name.脚本.json $W/$kind-$name.rs.json $W/$kind-$name.js.json > $W/$kind-$name.txt 2>&1 || ok=0
    else $SHELL_ $W/shell.json "$R" $W/$kind-$name.脚本.json $W/$kind-$name.rs.json $W/$kind-$name.js.json > $W/$kind-$name.txt 2>&1 || ok=0; fi
    echo "  $name：$(grep -m1 '^对照' $W/$kind-$name.txt)"
    if [ $ok = 0 ]; then
      grep -m2 '^第' $W/$kind-$name.txt | sed 's/^/      /' || true
      [ $LOOSE = 1 ] || { echo "$name：Rust 和 JS 对不上，不能录（确认要先录 JS 的，加 --允许不同）"; exit 1; }
      KNOWN+=("$kind $name：$(grep -m1 '^第' $W/$kind-$name.txt | cut -c1-200)")
    fi
    node $T pack $W/$kind-$name.脚本.json $NEW/${KD[$kind]}/$name.script.json.br
    node $T pack $W/$kind-$name.js.json $NEW/${KD[$kind]}/$name.log.json.br
    # mount.js 写出的内部段（随机序列一般没有）：有就存，Rust 直接解析后比姿态
    if [ -s $W/$kind-$name.js.内部段.json ] && [ "$(node -e 'const c=require(process.argv[1]);process.stdout.write(String(Object.keys(c.clips||{}).length))' $W/$kind-$name.js.内部段.json)" != 0 ]; then
      $PLAY clips "$R" $W/$kind-$name.js.内部段.json > /dev/null || { [ $LOOSE = 1 ] || { echo "$name 内部段：Rust 和 JS 对不上，不能录"; exit 1; }; KNOWN+=("$kind $name 内部段"); }
      node $T pack $W/$kind-$name.js.内部段.json $NEW/${KD[$kind]}/$name.inner-segments.json.br
    fi
  }
  rec_js 播放 interface-check 接口检查
  for s in $(seq $N); do rec_js 播放 random-$s 随机 $s; done
  echo "━━ 外壳：录宿主页参考端的日志"
  node $C/compare/shell-reference.js config $W/shell.json > /dev/null
  cmp -s $W/shell.json $C/shell.json || echo "注意：宿主页抽出的外壳配置和 core/shell.json 不同；录用的是宿主页那份，比的时候用 core/shell.json"
  rec_js 外壳 interface-check 接口检查
  for s in $(seq $N); do rec_js 外壳 random-$s 随机 $s; done
  SRCNAME="JS 参考引擎"
else
  # ---- Rust 来源：输入（任务清单、序列脚本、内部段）用现有的标准结果，只换输出
  [ -f $STD/description.json ] || { echo "Rust 来源要在已有的标准结果上更新（任务清单、序列脚本从那里来）"; exit 2; }
  OLDN=$(node $T get $STD/description.json 随机序列数)
  [ $NSET = 1 ] || N=$OLDN
  [ $N -ge $OLDN ] || { echo "--随机 $N 比现有的 $OLDN 条少：不删已有的序列"; exit 2; }
  rec_rs() {   # $1 = 播放 / 外壳, $2 = 脚本.br
    local kind=$1 sp=$2 name
    name=${${sp:t}%.script.json.br}
    node $T unpack-contract $sp $W/$kind-$name.脚本.json
    if [ $kind = 播放 ]; then $PLAY "$R" $W/$kind-$name.脚本.json $W/$kind-$name.rs.json > /dev/null 2>&1
    else $SHELL_ $C/shell.json "$R" $W/$kind-$name.脚本.json $W/$kind-$name.rs.json > /dev/null 2>&1; fi
    cp $sp $NEW/${KD[$kind]}/
    node $T pack $W/$kind-$name.rs.json $NEW/${KD[$kind]}/$name.log.json.br
    if [ -f $STD/${KD[$kind]}/$name.inner-segments.json.br ]; then
      node $T unpack $STD/${KD[$kind]}/$name.inner-segments.json.br $W/c.json
      if $PLAY clips "$R" $W/c.json > /dev/null 2>&1; then cp $STD/${KD[$kind]}/$name.inner-segments.json.br $NEW/${KD[$kind]}/
      else echo "  $name 内部段：和现在的 Rust 对不上，只能由 JS 录，这次去掉（记进更新记录）"; WHY="$WHY；去掉 $kind $name 的内部段"; fi
    fi
    echo "  $kind $name：录了 Rust 日志"
  }
  if [ $ONLYSEQ = 1 ]; then
    # 只补序列：新序列要和已有的标准出自同一份资源、同一份外壳配置，不然标准结果是混的（原资源复现不了新日志，新资源又过不了比对）
    [ "$RSHA" = "$(node $T get $STD/description.json 资源sha256)" ] || { echo "--只加序列：资源不是录标准时那份（sha256 $RSHA）；换资源要整体 --更新"; exit 2; }
    [ "$(node $T sha $C/shell.json)" = "$(node $T get $STD/description.json 外壳配置sha256)" ] || { echo "--只加序列：core/shell.json 和录标准时不同；改了外壳配置要整体 --更新"; exit 2; }
    # 输入、数值、已有的序列原样搬过去
    cp $STD/input/enabled.json $STD/input/feedback-table.json $NEW/input/
    cp $STD/numeric/*.br $NEW/numeric/
    cp $STD/play/* $NEW/play/
    cp $STD/shell/* $NEW/shell/
    pin $NEW/input
  else
    cp $APP/hammerspoon/plugins/natsume/enabled.json $APP/hammerspoon/plugins/natsume/feedback-table.json $NEW/input/
    pin $NEW/input
    node $T unpack $STD/numeric/tasks.json.br $W/任务.json
    $NUM record "$R" $W/任务.json $W/数值
    for sp in $STD/play/*.script.json.br; do rec_rs 播放 $sp; done
    for sp in $STD/shell/*.script.json.br; do rec_rs 外壳 $sp; done
  fi
  # 缺的随机序列（种子 1..N 里标准结果还没有的）：compare/sequence.js 生成脚本，录现在 Rust 的日志
  ADDED=()
  mkdir -p $W/新脚本
  for kind in 播放 外壳; do
    for s in $(seq $N); do
      [ -f $STD/${KD[$kind]}/random-$s.script.json.br ] && continue
      node $C/compare/sequence.js $kind $W/新脚本/$kind-随机-$s.json 随机 $s > /dev/null
      mkdir -p $W/新脚本/$kind
      node $T pack $W/新脚本/$kind-随机-$s.json $W/新脚本/$kind/random-$s.script.json.br
      rec_rs $kind $W/新脚本/$kind/random-$s.script.json.br
      ADDED+=("$kind random-$s")
    done
  done
  [ ${#ADDED[@]} -gt 0 ] && WHY="$WHY（补随机序列 ${#ADDED[@]} 条：脚本由 compare/sequence.js 生成，日志是录时 Rust 的输出——固定 Rust 现状，不是 JS 的答案）"
  SRCNAME="Rust"
fi
[ $ONLYSEQ = 1 ] || for f in 任务.json:tasks.json 指纹.bin:fingerprint.bin 抽样.json:sampling.json; do node $T pack $W/数值/${f%%:*} $NEW/numeric/${f#*:}.br; done

# ---- description.json、changelog.md，换进 golden/
if [ -n "$REGRESS_GIT" ]; then GIT=$REGRESS_GIT
else
  GIT=$(git -C $C rev-parse --short HEAD 2>/dev/null || echo "?")
  [ -n "$(git -C $C status --porcelain -- $C/src $C/compare $APP/hammerspoon/plugins/动作引擎 $APP/hammerspoon/plugins/natsume/enabled.json $APP/hammerspoon/plugins/natsume/feedback-table.json 2>/dev/null | grep -v golden)" ] && GIT="$GIT（工作区有未提交的改动）"
fi
NOW=$(date "+%Y-%m-%d %H:%M")
PACK_ROOT=${REGRESS_APP:-$APP}
PACK_ID=${R#"$PACK_ROOT/"}
if [ $ONLYSEQ = 1 ]; then
  # 只补序列：description.json 的录于 / 来源 / 数值都还是原来那次的，只改条数，另记一笔
  cp $STD/description.json $NEW/description.json
  node $T meta $NEW/description.json "随机序列数=$N" \
    "序列补录=$(node -e 'const [t,g,why,...a]=process.argv.slice(1);process.stdout.write(JSON.stringify({录于:t,git:g,来源:"Rust",项目:a,理由:why}))' -- "$NOW" "$GIT" "$WHY" "${ADDED[@]}")"
else
  node $T meta $NEW/description.json "录于=$NOW" "git=$GIT" "来源=$SRCNAME" "资源=$PACK_ID" "资源sha256=$RSHA" "资源字节=$(wc -c < "$R" | tr -d ' ')" \
    "外壳配置sha256=$(node $T sha $C/shell.json)" "随机序列数=$N" "node=$(node -v)" "理由=$WHY" \
    "已知不同=$(node -e 'process.stdout.write(JSON.stringify(process.argv.slice(1)))' -- "${KNOWN[@]}")"
fi
[ -f $STD/changelog.md ] && cp $STD/changelog.md $NEW/ || printf '# 标准结果更新记录\n\n每次 `compare/regress.sh --更新` 追加一条；提交信息里写同样的理由。\n\n' > $NEW/changelog.md
echo "- $NOW · git $GIT · 来源 $SRCNAME · 随机 $N 条 · $WHY" >> $NEW/changelog.md
rm -rf $OUT.new && cp -R $NEW $OUT.new && rm -rf $OUT && mv $OUT.new $OUT
echo "━━ 标准结果写进 $OUT（$(du -sh $OUT | cut -f1)，用时 $(( $(date +%s) - started )) 秒）"
echo "提交时在提交信息里写上理由：$WHY"
