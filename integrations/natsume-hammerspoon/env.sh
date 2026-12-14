#!/bin/zsh
# 夏目语音要的、不在这个仓库里的本机环境（11-08 用户：自定义配置做到开箱即用，一键同步与安装）。
# 由集成目录的 install.sh 调用，也可以在集成目录单独运行 zsh env.sh。
# 每一项都是「有了就不动」，可以反复跑；中途停掉再跑接着补，结果一样（11-08 用户：安装脚本要幂等）——
# 判断「有了」看的是完整不完整（不是文件夹在不在）：模型先解到临时文件夹、齐了才挪到正式位置；验证通过才把旧目录备份到 .没装完-*
#   1 natsume 项目（识别服务的 Python 环境在它的 .venv 里）：优先用本机设置或 NATSUME_ROOT，没有就按常用位置找
#   2 虚拟环境：没有就 uv sync；再补夏目口令需要的包，包括给本机自定义唤醒词转拼音的 pypinyin
#   3 本机模型（~/Library/Caches/zhimo-natsume）：唤醒词、SenseVoice、声纹，从 sherpa-onnx 官方发布页下载；
#     Whisper 由用户在夏目设置「语音口令」页下载
#   4 密钥（登录钥匙串，账户 hammerspoon）：缺的问你要不要现在填（不回显、不进命令行）；不在命令行里跑时只列出来
#   5 Hammerspoon：开着就重载，没开就打开
# 不管的：声纹（每台 Mac、每个麦克风自己录，夏目设置「语音口令」页）、系统权限（装机.sh 最后列出来）。
set -uo pipefail
CACHE=$HOME/Library/Caches/zhimo-natsume
HERE=${0:A:h}
locations="$HERE/hammerspoon/core/natsume-locations.txt"
[[ -r $locations ]] || { echo "找不到夏目项目的候选路径：$locations"; exit 1; }
# 本机设置（zhimo.natsumeRoot）在哪个应用的偏好域里：bundle id 不写死（PRO-713）。ZHIMO_BUNDLE_ID 优先，
# 否则读 Lua 那边兜底用的同一份 core/bundle-id.txt（core/appid.lua 也读它）；都没有就不读本机设置，只看 NATSUME_ROOT 和候选路径。
bundle_id=${ZHIMO_BUNDLE_ID:-}
[[ -n $bundle_id ]] || { [[ -r $HERE/hammerspoon/core/bundle-id.txt ]] && read -r bundle_id < "$HERE/hammerspoon/core/bundle-id.txt"; } 2>/dev/null
natsume_setting() { [[ -n $bundle_id ]] && defaults read "$bundle_id" zhimo.natsumeRoot 2>/dev/null; }
natsume_root() {
  local candidate dir first=''
  for candidate in "$(natsume_setting)" "${NATSUME_ROOT:-}"; do
    [[ $candidate == '~' || $candidate == '~/'* ]] && candidate=$HOME${candidate#'~'}
    [[ $candidate == /* ]] || continue
    while [[ $candidate != / && $candidate == */ ]]; do candidate=${candidate%/}; done
    print -r -- "$candidate"
    return
  done
  while IFS= read -r dir; do
    [[ -n $dir ]] || continue
    [[ -n $first ]] || first="$HOME$dir"
    if [[ -x $HOME$dir/.venv/bin/python ]]; then print -r -- "$HOME$dir"; return; fi
  done < <(cat "$locations"; cat "$HOME/.local/state/纸墨/偏好/private-locations.txt" 2>/dev/null)   # 公开的在前、私人的接在后（PRO-742，和 core/paths.lua 同一个顺序）
  print -r -- "$first"
}
NATSUME=$(natsume_root)
[[ -n $NATSUME ]] || { echo "没有可用的夏目项目路径"; exit 1; }
PY=$NATSUME/.venv/bin/python
REL=${ZHIMO_MODEL_BASE:-https://github.com/k2-fsa/sherpa-onnx/releases/download}   # 测试时指到本地
warn=()
say()  { echo "  $*"; }
# 久的活（uv、下载）输出直接给屏幕：装机.sh 把输出经 tee 进日志，不是屏幕时 uv、curl、下载都不画进度条（11-08 用户要看得到进度）
TTY=/dev/tty; { : >$TTY; } 2>/dev/null || TTY=/dev/stderr   # 真打开一次试：没有命令行（后台跑）时 /dev/tty 看着能写、其实打不开
note() { warn+="$1"; echo "  注意  $1"; }

# ---------------------------------------------------------------- 1 natsume 项目
if [[ -x $PY || -f $NATSUME/pyproject.toml ]]; then
  say "natsume 项目在：$NATSUME"
elif [[ -e $NATSUME || -L $NATSUME ]]; then
  note "目录已存在但找不到夏目项目：$NATSUME。请确认本机路径设置"
elif [[ -z ${NATSUME_REPO:-} ]]; then
  note "请设置 NATSUME_REPO 为语音服务仓库，或把现有检出配置为 natsumeRoot"
elif command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  say "拉 natsume 项目到 $NATSUME"
  mkdir -p ${NATSUME:h}
  gh repo clone "$NATSUME_REPO" "$NATSUME" >$TTY 2>&1 </dev/null || note "natsume 项目没拉下来，看上面的报错"
else
  note "没登录 GitHub 命令行，natsume 项目没拉：gh auth login 后再跑一次"
fi

# ---------------------------------------------------------------- 2 虚拟环境
# 口令识别的包都能 import 才算装好；pypinyin 给本机词表里的自定义唤醒词使用。
# 没有 Python 或上次 uv sync 没跑完就先 uv sync，再补缺的包，验过了写记号。
OKMARK=$NATSUME/.venv/.纸墨-齐了
pyok() { [[ -x $PY ]] && $PY -c "import sherpa_onnx, mlx_whisper, numpy, pypinyin" 2>/dev/null; }
if pyok; then
  say "Python 包齐了（sherpa-onnx、mlx-whisper、numpy、pypinyin）"
  [[ -f $OKMARK ]] || touch "$OKMARK"
elif [[ -d $NATSUME ]]; then
  if ! command -v uv >/dev/null; then note "没有 uv（Brewfile 里有，装机.sh 的 brew 一步会装）"
  else
    if [[ ! -x $PY || ! -f $OKMARK ]]; then
      say "建 natsume 的虚拟环境（uv sync，$(date +%H:%M:%S) 开始）"
      (cd "$NATSUME" && uv sync >$TTY 2>&1 </dev/null) || note "uv sync 出错，看上面的输出"
    fi
    if [[ -x $PY ]]; then
      say "补装 sherpa-onnx、mlx-whisper、numpy、pypinyin"
      uv pip install --python "$PY" sherpa-onnx mlx-whisper numpy pypinyin >$TTY 2>&1 </dev/null || note "Python 包没装上，看上面的输出"
    fi
    if pyok; then touch "$OKMARK"; say "Python 包齐了"; else note "Python 环境还不齐，再跑一次试试"; fi
  fi
fi

# ---------------------------------------------------------------- 3 模型
models="$HERE/hammerspoon/plugins/natsume-listen"
for kind in kws asr; do
  python3 -Bu "$models/repair_model.py" "$CACHE" "$kind" "$REL" "$HERE/download-model.sh" 2>$TTY ||
    note "$kind 模型修复失败。原目录和下载进度保留，再跑一次可重试"
done
VP=$CACHE/speaker/campplus_zh_en_advanced.onnx
if [[ -f $VP ]]; then say "模型在：speaker/${VP:t}"
else
  say "下载声纹模型（约 28MB；断了会接着下）"
  mkdir -p "$CACHE/speaker"
  zsh "$HERE/download-model.sh" "$REL/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx" "$VP" 2>$TTY || note "声纹模型没下完（网络？）。已经下的留着，再跑一次接着下"
fi
# ---------------------------------------------------------------- 4 密钥
missing=()
NOKEY=$HOME/.local/state/纸墨备份/不填的密钥.txt
for pair in "deepseek-api:DeepSeek（问大模型、聊天、口令）" "fish-audio:Fish Audio（夏目的声音）" "soniox-api:Soniox（在线识别，可以不填）"; do
  svc=${pair%%:*} label=${pair#*:}
  security find-generic-password -s "$svc" -a hammerspoon >/dev/null 2>&1 && { say "密钥在：$svc"; continue; }
  # 说过不填的（记在本机）不再问（11-12：Soniox 选了不填，每次跑都再问一遍）
  if [[ -f $NOKEY ]] && grep -qxF "$svc" "$NOKEY"; then say "不填：$svc（你说过不填；要填在夏目设置「密钥」页）"; continue; fi
  if [[ -t 0 ]]; then
    printf "  缺 %s 的密钥，现在填吗？[y/N] " "$label"
    read -r yn
    if [[ $yn != [yY]* ]]; then
      mkdir -p "${NOKEY:h}"; echo "$svc" >> "$NOKEY"; say "记下了，以后不再问"; continue
    fi
    if true; then
      echo "  粘贴密钥按回车（不显示），系统会再让你粘贴一次确认："
      # -w 放最后、不给值：security 自己提示输入，密钥不出现在命令行和进程列表里
      security add-generic-password -s "$svc" -a hammerspoon -U -w && { say "存好了：$svc"; continue; }
    fi
  fi
  missing+=$svc
done
(( ${#missing} )) && note "钥匙串里还缺：${(j:、:)missing}。以后在夏目设置「密钥」页填，或者在命令行里再跑一次这个脚本"

# 插件工坊默认叫 Claude Code 写插件（dev-tools.json）：没有 claude 命令时提一句
command -v claude >/dev/null || [[ -x $HOME/.local/bin/claude ]] || note "没有 claude 命令：夏目的插件工坊默认用它做新插件（也可以在夏目设置「插件」页换成 Codex / DeepSeek Harness）"

# ---------------------------------------------------------------- 5 Hammerspoon（ZHIMO_NO_RELOAD=1 时不动：在用着的这台上试跑时）
if [[ -n ${ZHIMO_NO_RELOAD:-} ]]; then
  say "不重载 Hammerspoon（ZHIMO_NO_RELOAD）"
elif pgrep -xq Hammerspoon; then
  if command -v hs >/dev/null; then
    # Hammerspoon 刚起来、正忙时 hs 命令会连不上（11-12 另一台报「没连上」）：隔几秒再试，最多 4 回
    say "重载 Hammerspoon"
    okr=0
    for n in 1 2 3 4; do
      timeout 10 hs -c 'hs.timer.doAfter(0.5, hs.reload)' </dev/null >/dev/null 2>&1 && { okr=1; break; }
      sleep 3
    done
    (( okr )) || note "hs 命令一直没连上 Hammerspoon，自己点菜单栏的 Reload Config"
  else note "还没有 hs 命令（Hammerspoon 起来一次会自己装）：这次自己点菜单栏的 Reload Config"; fi
elif [[ -d /Applications/Hammerspoon.app ]]; then
  say "打开 Hammerspoon"
  open -a Hammerspoon
fi

if (( ${#warn} )); then echo "  夏目环境有 ${#warn} 处要看：上面「注意」那几行"; else echo "  夏目环境齐了"; fi
exit 0
