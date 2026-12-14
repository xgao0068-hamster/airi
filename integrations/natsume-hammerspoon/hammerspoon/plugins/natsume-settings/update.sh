#!/bin/zsh
# 夏目设置「检查更新并更新」（11-08 用户：按一个按钮就自动检查更新并更新）。分两段：
#
# 一、设置（#145）：settings.json、voice-vocabulary.json、context-menu.json 放在 GitHub 的 prefs 分支，检出在 ~/.local/state/纸墨/偏好（同一个仓库的 git worktree）。
#     和代码分开走：开发机在 dev、别的机器在 main，设置都在 prefs 上互通，永远不推 main / dev。
#   - 这台改了的先提交，和 GitHub 上的 prefs 按项三方合并（merge_settings.py，经 merge.zhimo-prefs 注入），再推上去；「设置结果」供面板和装机汇总，「发布」行说明原因
#   - 同一项两台都改了：输出「冲突」行、「冲突签名」行和「结果 冲突」，什么都不动；面板选「保留这台的」/「用 GitHub 上的」后
#     带 --prefer ours|theirs --签名 <那一批的签名> 再跑。这次的冲突和签名对不上（用户看列表时别的 Mac 又改了）就不落盘，
#     列出新的一批让用户再选（#145 Mac 验收：原来会把没显示过的新冲突也按这台的覆盖掉）
#   - 第一次（这台还没有偏好目录）：把代码树里旧位置的三个文件按项合进 GitHub 上的 prefs（base 取这台上次和上游一致的版本，落后的机器不会把别人的改动改回去），
#     建检出、提交、推，输出「设置迁移」（面板提示整体重载一次，之后 Hammerspoon 读新位置）。旧文件先不动
#   - 以后旧位置的文件又被改了（重载之前面板写到旧位置的），照样合进来；Hammerspoon 已经在读新位置（有 偏好.在用 记号）时，旧文件备份后还原
#   - 拉下来改了哪个文件输出「设置改了 <文件名>」，面板直接重读，不重载
#   - 这一段出别的问题（GitHub 上没有 prefs、没网、JSON 不对、推不上）单独报告设置结果，代码那段照常
#   - 测试：设了 ZHIMO_ROOT 没设 ZHIMO_PREFS 时整段跳过；偏好目录不是这个仓库的检出时也跳过
#
# 二、代码：更新 fork，快进私有检出的 main。预发只更新到切换时指定的 fork dev 提交。
# 只做不会伤到别人改动的事，做不了就停下、说原因（面板显示）：
#   - 别的 git 在跑、仓库停在没做完的合并 / 变基、日用检出不在 main 上：不动
#   - GitHub 上改到的文件，这台正好有没提交的改动或同名的未跟踪文件：不动（列出是哪几个）
#   - 两边都有新提交（分叉）：先在内存里试合并（git merge-tree），有冲突不动；没冲突才 git merge（不变基、不 stash、不 reset）
#   - 不推送（这台的代码提交留给各会话用 提交.sh 推）
# Git、素材、构建分阶段完成。记录保留到面板确认生效，准备失败时可在同一个提交重试。
# 记录两份：zhimo-update-pending（从哪个提交更新过来）、zhimo-update-assets（这次从 LFS 指针补成实体的素材，一行一个路径）。
# Git 已追平、只补了素材（#146）也建这两份，校验、重载没成功时下次点照样重做，面板 --ack 确认后才一起删掉。
#
#   zsh update.sh                    两段都跑
#   zsh update.sh --prefer ours|theirs --签名 <签名>   设置冲突时按选的那边合（签名是上次列表的「冲突签名」）
#   zsh update.sh --面板结果 <本次临时文件> [--prefer …]   进度走 stdout，完整结果写文件
#   zsh update.sh --只设置            只跑设置那段（装机.sh 用）
#   zsh update.sh --ack <从> <到>      面板确认生效
set -uo pipefail
progress_fd=1
if [[ ${1:-} == --面板结果 ]]; then
  [[ -f ${2:-} && ! -L $2 && ! -s $2 ]] || exit 1
  exec {progress_fd}>&1
  exec > "$2" || exit 1
  shift 2
fi
进度() { print -r -u "$progress_fd" -- "进度 $1"; }
source "${0:A:h:h:h:h}/lifecycle.zsh"
ROOT=${NATSUME_CODE_REPO:-${integration:h:h}}
PREFS_REPO=$(prefs_checkout)
pin=
if [[ -f $state_dir/pre-release && -f $code_marker && $(<"$code_marker") == ${ROOT:A} ]]; then
  pin=$(<"$state_dir/pre-release")
fi
g() { git -C "$ROOT" -c core.quotepath=false "$@"; }
sg() { git -C "$PREFS_REPO" -c core.quotepath=false "$@"; }
# 退出码：0 为完成，1 为代码准备失败，2 为设置未同步。
prefs_result=
prefs_rc=0
代码结束() {
  if [[ -n $prefs_result ]]; then print -r -- "代码结果 $1"
  else print -r -- "结果 $1"; fi
  exit "${2:-$prefs_rc}"
}
没更新() { 代码结束 "没更新 $1"; }
同步未开始() {
  print -r -- "发布 $1"
  print "设置结果 失败"
  exit 2
}

commit_ok() { [[ $1 == [a-f0-9]## ]] && (( ${#1} == 40 )); }
setopt extendedglob
# Use the same defaults lookup as switch.sh before setting the update tools' PATH.
if [[ -n $pin ]]; then
  test_machine && commit_ok "$pin" || 没更新 "预发提交只供指定测试机使用"
fi
export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin GIT_TERMINAL_PROMPT=0 LC_ALL=en_US.UTF-8 GIT_LFS_SKIP_SMUDGE=1

[[ ! -f $integration/.test-prefs/.assets-root ]] || 没更新 "测试工作树使用隔离偏好，更新请用日用检出"
if [[ ${1:-} != --只设置 ]]; then
  git_root "$ROOT" || {
    [[ ${1:-} != --ack ]] || exit 1
    没更新 "找不到 fork 的 Git 检出"
  }
  G=$(g rev-parse --absolute-git-dir) || exit 1
else
  G=
fi
pending="$G/zhimo-update-pending"
assets="$G/zhimo-update-assets"
private_pending="$G/natsume-update-private"
if [[ ${1:-} == --ack ]]; then
  if (( $# == 3 )) && commit_ok "$2" && commit_ok "$3" &&
      [[ -f $pending && $(<"$pending") == "$2" && $(g rev-parse HEAD) == "$3" ]]; then
    rm -f -- "$pending" "$assets" "$private_pending"
    exit $?
  fi
  exit 1
fi
prefer= only_prefs=0 want_sig=
while (( $# )); do
  case $1 in
    --prefer) [[ ${2:-} == (ours|theirs) ]] || 没更新 "--prefer 只能是 ours 或 theirs"; prefer=$2; shift 2 ;;
    --签名) [[ ${2:-} == [0-9]##-[0-9]## ]] || 没更新 "--签名 格式不对"; want_sig=$2; shift 2 ;;
    --只设置) only_prefs=1; shift ;;
    *) 没更新 "不认识的参数 $1" ;;
  esac
done

# 原子写一份记录：save_record 文件 内容…（每个内容一行）
save_record() {
  local file=$1 stage; shift
  stage=$(mktemp "$file.XXXXXXXX") || return 1
  if ! print -rl -- "$@" > "$stage" || ! mv -f -- "$stage" "$file"; then
    rm -f -- "$stage"
    return 1
  fi
}

# ================================================================ 一、设置（prefs 分支）
HS="Hammerspoon-界面设计/hammerspoon"
PREFS_FILES=(settings.json voice-vocabulary.json context-menu.json)
typeset -A LEGACY OLD_NAME
LEGACY=(settings.json "$HS/settings.json" voice-vocabulary.json "$HS/plugins/natsume-listen/voice-vocabulary.json" context-menu.json "$HS/plugins/natsume-desktop/context-menu.json")
OLD_NAME=(settings.json 设置.json voice-vocabulary.json 语音词表.json context-menu.json 右键菜单.json) # rename:keep-legacy
if [[ -n ${ZHIMO_PREFS:-} ]]; then PD=$ZHIMO_PREFS
elif [[ -n ${ZHIMO_ROOT:-} ]]; then PD=          # 测试副本：不碰这台真的设置
else PD=$HOME/.local/state/纸墨/偏好; fi          # 和 core/paths.lua 的 P.prefsDir 一致（paths_spec 核对）
MERGER=${0:A:h}/merge_settings.py
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/zhimo-prefs.XXXXXXXX") || {
  (( only_prefs )) && 同步未开始 "建不了临时目录"
  没更新 "建不了临时目录"
}
trap 'rm -rf -- "$TMPD"' EXIT
export ZHIMO_PREFS_REPORT=$TMPD/冲突 ZHIMO_PREFS_PREFER=$prefer
pg() { git -C "$PD" -c core.quotepath=false "$@"; }
pm() { pg -c core.attributesFile="$TMPD/prefs-attributes" -c merge.zhimo-prefs.name=夏目共享偏好按项合并 -c merge.zhimo-prefs.driver="python3 -I ${(q)MERGER} %O %A %B %P" "$@"; }
发布() { print -r -- "发布 $1"; }
# 原始 stderr 可能含仓库地址、账号或本机路径。只把认得的 Git/SSH 原因写入面板协议。
远端失败摘要() {
  local err=${(L)1} rc=$2 reason origin port_hint=""
  case $err in
    *'host key verification failed'*|*'remote host identification has changed'*)
      print -r -- "SSH 主机公钥校验失败，请先核对服务端公布的公钥指纹"; return ;;
    *'permission denied (publickey'*)
      print -r -- "SSH 公钥认证失败（Permission denied），请检查这个仓库使用的 SSH 身份"; return ;;
    *'authentication failed'*|*'invalid username or token'*|*'invalid username or password'*|*'could not read username'*'terminal prompts disabled'*)
      print -r -- "Git 凭据认证失败，请检查这个仓库使用的登录凭据"; return ;;
    *"couldn't find remote ref prefs"*)
      print -r -- "远端还没有设置分支（prefs）"; return ;;
    *'could not resolve host'*)
      print -r -- "远端主机名解析失败，请检查 DNS 和网络后重试"; return ;;
    *'connection closed'*) reason="连接被关闭" ;;
    *'timed out'*) reason="连接超时" ;;
    *'connection reset'*) reason="连接被重置" ;;
    *'connection refused'*) reason="连接被拒绝" ;;
    *'does not appear to be a git repository'*|*'repository not found'*)
      print -r -- "找不到远端仓库，请核对 origin 的地址和仓库访问权限"; return ;;
    *) print -r -- "Git 访问远端失败（退出码 $rc），请在仓库里用 git ls-remote origin 查看详情"; return ;;
  esac
  # 只给 GitHub SSH 22 的连接故障提示 443；同一仓库可以为 push 单设地址。
  local git_call=${4:-sg}
  if [[ ${3:-} == push ]]; then origin=$("$git_call" remote get-url --push origin 2>/dev/null)
  else origin=$("$git_call" remote get-url origin 2>/dev/null); fi
  case ${(L)origin} in
    git@github.com:*|github.com:*|ssh://git@github.com/*|ssh://git@github.com:22/*|ssh://github.com/*|ssh://github.com:22/*)
      if [[ $err =~ 'port 22([^0-9]|$)' ]]; then
        port_hint="SSH 22 端口${reason}。"
      elif [[ ! $err =~ 'port [0-9]+' ]]; then
        port_hint="SSH ${reason}。若当前走 22 端口，"
      fi
      if [[ -n $port_hint ]]; then
        # URL 显式指定端口时，Git 的 -p 22 优先于 SSH 的 Port 配置。
        # 只改本仓库的传输端口，保留原始 origin 和匹配 SSH 身份的主机名。
        local rewrite="" prefix
        if [[ ${(L)origin} == ssh://*:22/* ]]; then
          prefix=${origin%%:22/*}
          rewrite="地址显式指定了 22 端口，先在本仓库执行 git config --local --add url.\"${prefix}:443/\".insteadOf \"${prefix}:22/\"。"
        fi
        print -r -- "${port_hint}${rewrite}保留 origin 和原 SSH 身份，在现有 Host github.com 配置中设 HostName ssh.github.com、Port 443。核对 GitHub 官方主机公钥指纹后，用 git ls-remote origin 验证，再点更新"
        return
      fi ;;
  esac
  print -r -- "远端${reason}，请检查网络或代理是否允许连接，再点更新"
}
设置失败() { prefs_result=失败; 发布 "$1"; }
设置已同步() { [[ $prefs_result == 无变化 ]] && prefs_result=已同步; return 0; }
json_ok() { python3 -I -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$1" 2>/dev/null; }
# 这一批冲突的签名：报告排好序求校验和（两边的值也算进去）
冲突签名() { sort -- "$ZHIMO_PREFS_REPORT" | cksum | awk '{ print $1 "-" $2 }' }
# 报告里有冲突时：带了 --prefer、而且就是用户看过的那一批（签名对得上）才往下走（驱动已经按选的那边合了）；
# 否则列出这一批、给签名，停下，什么都不落盘
有冲突就停() {
  [[ -s $ZHIMO_PREFS_REPORT ]] || return 0
  local now=$(冲突签名)
  [[ -n $prefer && $now == $want_sig ]] && return 0
  while IFS=$'\t' read -r f key mine theirs; do print -r -- "冲突 ${f:t}"$'\t'"$key"$'\t'"$mine"$'\t'"$theirs"; done < "$ZHIMO_PREFS_REPORT"
  print -r -- "冲突签名 $now"
  print "设置结果 冲突"
  print "结果 冲突"
  exit 2
}
fp() { [[ -f $1 ]] && cksum < "$1" || print 无; }   # 文件指纹：比较拉之前和之后

# 旧位置（代码树里）的文件合进偏好：合到临时文件里，全部成功才返回 0；冲突时报告并停下。
# 用法：合旧文件 <取 theirs 的方式：ref:<提交> 或 dir:<目录>> <是不是第一次>；结果写在 $TMPD/合好/<文件名>，
#   名单：imported（这次合进去的）、known（这次合的，加上内容和上次导入时一样、早就合过的）
# base（「这台上次和大家一致的样子」）：
#   第一次：prefs 是照 .种子来源 那个 main 提交建的；这台有那个提交时就用它（种子之后才提交进 main / dev 的设置改动算这台的，不会丢），
#           没有（这台比种子还旧）时用这台和上游的分叉点
#   以后：上次导入时旧文件的样子（.git/zhimo-prefs-imported/<文件>）；没有存档用 HEAD 里的
合旧文件() {
  local src=$1 first=$2 f lp base_rev cur seed arch
  imported=() known=()
  : > "$ZHIMO_PREFS_REPORT"
  if (( first )); then
    seed=$(sg show "${src#ref:}:.种子来源" 2>/dev/null | head -1)
    if commit_ok "$seed" && sg cat-file -e "$seed^{commit}" 2>/dev/null; then base_rev=$(sg merge-base HEAD "$seed" 2>/dev/null); fi
    if [[ -z ${base_rev:-} ]]; then
      cur=$(sg symbolic-ref -q --short HEAD)
      base_rev=$( [[ -n $cur ]] && sg merge-base HEAD "origin/$cur" 2>/dev/null || sg rev-parse HEAD )
    fi
  fi
  mkdir -p "$TMPD/合好"
  for f in $PREFS_FILES; do
    lp=${LEGACY[$f]} arch=$PREFS_GIT/zhimo-prefs-imported/$f
    [[ -f $PREFS_REPO/$lp ]] || continue
    if (( first )); then
      sg show "$base_rev:$lp" > "$TMPD/base" 2>/dev/null ||
        sg show "$base_rev:${lp:h}/${OLD_NAME[$f]}" > "$TMPD/base" 2>/dev/null || : > "$TMPD/base"
    else
      # 以后：有存档（导入过）就只和存档比，不看 git 脏不脏——改回已提交的值时文件是干净的，也是一次改动（#145 Mac 验收）；
      # 和存档一样的早就合过了，不再合（不然每次都当成新改动）。没有存档时只管又被改过的旧文件，base 用 HEAD 里的
      if [[ -f $arch ]]; then
        if cmp -s -- "$arch" "$PREFS_REPO/$lp"; then known+=$f; continue; fi
        cp -- "$arch" "$TMPD/base"
      else
        [[ -n $(sg status --porcelain -- "$lp" 2>/dev/null) ]] || continue
        sg show "HEAD:$lp" > "$TMPD/base" 2>/dev/null || : > "$TMPD/base"
      fi
    fi
    json_ok "$PREFS_REPO/$lp" || { 设置失败 "旧位置的 $f 不是合法的 JSON，没导入"; continue; }
    cp -- "$PREFS_REPO/$lp" "$TMPD/合好/$f"
    if [[ $src == ref:* ]]; then
      sg show "${src#ref:}:$f" > "$TMPD/theirs" 2>/dev/null ||
        sg show "${src#ref:}:${OLD_NAME[$f]}" > "$TMPD/theirs" 2>/dev/null || : > "$TMPD/theirs"
    else
      local dir=${src#dir:} from
      from=$dir/$f
      [[ -e $from ]] || from=$dir/${OLD_NAME[$f]}
      cp -- "$from" "$TMPD/theirs" 2>/dev/null || : > "$TMPD/theirs"
    fi
    if ! python3 -I "$MERGER" "$TMPD/base" "$TMPD/合好/$f" "$TMPD/theirs" "$f"; then
      [[ -s $ZHIMO_PREFS_REPORT ]] || { 设置失败 "旧位置的 $f 合不进设置，没导入"; continue; }
    fi
    imported+=$f known+=$f
  done
  有冲突就停
}
# 合好的写进偏好目录，旧文件这次的样子存档（下次比对用）
写进偏好() {
  local f
  mkdir -p "$PREFS_GIT/zhimo-prefs-imported" || return 1
  for f in $imported; do
    cp -- "$TMPD/合好/$f" "$PD/$f" && cp -- "$PREFS_REPO/${LEGACY[$f]}" "$PREFS_GIT/zhimo-prefs-imported/$f" || return 1
  done
}

# hs.fs.lock 和 zsystem flock 都用 fcntl。锁文件不随设置检出创建或替换。
设置加锁() {
  mkdir -p "${PD:h}" && : >> "$PD.设置锁" && zmodload zsh/system &&
    zsystem flock -t 0 -f settings_fd "$PD.设置锁"
}
设置解锁() {
  [[ -z $settings_fd ]] || zsystem flock -u $settings_fd
  settings_fd=
}

复制新名() {
  local source=$1 target=$2 stage
  if stage=$(mktemp "$target.XXXXXXXX") &&
    cp -- "$source" "$stage" && mv -- "$stage" "$target"; then return 0; fi
  [[ -z $stage ]] || rm -f -- "$stage"
  return 1
}

提交新名() {
  local f dirty
  local mine=()
  for f in $PREFS_FILES; do
    [[ -f $PD/$f ]] || continue
    dirty=$(pg status --porcelain -- "$f") || return 1
    [[ -n $dirty ]] || continue
    if ! json_ok "$PD/$f"; then
      设置失败 "$f 不是合法的 JSON，先改好（或在设置面板里再存一次），这次没发布它"
      continue
    fi
    mine+=$f
  done
  if (( ${#mine} )); then
    pg add -- $mine && pg commit -q -m "同步夏目偏好：${(j:、:)mine}" -- $mine >/dev/null 2>&1
  fi
}

# 拉到旧版写的提交时，把旧名文件在这次合并中新到的差异转到新名。
# 先在临时树中试合；旧名保留 Git 拉下来的内容，迁移本身只暂存新名。
合偏好分支() {
  local base tree trial f old copied
  local carried=()
  base=$(pg merge-base HEAD origin/prefs) || { 设置失败 "找不到设置分支的共同版本"; return 1; }
  export ZHIMO_PREFS_ADD_BASE=$TMPD/add-base
  mkdir -p "$ZHIMO_PREFS_ADD_BASE" "$TMPD/carried" || { 设置失败 "建不了设置试合并目录"; return 1; }
  for f in $PREFS_FILES; do
    pg show "$base:${OLD_NAME[$f]}" > "$ZHIMO_PREFS_ADD_BASE/$f" 2>/dev/null || rm -f -- "$ZHIMO_PREFS_ADD_BASE/$f"
  done
  : > "$ZHIMO_PREFS_REPORT"
  if ! trial=$(pm merge-tree --write-tree --name-only HEAD origin/prefs 2>/dev/null); then
    有冲突就停
    设置失败 "设置两边改到了同一处，自动合不了，这次没同步设置"
    return 1
  fi
  tree=${trial%%$'\n'*}
  for f in $PREFS_FILES; do
    old=${OLD_NAME[$f]}
    pg show "HEAD:$old" > "$TMPD/base" 2>/dev/null || continue
    pg show "$tree:$old" > "$TMPD/theirs" 2>/dev/null || continue
    cmp -s -- "$TMPD/base" "$TMPD/theirs" && continue
    pg show "$tree:$f" > "$TMPD/carried/$f" 2>/dev/null || continue
    if python3 -I "$MERGER" "$TMPD/base" "$TMPD/carried/$f" "$TMPD/theirs" "$f"; then
      carried+=$f
    elif [[ -n $prefer || ! -s $ZHIMO_PREFS_REPORT ]]; then
      设置失败 "旧名 $old 的改动合不进 $f"
      return 1
    fi
  done
  有冲突就停
  if (( ${#carried} )); then
    # 合并提交同时记录旧版提交和对应的新名差异，重试时不会重复导入。
    if pm merge -q --no-ff --no-commit origin/prefs >/dev/null 2>&1; then
      copied=1
      for f in $carried; do
        复制新名 "$TMPD/carried/$f" "$PD/$f" && pg add -- "$f" || { copied=0; break; }
      done
      if (( copied )) && pg commit -q -m "合并偏好并同步旧名改动"; then
        return 0
      fi
    fi
  elif pm merge -q --no-edit -m "合并别的 Mac 改的设置" origin/prefs >/dev/null 2>&1; then
    return 0
  fi
  pg merge --abort 2>/dev/null
  设置失败 "设置合并没成功，已经退回"
  return 1
}

设置段() {
  [[ -n $PD ]] || return 0
  if ! git_root "$PREFS_REPO"; then
    设置失败 "找不到共享偏好所属的 Git 检出"
    return 0
  fi
  PREFS_GIT=$(sg rev-parse --path-format=absolute --git-common-dir) || {
    设置失败 "无法定位共享偏好的 Git 目录"
    return 0
  }
  if [[ -n $pin ]]; then
    local prefs_fetch prefs_push
    prefs_fetch=$(sg remote get-url origin 2>/dev/null)
    prefs_push=$(sg remote get-url --push origin 2>/dev/null)
    if [[ $prefs_fetch != (/*|file:///*) || $prefs_push != "$prefs_fetch" ]]; then
      print '发布 预发使用本机偏好，本轮跳过远端设置同步'
      return 0
    fi
  fi
  prefs_result=无变化
  local f migrate=0 fetched=0 common ahead fetch_err fetch_reason push_err
  typeset -A fp_before
  if [[ -e $PD ]]; then
    common=$(git -C "$PD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
    [[ $common == ${PREFS_GIT:A} ]] || { 设置失败 "设置目录 $PD 不是这个仓库的检出，没同步设置"; return 0; }
  fi
  设置加锁 || { 设置失败 "设置正在写入或无法加锁，请稍后再试"; return 0; }
  if fetch_err=$(sg fetch -q origin prefs 2>&1); then fetched=1
  else fetch_reason=$(远端失败摘要 "$fetch_err" "$?"); fi
  if [[ ! -e $PD ]] && sg show-ref -q --verify refs/heads/prefs; then
    # 以前同步过（本机有 prefs 分支），偏好目录被删了：照本机的 prefs 分支重建（没推的设置提交还在），不再导入旧文件
    sg worktree prune 2>/dev/null
    mkdir -p "${PD:h}" && sg worktree add -q "$PD" prefs >/dev/null 2>&1 || { 设置失败 "重建不了设置检出（git worktree add）"; return 0; }
    设置已同步
    进度 "偏好目录不见了，照这台的 prefs 分支重建了"
  fi
  if [[ ! -e $PD ]]; then
    # 第一次：先在临时文件里合好，成功了才建检出、提交
    (( fetched )) || { 设置失败 "这次没同步设置：$fetch_reason"; return 0; }
    进度 "第一次同步设置：把这台的设置合进 GitHub 上的那份…"
    合旧文件 ref:origin/prefs 1
    mkdir -p "${PD:h}" || { 设置失败 "建不了设置目录 ${PD:h}"; return 0; }
    sg worktree prune 2>/dev/null
    sg worktree add -q --track -b prefs "$PD" origin/prefs >/dev/null 2>&1 || { 设置失败 "建不了设置检出（git worktree add）"; return 0; }
    rm -f -- "$PD.在用"                                    # 上一次留下的记号不算：等这回重载后 Hammerspoon 自己记
    写进偏好 || { 设置失败 "写入偏好或导入记录失败"; return 0; }
    migrate=1
    设置已同步
  else
    for f in $PREFS_FILES; do fp_before[$f]=$(fp "$PD/$f"); done
    # 旧位置又被改过（重载之前面板写到了旧位置）：照样合进来
    合旧文件 dir:$PD 0
    写进偏好 || { 设置失败 "写入偏好或导入记录失败"; return 0; }
    # Hammerspoon 已经在读新位置：旧文件备份后还原，免得挡住以后的代码更新
    if [[ -f $PD.在用 ]]; then
      local bak=$HOME/.local/state/纸墨备份/$(date +%Y%m%d-%H%M%S)-旧设置 lp
      for f in $PREFS_FILES; do
        lp=${LEGACY[$f]}
        [[ -n $(sg status --porcelain -- "$lp" 2>/dev/null) ]] || continue
        (( ${known[(Ie)$f]} )) || continue                # 只还原已经合进偏好的
        mkdir -p "$bak" && cp -p -- "$PREFS_REPO/$lp" "$bak/$f" && sg checkout -q -- "$lp" 2>/dev/null && rm -f -- "$PREFS_GIT/zhimo-prefs-imported/$f"
      done
      # 旧文件已经是干净的（改回了已提交的值、合进来了）：存档用不着了
      for f in $PREFS_FILES; do
        [[ -z $(sg status --porcelain -- "${LEGACY[$f]}" 2>/dev/null) ]] && rm -f -- "$PREFS_GIT/zhimo-prefs-imported/$f"
      done
    fi
  fi
  # 新名在本次 Git 操作里也用按项驱动。prefs 树里原有 .gitattributes 原样保留。
  printf '/%s merge=zhimo-prefs\n' $PREFS_FILES > "$TMPD/prefs-attributes" ||
    { 设置失败 "写不了新名设置的合并规则"; return 0; }
  提交新名 || { 设置失败 "记下这台改的设置时 git 提交没成功"; return 0; }
  if (( fetched )) && ! pg merge-base --is-ancestor origin/prefs HEAD 2>/dev/null; then
    合偏好分支 || return 0
    设置已同步
  fi
  for f in $PREFS_FILES; do
    [[ -e $PD/$f || ! -f $PD/${OLD_NAME[$f]} ]] && continue
    if ! 复制新名 "$PD/${OLD_NAME[$f]}" "$PD/$f"; then
      设置失败 "复制 $f 失败，下次同步再试"
      return 0
    fi
  done
  提交新名 || { 设置失败 "提交新名副本失败，下次同步再试"; return 0; }
  ahead=$(pg rev-list -1 origin/prefs..HEAD 2>/dev/null) || { 设置失败 "无法比对这台与远端的设置版本"; return 0; }
  if (( fetched )) && [[ -n $ahead ]]; then
    if push_err=$(pg push -q origin HEAD:prefs 2>&1); then
      设置已同步
      发布 "这台改的设置已发布到 GitHub"
    else
      设置失败 "这台改的设置没推上 GitHub（$(远端失败摘要 "$push_err" "$?" push)），下次点检查更新会再推"
    fi
  elif (( ! fetched )); then
    if [[ -n $ahead ]]; then
      [[ $prefs_result == 失败 ]] || prefs_result=离线待推
      发布 "这台改的设置先记下，下次点检查更新会再试。$fetch_reason"
    else
      设置失败 "这次没同步设置：$fetch_reason"
    fi
  fi
  # Hammerspoon 还没换到新位置（没有 偏好.在用：迁移后没重载，或者是 装机.sh 建的检出）：照样报「设置迁移」，面板继续给重载按钮；
  # 这时它还在读旧文件，报「设置改了」会让面板说「已生效」，其实没有
  if (( migrate )) || [[ ! -f $PD.在用 ]]; then print "设置迁移"; return 0; fi
  for f in $PREFS_FILES; do [[ ${fp_before[$f]} == $(fp "$PD/$f") ]] || print -r -- "设置改了 $f"; done
}
settings_fd=
设置段
设置解锁
if (( only_prefs )) && [[ -z $prefs_result ]]; then 设置失败 "没有指定设置目录"; fi
if [[ -n $prefs_result ]]; then
  print -r -- "设置结果 $prefs_result"
  [[ $prefs_result == (无变化|已同步) ]] || prefs_rc=2
fi
(( only_prefs )) && exit "$prefs_rc"

# ================================================================ 二、代码
if [[ -f $G/index.lock ]]; then
  pgrep -xq git && 没更新 "别的 git 正在跑，过一会儿再点" || 没更新 "有上次中断留下的 git 锁（.git/index.lock），在命令行跑一次 zsh ~/自定义应用样式/装机.sh git 会挪开它"
fi
[[ -f $G/MERGE_HEAD || -d $G/rebase-merge || -d $G/rebase-apply ]] && 没更新 "仓库停在一次没做完的合并或变基里，先处理完再点"
follow=$(g symbolic-ref -q --short HEAD)
if [[ -n $pin ]]; then
  follow=dev
else
  [[ $follow == main ]] || 没更新 "fork 检出需要在 main 上，预发需指定 dev 提交"
fi
up=origin/$follow
print -r -- "线 $follow"

here=$(g rev-parse HEAD) || 没更新 "读不了本机 Git 版本"
baseline=$here
if [[ -f $pending ]]; then
  baseline=$(<"$pending")
  commit_ok "$baseline" && g cat-file -e "$baseline^{commit}" 2>/dev/null || 没更新 "未生效的更新记录无效"
fi
进度 "在问 GitHub…"
if fetch_err=$(g fetch -q origin "$follow" 2>&1); then
  if [[ -n $pin ]]; then
    g merge-base --is-ancestor "$pin" "$up" || 没更新 "指定的预发提交不在 fork 的 dev 上"
    up=$pin
  fi
  there=$(g rev-parse "$up") || 没更新 "找不到 GitHub 上的 $follow"
else
  reason=$(远端失败摘要 "$fetch_err" "$?" fetch g)
  [[ $baseline != "$here" ]] || 没更新 "$reason"
  there=$here
  进度 "$reason。继续准备已同步的版本…"
fi
if [[ -n $pin ]]; then
  [[ $there == "$pin" ]] || 没更新 "无法取得指定的预发提交"
  g merge-base --is-ancestor "$here" "$pin" || 没更新 "预发提交要快进当前版本"
fi
behind=0
if ! g merge-base --is-ancestor "$there" "$here"; then
  behind=$(g rev-list --count HEAD..$up); ahead=$(g rev-list --count $up..HEAD)
  进度 "GitHub 上有 $behind 个新提交，在检查能不能安全合进来…"
  # GitHub 那边改到的文件（从分叉点算起）和这台没提交的改动、未跟踪文件有没有重名
  base=$(g merge-base HEAD "$up")
  changed=("${(@f)$(g diff --name-only "$base" "$up")}")
  # 还在用旧位置时，代码合并也可能换掉 settings.json。
  if [[ -n $PD && ${changed[(Ie)$HS/settings.json]} -ne 0 ]]; then
    设置加锁 || 没更新 "设置正在写入或无法加锁，请稍后再试"
  fi
  dirty=("${(@f)$(g status --porcelain --untracked-files=all | sed -E 's/^.. //; s/^.* -> //; s/^"(.*)"$/\1/')}")
  typeset -A mine; for p in $dirty; do [[ -n $p ]] && mine[$p]=1; done
  hit=(); for p in $changed; do [[ -n $p && -n ${mine[$p]:-} ]] && hit+=$p; done
  (( ${#hit} )) && 没更新 "GitHub 上改了这台也有没提交改动的文件：${(j:、:)hit[1,5]}$( (( ${#hit} > 5 )) && print " 等 ${#hit} 个")"

  if [[ ! -f $pending ]]; then
    save_record "$pending" "$baseline" || 没更新 "保存更新记录失败"
  fi

  if (( ahead == 0 )); then
    进度 "在拉下来（快进）…"
    g merge -q --ff-only "$up" 2>/dev/null || 没更新 "快进没成功（git 拒绝了），这台的文件没动"
  else
    进度 "这台也有 $ahead 个没推的提交，在试合并…"
    if ! g merge-tree --write-tree HEAD "$up" >/dev/null 2>&1; then
      clash=("${(@f)$(g merge-tree --write-tree --name-only HEAD "$up" 2>/dev/null | sed '1d;/^$/,$d')}")
      没更新 "两边改到了同一处，自动合不了：${(j:、:)clash[1,5]}"
    fi
    g merge -q --no-edit -m "合并 GitHub 上的改动（夏目设置里点了检查更新）" "$up" 2>/dev/null || { g merge --abort 2>/dev/null; 没更新 "合并没成功，已经退回合并前的样子"; }
  fi
fi
设置解锁
after=$(g rev-parse HEAD) || 没更新 "读不了本机的新版本"
# 同 HEAD（换机、另外拉过代码，#146）也核对素材：工作区里还是 LFS 指针的照样补齐，补上的记进 zhimo-update-assets、按「改了」交给面板重载
same=0
[[ $baseline == "$after" ]] && same=1

准备失败() {
  代码结束 "待重试 $1" 1
}
if (( same )); then synced="Git 已是最新"; else synced="Git 已同步"; fi
(( same )) || 进度 "Git 版本已同步，在核对素材…"
# 骨骼包由下面的「装机.sh 夏目素材」按活动版本补齐，包括同 HEAD 时的组装。
# 上次补上、还没确认生效的素材：这次照样校验、照样交给面板重载
filled=()
[[ -f $assets ]] && filled=("${(@f)$(cat -- "$assets")}")
filled=(${(u)filled:#})
if grep -q 'filter=lfs' "$ROOT/.gitattributes" 2>/dev/null; then
  command -v git-lfs >/dev/null || 准备失败 "$synced；缺少 Git LFS，无法准备素材。当前版本暂未生效"
  lfs_files=$(g lfs ls-files --exclude='**/桌面骨骼包/**' 2>/dev/null) || 准备失败 "$synced；无法核对 Git LFS 素材。当前版本暂未生效"
  missing=("${(@f)$(print -r -- "$lfs_files" | awk '$2 == "-" { sub(/^[^ ]+ - /, ""); print }')}")
  missing=(${missing:#})
  if (( ${#missing} )); then
    进度 "在下载素材（Git LFS）…"
    pulled=1
    g lfs pull --exclude='**/桌面骨骼包/**' >/dev/null 2>&1 || pulled=0
    # 不管 pull 成没成，先把这次补成实体的记下来（下载了一部分也不丢）
    lfs_files=$(g lfs ls-files --exclude='**/桌面骨骼包/**' 2>/dev/null) || 准备失败 "$synced；无法核对 Git LFS 素材。当前版本暂未生效"
    real=("${(@f)$(print -r -- "$lfs_files" | awk '$2 == "*" { sub(/^[^ ]+ \* /, ""); print }')}")
    now=(${missing:*real})
    if (( ${#now} )); then
      filled=(${(u)filled} $now)
      filled=(${(u)filled})
      save_record "$assets" $filled || 准备失败 "$synced；保存素材记录失败。当前版本暂未生效"
    fi
    (( pulled )) || 准备失败 "$synced；素材没下载全。当前版本暂未生效"
    print -r -- "$lfs_files" | awk '$2 == "-" { missing = 1 } END { exit missing }' ||
      准备失败 "$synced；素材仍是 LFS 指针。当前版本暂未生效"
  fi
fi
# 补了素材还没有更新记录（Git 本来就追平）：记下当前提交，重载确认（--ack）前都算没生效
if (( ${#filled} )) && [[ ! -f $pending ]]; then
  save_record "$pending" "$after" || 准备失败 "$synced；保存更新记录失败。当前版本暂未生效"
fi
app="integrations/natsume-hammerspoon"
renderer="$app/renderer.sh"
# 桌宠骨骼包每次都核对 SHA-256（#146 Mac 验收：已下载的骨骼包坏了、git lfs ls-files 仍标 *，原来同 HEAD 时会报「最新」）。
# 同 HEAD、没有要补要确认的素材时先 --dry-run（不写装机日志、不改文件），输出里明确「校验通过」才算好；
# 其余任何情况（不通过、认不出输出、Git 推进了、有素材）都跑真的 装机.sh 夏目素材（会从 LFS 修复，坏文件先备份）。
# 同 HEAD 时要修的骨骼包照「补素材」处理：记进素材记录、建更新记录，修好后交给面板重载，确认（--ack）前都算没生效。
if [[ $PREFS_REPO != "$ROOT" ]]; then
  git_root "$PREFS_REPO" || 准备失败 "找不到设置检出"
  private_here=$(sg rev-parse HEAD) || 准备失败 "读不了设置检出的 Git 版本"
  private_branch=$(sg symbolic-ref -q --short HEAD)
  [[ $private_branch == main || ( -n $pin && $private_branch == dev ) ]] ||
    准备失败 "设置检出要在 main 上（预发也可用 dev）"
  if fetch_err=$(sg fetch -q origin refs/heads/main:refs/remotes/origin/main 2>&1); then
    private_head=$(sg rev-parse origin/main) || 准备失败 "找不到设置检出的远端 main"
  else
    准备失败 "设置检出未同步：$(远端失败摘要 "$fetch_err" "$?")"
  fi
  if [[ $private_here != "$private_head" ]]; then
    sg merge-base --is-ancestor "$private_here" "$private_head" ||
      准备失败 "设置检出的 main 不能快进"
    private_status=$(sg status --porcelain --untracked-files=normal) || 准备失败 "查不了设置检出的改动"
    [[ -z $private_status ]] || 准备失败 "设置检出有本地改动，先处理再更新"
    [[ -f $private_pending ]] || save_record "$private_pending" "$private_here" ||
      准备失败 "无法保存设置检出更新记录"
    sg merge -q --ff-only "$private_head" || 准备失败 "设置检出的 main 未能快进"
    进度 "设置检出已快进"
  fi
fi
if [[ -f $PREFS_REPO/装机.sh && -f $ROOT/$app/hammerspoon/plugins/natsume/natsume.lua ]]; then
  need=1
  if (( same && ! ${#filled} )); then
    check=$(zsh "$PREFS_REPO/装机.sh" 夏目素材 --dry-run 2>&1)
    if [[ $check == *"不变  本机素材校验通过"* ]]; then
      need=0
    else
      pack=$(print -r -- "$check" | sed -n 's/^  目标  //p' | head -1)
      pack=${pack#${PREFS_REPO:A}/}; pack=${pack#$PREFS_REPO/}
      if [[ -n $pack && $pack != /* ]]; then
        filled=($pack)
        save_record "$assets" $filled || 准备失败 "$synced；保存素材记录失败。当前版本暂未生效"
        [[ -f $pending ]] || save_record "$pending" "$after" || 准备失败 "$synced；保存更新记录失败。当前版本暂未生效"
      fi
    fi
  fi
  if (( need )); then
    进度 "在校验桌宠素材…"
    if ! pack_log=$(zsh "$PREFS_REPO/装机.sh" 夏目素材 2>&1); then
      print -r -- "$pack_log"
      准备失败 "$synced；桌宠素材校验失败。当前版本暂未生效"
    fi
  fi
fi
if [[ -f $private_pending ]]; then
  private_baseline=$(<"$private_pending")
  private_changes=$(sg diff --name-only "$private_baseline" HEAD -- "$old_app/语音助手") ||
    准备失败 "无法核对设置检出的素材改动"
  if [[ -n $private_changes ]]; then
    filled+=("${(@f)private_changes}")
    [[ -f $pending ]] || save_record "$pending" "$baseline" || 准备失败 "无法保存更新记录"
  fi
fi
if (( same )); then
  if (( ! ${#filled} )); then
    rm -f -- "$pending" "$assets" "$private_pending"
    代码结束 最新
  fi
  # 只补了素材：面板按改到的素材重载，确认后 --ack 删掉两份记录
  for p in $filled; do print -r -- "改了 $p"; done
  print -r -- "待生效 $baseline $after"
  代码结束 "已更新 0"
fi
changed_files=$(g diff --name-only "$baseline" "$after") || 准备失败 "Git 已同步；无法核对改动文件。当前版本暂未生效"
typeset -a paths
paths=("${(@f)changed_files}" $filled)
paths=(${(u)paths:#})
build=0
for p in $paths; do
  [[ -n $p ]] || continue
  print -r -- "改了 $p"
  if [[ $p == "$app/engine/"* || $p == "$renderer" ]]; then build=1; fi
done
if (( build )); then
  进度 "在构建夏目渲染器…"
  if ! NATSUME_ASSETS_ROOT=$(assets_checkout "$PREFS_REPO") zsh "$ROOT/$renderer" 2>&1 | while IFS= read -r line; do print -r -- "$line"; done; then
    准备失败 "Git 和素材已就绪；渲染器构建失败。当前版本暂未生效"
  fi
fi
print -r -- "待生效 $baseline $after"
代码结束 "已更新 $behind"
