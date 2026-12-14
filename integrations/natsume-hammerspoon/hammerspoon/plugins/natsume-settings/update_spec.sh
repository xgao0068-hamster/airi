#!/bin/zsh
# update.sh 的测试：临时目录里建一个假的 GitHub（裸仓库）和两份克隆——「这台」和「别的机器」，造出各种情况跑 update.sh，
# 看输出的结果、这台的 HEAD、没提交的改动有没有被动。用法：zsh update_spec.sh（不碰真仓库、不联网）
set -u
HERE=${0:A:h}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME=$T/home
mkdir -p "$HOME"
export GIT_AUTHOR_NAME=测试 GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=测试 GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL=/dev/null
pass=0 fail=0
ok() { if eval "$2"; then print "  ✓ $1"; (( pass++ )); else print "  ✗ $1"; (( fail++ )); fi }
run() { run_at here "$@" }
run_at() { local at=$1; shift; out=$(NATSUME_CODE_REPO=$T/$at ZHIMO_ROOT=$T/$at zsh "$HERE/update.sh" "$@" 2>&1); res=$(print -r -- "$out" | grep '^结果' | tail -1) }
gh() { git -C "$T/$1" "${@:2}"; }
new() {
  rm -rf "$T"/{origin.git,here,other}
  git init -q --bare -b main "$T/origin.git"
  git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  print 原样 > "$T/other/a.txt"; print 1 > "$T/other/冲突.txt"
  gh other add -A; gh other commit -qm 初始; gh other push -q origin main
  git clone -q "$T/origin.git" "$T/here"
}
push_other() { print -r -- "$2" > "$T/other/$1"; gh other add -A; gh other commit -qm "改 $1"; gh other push -q origin main }

print "已经是最新"
new; run
ok "结果 最新" '[[ $res == "结果 最新" ]]'

print "只是落后：快进"
new; push_other b.txt 新的; push_other 中文名.txt 你好; before=$(gh here rev-parse HEAD); run
ok "结果 已更新 2" '[[ $res == "结果 已更新 2" ]]'
ok "HEAD 到了 GitHub 那一个" '[[ $(gh here rev-parse HEAD) == $(gh other rev-parse HEAD) ]]'
ok "列出改到的文件（中文名不转义）" '[[ $out == *"改了 b.txt"* && $out == *"改了 中文名.txt"* ]]'

print "两边都有新提交、改的不是同一处：合并，不变基"
new; print 这台的 > "$T/here/c.txt"; gh here add -A; gh here commit -qm 这台; mine=$(gh here rev-parse HEAD)
push_other d.txt 那台的; run
ok "结果 已更新 1" '[[ $res == "结果 已更新 1" ]]'
ok "两边的文件都在" '[[ -f $T/here/c.txt && -f $T/here/d.txt ]]'
ok "这台的提交还在历史里（没被改写）" 'gh here merge-base --is-ancestor $mine HEAD'
ok "是合并提交" '[[ $(gh here rev-list --parents -n1 HEAD | wc -w) -eq 3 ]]'

print "这台有没提交的改动，GitHub 没改到它：照样合，改动原样留着"
new; print 正在改 > "$T/here/a.txt"; print 新文件 > "$T/here/草稿.txt"; push_other e.txt 那台的; run
ok "结果 已更新 1" '[[ $res == "结果 已更新 1" ]]'
ok "没提交的改动还在" '[[ $(cat $T/here/a.txt) == 正在改 && -f $T/here/草稿.txt ]]'

print "GitHub 改了这台正在改的文件：不动"
new; print 这台正在改 > "$T/here/a.txt"; push_other a.txt 那台改了; before=$(gh here rev-parse HEAD); run
ok "结果 没更新，说出是哪个文件" '[[ $res == 结果\ 没更新* && $res == *a.txt* ]]'
ok "HEAD 没动、改动没动" '[[ $(gh here rev-parse HEAD) == $before && $(cat $T/here/a.txt) == 这台正在改 ]]'

print "GitHub 新加的文件这台有同名的未跟踪文件：不动"
new; print 这台的草稿 > "$T/here/f.txt"; push_other f.txt 那台的; before=$(gh here rev-parse HEAD); run
ok "结果 没更新，说出 f.txt" '[[ $res == 结果\ 没更新* && $res == *f.txt* ]]'
ok "未跟踪文件没被覆盖" '[[ $(cat $T/here/f.txt) == 这台的草稿 && $(gh here rev-parse HEAD) == $before ]]'

print "两边改到同一处（会冲突）：不动、不留半截合并"
new; print 2 > "$T/here/冲突.txt"; gh here add -A; gh here commit -qm 这台改; before=$(gh here rev-parse HEAD)
push_other 冲突.txt 3; run
ok "结果 没更新，说自动合不了" '[[ $res == *自动合不了* && $res == *冲突.txt* ]]'
ok "HEAD 没动、没有 MERGE_HEAD、文件还是这台的" '[[ $(gh here rev-parse HEAD) == $before && ! -f $T/here/.git/MERGE_HEAD && $(cat $T/here/冲突.txt) == 2 ]]'

print "不在 main 上：不动"
new; gh here checkout -qb 试试; push_other g.txt x; run
ok "结果 没更新" '[[ $res == *需要在\ main* ]]'

print "没有预发记录：不跟 fork 的 dev"
new; gh other push -q origin main:dev; gh here fetch -q origin; gh here switch -q -c dev --track origin/dev
gh other switch -q -c dev --track origin/dev
push_other dev.txt x
run
ok "提示预发需指定提交，不拉 dev" '[[ $res == *预发需指定* && ! -f $T/here/dev.txt ]]'

print "停在没做完的合并里：不动"
new; touch "$T/here/.git/MERGE_HEAD"; push_other h.txt x; run
ok "结果 没更新" '[[ $res == *没做完的合并* ]]'

print "origin 指向不存在的仓库"
new; gh here remote set-url origin "$T/没有这个.git"; run
ok "提示核对仓库地址，隐藏本机路径" '[[ $res == "结果 没更新 找不到远端仓库"* && $out != *"$T"* ]]'

print "通过临时 SSH 桩更新：区分网络、主机公钥和用户认证，恢复后正常快进"
new; push_other b.txt 新的; before=$(gh here rev-parse HEAD)
ssh_origin=git@github.com:fixture/project.git
gh here remote set-url origin "$ssh_origin"
cat > "$T/ssh-stub" <<'SH'
#!/bin/sh
dir=$(dirname "$0")
if [ -f "$dir/ssh-config" ]; then
  # 用 Git 实际交给 SSH 的参数解析临时配置。-G 只读配置，不连主机。
  ssh -G -F "$dir/ssh-config" "$@" 2>/dev/null |
    awk '$1 == "hostname" || $1 == "port" || $1 == "identityfile"' > "$dir/ssh-effective"
fi
if [ -f "$dir/ssh-error" ]; then
  cat "$dir/ssh-error" >&2
  echo 'fixture-private-detail' >&2
  exit 255
fi
exec git upload-pack "$dir/origin.git"
SH
chmod +x "$T/ssh-stub"
ssh_run() { GIT_SSH_COMMAND="'$T/ssh-stub'" GIT_SSH_VARIANT=ssh run; }
print -r -- 'Connection closed by 192.0.2.17 port 22' > "$T/ssh-error"; ssh_run
ok "断开：报 SSH 22 和被关闭，指向官方入口并要求核验指纹" '[[ $res == "结果 没更新 SSH 22 端口连接被关闭"*ssh.github.com*"Port 443"*指纹* && $res != *登录* ]]'
ok "不显示原始地址和诊断杂项，不改仓库地址和 HEAD" '[[ $out != *192.0.2.17* && $out != *fixture-private-detail* && $(gh here remote get-url origin) == "$ssh_origin" && $(gh here rev-parse HEAD) == "$before" ]]'
print "面板模式：进度单独输出，设置和代码断连原因在退出前都写入本次结果文件"
panel_report=$(mktemp "$T/report.XXXXXXXX")
progress=$(NATSUME_CODE_REPO="$T/here" ZHIMO_ROOT="$T/here" ZHIMO_PREFS="$T/首轮偏好" GIT_SSH_COMMAND="'$T/ssh-stub'" GIT_SSH_VARIANT=ssh zsh "$HERE/update.sh" --面板结果 "$panel_report")
panel_rc=$?
report=$(<"$panel_report")
ok "退出 2，stdout 只有进度" '[[ $panel_rc == 2 && $progress == "进度 在问 GitHub…" ]]'
ok "结果文件包含设置失败、两段去敏原因和 443 指引" '[[ $report == *"发布 这次没同步设置：SSH 22 端口连接被关闭"* && $report == *"设置结果 失败"* && $report == *"代码结果 没更新 SSH 22 端口连接被关闭"*ssh.github.com*指纹* && $report != *fixture-private-detail* && $report != *192.0.2.17* ]]'
print -r -- 'ssh: connect to host github.com port 22: Operation timed out' > "$T/ssh-error"; ssh_run
ok "超时：提示 22 端口超时及 443 入口" '[[ $res == *"22 端口连接超时"*ssh.github.com* && $res != *凭据* ]]'
print -r -- 'git@github.com: Permission denied (publickey).' > "$T/ssh-error"; ssh_run
ok "明确拒绝公钥：提示检查 SSH 身份" '[[ $res == *公钥认证失败*"Permission denied"*SSH\ 身份* && $out != *443* && $out != *fixture-private-detail* ]]'
print -r -- "fatal: Authentication failed for 'https://fixture-private-detail.invalid/project'" > "$T/ssh-error"; ssh_run
ok "Git 明确报认证失败：只显示凭据提示，隐藏 URL" '[[ $res == *凭据认证失败*检查*凭据* && $out != *443* && $out != *fixture-private-detail* ]]'
print -r -- 'Host key verification failed.' > "$T/ssh-error"; ssh_run
ok "主机公钥校验失败：提示核对指纹" '[[ $res == *主机公钥校验失败*指纹* && $res != *认证失败* && $out != *443* ]]'
print -r -- 'unexpected fixture-private-detail' > "$T/ssh-error"; ssh_run
ok "未知原因：保留 Git 退出码，不泄露诊断内容" '[[ $res == *退出码\ 128*"git ls-remote origin"* && $out != *fixture-private-detail* ]]'
print -r -- 'Connection closed by 192.0.2.17 port 2200' > "$T/ssh-error"; ssh_run
ok "其他端口被关闭：不给 22 端口恢复指引" '[[ $res == *连接被关闭* && $out != *443* ]]'
gh here remote set-url origin git@elsewhere.invalid:fixture/project.git
print -r -- 'Connection closed by 192.0.2.17 port 22' > "$T/ssh-error"; ssh_run
ok "其他 SSH 服务：不给 GitHub 的端口指引" '[[ $res == *连接被关闭* && $out != *443* ]]'
gh here remote set-url origin "$ssh_origin"
rm "$T/ssh-error"; ssh_run
ok "同一地址和 SSH 桩恢复连通后正常快进" '[[ $res == "结果 已更新 1" && $(gh here rev-parse HEAD) == $(gh other rev-parse HEAD) ]]'
ok "面板确认此次快进，下一次断连才进入新检查" 'NATSUME_CODE_REPO="$T/here" ZHIMO_ROOT="$T/here" zsh "$HERE/update.sh" --ack "$before" "$(gh here rev-parse HEAD)" && [[ ! -e $T/here/.git/zhimo-update-pending ]]'

print "origin 写死 :22：照面板指引操作，Git 实际走 443 且沿用原主机的身份配置"
cat > "$T/ssh-config" <<'SSH'
Host github.com
  HostName ssh.github.com
  Port 443
  IdentityFile fixture-identity
  StrictHostKeyChecking yes
SSH
for prefix in ssh://git@github.com ssh://github.com; do
  explicit_origin="${prefix}:22/fixture/project.git"
  gh here remote set-url origin "$explicit_origin"
  print -r -- 'Connection closed by 192.0.2.17 port 22' > "$T/ssh-error"; ssh_run
  ok "仅配 SSH 的 Port 443 时，Git 传入的端口仍为 22" 'grep -Fxq "port 22" "$T/ssh-effective"'
  guidance="git config --local --add url.\"${prefix}:443/\".insteadOf \"${prefix}:22/\""
  ok "给出对应原地址前缀的仓库内改法，隐藏仓库路径" '[[ $res == "结果 没更新 SSH 22 端口连接被关闭"*"$guidance"*ssh.github.com*指纹* && $res != *fixture/project* ]]'
  gh here config --local --add "url.${prefix}:443/.insteadOf" "${prefix}:22/"
  rm "$T/ssh-error"
  actual_ref=$(GIT_SSH_COMMAND="'$T/ssh-stub'" GIT_SSH_VARIANT=ssh gh here ls-remote --refs origin refs/heads/main)
  expected_ref="$(gh other rev-parse HEAD)"$'\t'refs/heads/main
  ok "按指引用同一 origin 读到原分支" '[[ $actual_ref == "$expected_ref" ]]'
  ok "原地址保留，端口为 443，仍命中 github.com 的身份配置" '[[ $(gh here config --get remote.origin.url) == "$explicit_origin" ]] && grep -Fxq "hostname ssh.github.com" "$T/ssh-effective" && grep -Fxq "port 443" "$T/ssh-effective" && grep -Fxq "identityfile fixture-identity" "$T/ssh-effective"'
done

print "同一提交可以重试未完成的更新"
new
render=integrations/natsume-hammerspoon/renderer.sh
engine=integrations/natsume-hammerspoon/engine/fixture.rs
mkdir -p "$T/other/${engine:h}"
print 'fixture' > "$T/other/$engine"
push_other "$render" 'marker="${0:A:h:h:h:h}/render-attempts"
if [[ ! -e $marker ]]; then
  print 1 > "$marker"
  print "渲染器 没编成 测试中的暂时失败"
  exit 1
fi
print 2 > "$marker"
print "渲染器 好了"'
run
ok "构建桩第一次执行并失败" '[[ $(cat "$T/render-attempts") == 1 && $out == *渲染器\ 没编成* ]]'
ok "构建失败时 Git 已推进，更新保留到同一提交重试" '[[ $(cat "$T/render-attempts") == 1 && $res == *构建失败* && -f $T/here/.git/zhimo-update-pending ]]'
before=$(gh here rev-parse HEAD)
run
ok "Git 已追平时仍重试构建并保留重载路径" '[[ $(cat "$T/render-attempts") == 2 && $res == "结果 已更新 0" && $out == *"改了 $engine"* && $(gh here rev-parse HEAD) == "$before" ]]'
pending=("${(@s: :)$(print -r -- "$out" | sed -n 's/^待生效 //p')}")
ok "未收到生效确认，仍保留更新记录" '[[ -f $T/here/.git/zhimo-update-pending ]]'
ok "过期的生效确认不删当前的更新记录" '! NATSUME_CODE_REPO=$T/here ZHIMO_ROOT=$T/here zsh "$HERE/update.sh" --ack "$pending[1]" "$pending[1]" && [[ -f $T/here/.git/zhimo-update-pending ]]'
ok "收到对应提交的生效确认后清掉更新记录" 'NATSUME_CODE_REPO=$T/here ZHIMO_ROOT=$T/here zsh "$HERE/update.sh" --ack "$pending[1]" "$pending[2]" && [[ ! -f $T/here/.git/zhimo-update-pending ]]'
run
ok "确认后再次检查显示最新" '[[ $res == "结果 最新" ]]'

# ---- 共享偏好（#145）：设置走 GitHub 的 prefs 分支，检出在各台的偏好目录（ZHIMO_PREFS）；main / dev 一个提交都不多
P_SET=Hammerspoon-界面设计/hammerspoon/settings.json
P_VOC=Hammerspoon-界面设计/hammerspoon/plugins/natsume-listen/voice-vocabulary.json
P_MENU=Hammerspoon-界面设计/hammerspoon/plugins/natsume-desktop/context-menu.json
设置文本() {  # 设置文本 wakeIdle asr mouse：按 settings.lua 的样子一键一行
  print -r -- "{
  \"说明\": \"夏目设置。\",
  \"listen.wakeIdle\": $1,
  \"listen.asr\": \"$2\",
  \"roam.mouse\": $3
}"
}
旧设置() { 设置文本 "${@:2}" > "$T/$1/$P_SET" }          # 代码树里旧位置的 settings.json
新设置() { 设置文本 "${@:2}" > "$T/$1-偏好/settings.json" }    # 偏好目录里的
值() { python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1], encoding="utf-8")); print(json.dumps([d.get(k) for k in sys.argv[2:]], ensure_ascii=False))' "$@" }
远端() { git -C "$T/origin.git" show "prefs:$1" > "$T/远端.json" && 值 "$T/远端.json" "${@:2}" }
prun() { prun_at here "$@" }
# AUTO_RELOAD=1（默认）：每次点更新之前当作 Hammerspoon 已经重载过、读上了新位置（有偏好目录就记 偏好.在用）
prun_at() {
  local at=$1
  shift
  (( ${AUTO_RELOAD:-1} )) && [[ -e $T/$at-偏好 ]] && touch "$T/$at-偏好.在用"
  out=$(HOME=$T/home NATSUME_CODE_REPO=$T/$at ZHIMO_ROOT=$T/$at ZHIMO_PREFS=$T/$at-偏好 zsh "$HERE/update.sh" "$@" 2>&1)
  prefs_rc=$?
  prefs_result=$(print -r -- "$out" | sed -n 's/^设置结果 //p')
  res=$(print -r -- "$out" | grep -E '^(代码)?结果 ' | tail -1)
}
main_same() { [[ $(git -C "$T/origin.git" rev-parse main) == $main0 ]] }
签名() { print -r -- "$out" | sed -n 's/^冲突签名 //p' }   # 上一次列出的那批冲突的签名（面板存下、点按钮时带回来）
newp() {
  new; rm -rf "$T/here-偏好" "$T/other-偏好" "$T/here-偏好.在用" "$T/other-偏好.在用" "$T/home"; AUTO_RELOAD=1
  mkdir -p "$T/other/${P_SET:h}" "$T/other/${P_VOC:h}" "$T/other/${P_MENU:h}"
  旧设置 other 8 soniox false
  print -r -- '{
  "说明": "词表",
  "应用": {
    "Safari": ["网页应用"],
    "Example Editor": ["示例开发工具"]
  }
}' > "$T/other/$P_VOC"
  print -r -- '{
  "说明": "轮盘",
  "菜单": ["bigger", "smaller", "-", "mute"],
  "已补": ["edge"]
}' > "$T/other/$P_MENU"
  gh other add -A; gh other commit -qm 旧位置的设置; gh other push -q origin main
  gh here pull -q origin main 2>/dev/null
  # GitHub 上的 prefs 分支：照 main 上这三份建（发布前由人建一次）
  local seed=$T/种子; rm -rf "$seed"; git init -q -b prefs "$seed"
  cp "$T/other/$P_SET" "$T/other/$P_VOC" "$T/other/$P_MENU" "$seed/"
  gh other rev-parse HEAD > "$seed/.种子来源"             # 照 main 的哪个提交建的
  print -r -- 'settings.json merge=zhimo-prefs
voice-vocabulary.json merge=zhimo-prefs
context-menu.json merge=zhimo-prefs' > "$seed/.gitattributes"
  git -C "$seed" add -A; git -C "$seed" commit -qm 共享偏好; git -C "$seed" push -q "$T/origin.git" prefs; rm -rf "$seed"
  main0=$(git -C "$T/origin.git" rev-parse main)
}

print "设置被面板锁住时，更新不动检出；锁释放后能同步"
newp
旧设置 here 12 soniox false
out=$(HOME=$T/home NATSUME_CODE_REPO=$T/here ZHIMO_ROOT=$T/here ZHIMO_PREFS=$T/here-偏好 python3 -I - "$T/here-偏好.设置锁" "$HERE/update.sh" <<'PYLOCK'
import fcntl, subprocess, sys
with open(sys.argv[1], "a") as lock:
    fcntl.lockf(lock, fcntl.LOCK_EX)
    sys.exit(subprocess.run(["zsh", sys.argv[2], "--只设置"]).returncode)
PYLOCK
)
prefs_rc=$?
ok "占锁期间报告设置同步失败，没迁移、没发布" '[[ $prefs_rc == 2 && $out == *"发布 设置正在写入"* && $out == *"设置结果 失败"* && ! -e "$T/here-偏好" && $(远端 settings.json listen.wakeIdle) == "[8]" ]]'
prun
ok "释放后迁移并保留本机保存的值" '[[ $out == *设置迁移* && $(远端 settings.json listen.wakeIdle) == "[12]" ]]'

print "第一次：这台旧位置改过的设置合进 GitHub 上的 prefs，建偏好目录；旧文件先不动"
newp; AUTO_RELOAD=0; 旧设置 here 12 soniox false
prun
ok "说设置迁移、已发布，代码那段照常（最新）" '[[ $out == *设置迁移* && $out == *"发布 这台改的设置已发布到 GitHub"* && $res == "代码结果 最新" ]]'
ok "GitHub 上 prefs 是这台改的值" '[[ $(远端 settings.json listen.wakeIdle) == "[12]" ]]'
ok "偏好目录是同一个仓库的检出" '[[ $(git -C "$T/here-偏好" rev-parse --path-format=absolute --git-common-dir) == ${${:-$T/here/.git}:A} ]]'
ok "main 一个提交都没多" 'main_same'
ok "Hammerspoon 还没读新位置：旧文件不动" '[[ -n $(gh here status --porcelain -- $P_SET) ]]'
touch "$T/here-偏好.在用"
prun
ok "读上新位置以后：旧文件备份后还原" '[[ -z $(gh here status --porcelain -- $P_SET) && -n $(ls "$T"/home/.local/state/纸墨备份/*旧设置/settings.json 2>/dev/null) ]]'
ok "再点：没有设置变化、不再推" '[[ $out != *设置改了* && $out != *发布* && $res == "代码结果 最新" ]] && main_same'

print "落后的机器第一次同步：不会把别人改的值改回去"
newp
prun_at other; 新设置 other 15 soniox false; prun_at other
ok "那台先迁移、改了发布" '[[ $(远端 settings.json listen.wakeIdle) == "[15]" ]]'
prun
ok "这台（旧文件没改过）迁移后拿到 15" '[[ $out == *设置迁移* && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[15]" && $(远端 settings.json listen.wakeIdle) == "[15]" ]] && main_same'

print "建种子之后才提交进 main 的设置改动：第一次同步时也算这台的，不丢"
newp; 旧设置 other 9 soniox false; gh other commit -qam "旧装机.sh 推的设置"; gh other push -q origin main; gh here pull -q origin main 2>/dev/null
prun
ok "这台旧文件是干净的，偏好目录和 GitHub 上都有 9" '[[ -z $(gh here status --porcelain -- $P_SET) && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[9]" && $(远端 settings.json listen.wakeIdle) == "[9]" ]]'

print "迁移后旧文件还脏着（还没重载）：在偏好目录再改同一项，不报假冲突、不被旧值盖回去"
newp; AUTO_RELOAD=0; 旧设置 here 12 soniox false; prun
新设置 here 20 soniox false; prun
ok "改成 20：不冲突，还是 20，推上去" '[[ $res != "结果 冲突" && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[20]" && $(远端 settings.json listen.wakeIdle) == "[20]" ]]'
新设置 here 8 soniox false; prun
ok "改回 8：还是 8，没被旧文件里的 12 盖回去" '[[ $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[8]" && $(远端 settings.json listen.wakeIdle) == "[8]" ]]'
旧设置 here 12 soniox true; prun
ok "旧位置又改了别的项（重载前面板写的）：照样合进来，偏好里那项不动" '[[ $(值 $T/here-偏好/settings.json listen.wakeIdle roam.mouse) == "[8, true]" ]]'
touch "$T/here-偏好.在用"; prun
ok "读上新位置后：旧文件还原、存档删掉" '[[ -z $(gh here status --porcelain -- $P_SET) && ! -e $T/here/.git/zhimo-prefs-imported/settings.json ]]'

print "第一次同步时这台和 GitHub 改了同一项：列出来，偏好目录先不建；选一边再点"
newp
prun_at other; 新设置 other 15 soniox false; prun_at other
旧设置 here 12 soniox true
prun
ok "结果 冲突，列出 settings.json 的 listen.wakeIdle 和两边的值，没建偏好目录" '[[ $res == "结果 冲突" && $out == *"冲突 settings.json"$'"'"'\t'"'"'"listen.wakeIdle"$'"'"'\t'"'"'"12"$'"'"'\t'"'"'"15"* && ! -e $T/here-偏好 ]]'
ok "给了这一批的签名" '[[ $(签名) == <->-<-> ]]'
prun --prefer theirs --签名 "$(签名)"
ok "--prefer theirs：冲突项用 GitHub 上的，只这台改的照样留，推上去" '[[ $(值 $T/here-偏好/settings.json listen.wakeIdle roam.mouse) == "[15, true]" && $(远端 settings.json listen.wakeIdle roam.mouse) == "[15, true]" ]] && main_same'

print "两台改了挨着的两项：两边都留下；收到的那台说设置改了"
newp; prun_at other; prun
新设置 other 8 whisper false; prun_at other
新设置 here 12 soniox false; prun
ok "这台两项都在，说设置改了 settings.json" '[[ $(值 $T/here-偏好/settings.json listen.wakeIdle listen.asr) == "[12, \"whisper\"]" && $out == *"设置改了 settings.json"* ]]'
ok "GitHub 上两项都在" '[[ $(远端 settings.json listen.wakeIdle listen.asr) == "[12, \"whisper\"]" ]] && main_same'
prun_at other
ok "那台拉到这台改的" '[[ $(值 $T/other-偏好/settings.json listen.wakeIdle) == "[12]" && $out == *"设置改了 settings.json"* ]]'

print "词表、快捷轮盘：一台改、另一台拉到"
newp; prun_at other; prun
python3 -I -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p, encoding="utf-8")); d["应用"]["Safari"] = ["示例网页"]; open(p, "w", encoding="utf-8").write(json.dumps(d, ensure_ascii=False, indent=2) + "\n")' "$T/other-偏好/voice-vocabulary.json"
print -r -- '{
  "说明": "轮盘",
  "菜单": ["bigger", "smaller", "-", "mute", "hide"],
  "已补": ["edge"]
}' > "$T/other-偏好/context-menu.json"
prun_at other; prun
ok "这台拿到词表和轮盘，说两个文件改了" '[[ $(值 $T/here-偏好/voice-vocabulary.json 应用) == *示例网页* && $(值 $T/here-偏好/context-menu.json 菜单) == *hide* && $out == *"设置改了 voice-vocabulary.json"* && $out == *"设置改了 context-menu.json"* ]] && main_same'

print "同一项两台都改了：列出来、不动；--prefer ours"
newp; prun_at other; prun
新设置 other 15 soniox false; prun_at other
新设置 here 12 soniox false; prun
ok "结果 冲突，这台的值还在、GitHub 上没动、没留半截合并" '[[ $res == "结果 冲突" && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[12]" && $(远端 settings.json listen.wakeIdle) == "[15]" && ! -f $(git -C "$T/here-偏好" rev-parse --git-dir)/MERGE_HEAD ]]'
s1=$(签名)
prun --prefer ours
ok "--prefer 不带签名：不落盘，照样列出冲突" '[[ $res == "结果 冲突" && $(远端 settings.json listen.wakeIdle) == "[15]" ]]'
prun --prefer ours --签名 "$s1"
ok "--prefer ours：用这台的，推上去" '[[ $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[12]" && $(远端 settings.json listen.wakeIdle) == "[12]" ]] && main_same'
prun --prefer 别的
ok "--prefer 只认 ours / theirs" '[[ $res == *只能是* ]]'
prun --prefer ours --签名 '$(rm -rf /)'
ok "--签名 格式不对就不跑" '[[ $res == *签名\ 格式不对* ]]'

print "列着冲突时别的 Mac 又改出一个新冲突：选一边不覆盖没看过的那项，列出新的一批（#145 Mac 验收）"
newp; prun_at other; prun
新设置 other 15 soniox false; prun_at other
新设置 here 12 whisper false; prun
ok "先只列出 listen.wakeIdle" '[[ $res == "结果 冲突" && $(print -r -- "$out" | grep -c "^冲突 ") == 1 && $out == *listen.wakeIdle* ]]'
s1=$(签名)
新设置 other 15 local false; prun_at other              # 用户看着列表时，那台把 listen.asr 改成 local
prun --prefer ours --签名 "$s1"
ok "不落盘：GitHub 上还是那台的 local、这台还是 whisper，没推" '[[ $res == "结果 冲突" && $(远端 settings.json listen.wakeIdle listen.asr) == "[15, \"local\"]" && $(值 $T/here-偏好/settings.json listen.asr) == "[\"whisper\"]" ]]'
ok "列出新的一批（两项）和新签名" '[[ $(print -r -- "$out" | grep -c "^冲突 ") == 2 && $out == *listen.asr* && $(签名) != $s1 ]]'
prun --prefer ours --签名 "$(签名)"
ok "带新签名再选：两项都用这台的，推上去" '[[ $(远端 settings.json listen.wakeIdle listen.asr) == "[12, \"whisper\"]" ]] && main_same'

print "迁移后在旧位置改回已提交的值（还没重载）：下次点偏好目录和 GitHub 也改回去（#145 Mac 验收）"
newp; AUTO_RELOAD=0; 旧设置 here 12 soniox false; prun
旧设置 here 8 soniox false                                # 和代码里提交的一样：git 看来是干净的
prun
ok "偏好目录和 GitHub 上都回到 8" '[[ -z $(gh here status --porcelain -- $P_SET) && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[8]" && $(远端 settings.json listen.wakeIdle) == "[8]" ]]'
touch "$T/here-偏好.在用"; prun
ok "读上新位置后：存档删掉，再点不再导入" '[[ ! -e $T/here/.git/zhimo-prefs-imported/settings.json && $out != *设置改了* ]]'

print "代码那段停下（不在 main 上）：设置照样同步"
newp; prun_at other; prun; 新设置 other 15 soniox false; prun_at other
gh here checkout -qb 试试; prun
ok "设置改了、拿到 15，代码那段提示需要在 main 上" '[[ $out == *"设置改了 settings.json"* && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[15]" && $res == *需要在\ main* ]]'

print "主检出停在半截合并里：设置照样同步"
newp; prun_at other; prun; 新设置 other 15 soniox false; prun_at other
touch "$T/here/.git/MERGE_HEAD"; prun
ok "设置改了，代码那段说没做完的合并" '[[ $out == *"设置改了 settings.json"* && $res == *没做完的合并* ]]'
rm -f "$T/here/.git/MERGE_HEAD"

print -- "--只设置：只跑设置那段"
newp; prun --只设置
ok "迁移了，没跑代码那段" '[[ $out == *设置迁移* && $out != *"线 "* && -z $res && $prefs_result == 已同步 && $prefs_rc == 0 ]]'

prun --只设置
ok "两端相同，偏好无变化并成功退出" '[[ $prefs_rc == 0 && $prefs_result == 无变化 && -z $res ]]'

print "偏好目录被删掉了：照本机的 prefs 分支重建，没推的设置提交还在，不再算第一次"
newp; prun; 新设置 here 12 soniox false; gh here remote set-url origin "$T/没有这个.git"; prun   # 没网：先记在本机
rm -rf "$T/here-偏好"; gh here remote set-url origin "$T/origin.git"
prun
ok "重建了、值还是 12、推上去了，没有设置迁移" '[[ -e $T/here-偏好/settings.json && $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[12]" && $(远端 settings.json listen.wakeIdle) == "[12]" && $out != *设置迁移* ]] && main_same'

print "迁移后没重载就再点：一直报设置迁移（Hammerspoon 还在读旧文件），不说设置改了；重载后才说"
newp; AUTO_RELOAD=0; prun_at other; prun; 新设置 other 15 soniox false; prun_at other
prun
ok "没重载：拉到了 15，但报设置迁移、不报设置改了" '[[ $(值 $T/here-偏好/settings.json listen.wakeIdle) == "[15]" && $out == *设置迁移* && $out != *设置改了* ]]'
touch "$T/here-偏好.在用"; 新设置 other 16 soniox false; prun_at other; prun
ok "重载后（有 偏好.在用）：报设置改了，不再报迁移" '[[ $out == *"设置改了 settings.json"* && $out != *设置迁移* ]]'

print "偏好目录里的文件不是合法 JSON：不发布它，代码那段照常"
newp; prun; print '{ "listen.wakeIdle": 12, ' > "$T/here-偏好/settings.json"; prun
ok "发布行说 settings.json 不是合法 JSON，结果照常" '[[ $out == *"发布 settings.json 不是合法的 JSON"* && $res == "代码结果 最新" ]] && main_same'

print "推送被拒：设置失败，代码仍然检查，下次点再推"
newp; prun; 新设置 here 12 soniox false; gh here remote set-url --push origin "$T/推不上.git"
prun
ok "推送失败显示去敏原因，代码照常检查" '[[ $prefs_rc == 2 && $prefs_result == 失败 && $out == *没推上*找不到远端仓库*下次点检查更新会再推* && $out != *推不上.git* && $res == "代码结果 最新" && $(远端 settings.json listen.wakeIdle) == "[8]" ]]'
gh here remote set-url --push origin "$T/origin.git"
prun
ok "再点就推上了" '[[ $out == *"已发布到 GitHub"* && $(远端 settings.json listen.wakeIdle) == "[12]" ]] && main_same'

print "连不上 GitHub：设置先记在本机"
newp; prun; gh here remote set-url origin "$T/没有这个.git"
prun --只设置
ok "没有待推提交时获取失败，给出去敏原因" '[[ $prefs_rc == 2 && $prefs_result == 失败 && $out == *"发布 这次没同步设置：找不到远端仓库"* && $out != *没有这个.git* && -z $res ]]'
新设置 here 12 soniox false
prun
ok "说先记下，提交了，代码那段说找不到远端仓库" '[[ $prefs_rc == 2 && $prefs_result == 离线待推 && $out == *先记下* && $out != *没有这个.git* && -z $(git -C "$T/here-偏好" status --porcelain) && $res == *找不到远端仓库* ]]'

prun --只设置
ok "没有新的改动，已有本地提交仍是离线待推并保留具体原因" '[[ $prefs_rc == 2 && $prefs_result == 离线待推 && $out == *先记下*找不到远端仓库* && $out != *没有这个.git* && -z $res ]]'

print "GitHub 上还没有 prefs：首次同步失败"
new; rm -rf "$T/here-偏好"; prun --只设置
ok "说还没有设置分支，没建偏好目录，只设置返回失败" '[[ $out == *"发布 这次没同步设置：远端还没有设置分支（prefs）"* && ! -e $T/here-偏好 && $prefs_result == 失败 && $prefs_rc == 2 && -z $res ]]'

push_other 新提交.txt 新内容; prun
ok "缺少 prefs 时仍快进，分别报告两段结果" '[[ $prefs_rc == 2 && $prefs_result == 失败 && $res == "代码结果 已更新 1" && $(gh here rev-parse HEAD) == $(gh other rev-parse HEAD) ]]'

print "测试副本（设了 ZHIMO_ROOT、没设 ZHIMO_PREFS）：不碰设置"
newp; run
ok "没有设置那段的输出" '[[ $out != *发布* && $out != *设置* && $res == "结果 最新" ]]'

print "偏好目录不是这个仓库的检出：跳过"
newp; mkdir -p "$T/here-偏好"; git init -q "$T/here-偏好"; prun
ok "说不是这个仓库的检出，代码照常" '[[ $out == *不是这个仓库的检出* && $prefs_result == 失败 && $res == "代码结果 最新" ]]'

# ---- 骨骼包每次都核对（#146 Mac 验收：已下载的骨骼包坏了也要发现）。装机.sh 桩：--dry-run 按 $T/pack-mode 回话，真的跑一次记一笔
pack_repo() {
  new; rm -f "$T/pack-mode" "$T/pack-real"
  mkdir -p "$T/other/integrations/natsume-hammerspoon/hammerspoon/plugins/natsume"
  print -r -- '-- 测试桩' > "$T/other/integrations/natsume-hammerspoon/hammerspoon/plugins/natsume/natsume.lua"
  push_other 装机.sh 'R=${0:A:h}; T=${R:h}
if [[ ${2:-} == --dry-run ]]; then
  case $(cat "$T/pack-mode") in
    ok)  print "  目标  $R/桌面骨骼包/宿主入口.local.json"; print "  不变  本机素材校验通过" ;;
    bad) print "  目标  $R/桌面骨骼包/宿主入口.local.json"; print "  当前文件是 LFS 指针或校验未通过"; print "  会从 Git LFS 获取" ;;
    *)   print "看不懂的输出" ;;
  esac
  exit 0
fi
print $(( $(cat "$T/pack-real" 2>/dev/null || print 0) + 1 )) > "$T/pack-real"
print "  已装  夏目桌面骨骼包，SHA-256 校验通过"'
  gh here pull -q origin main 2>/dev/null
}

print "骨骼包校验通过（--dry-run 说通过）：不跑真的，报最新、不建记录"
pack_repo; print ok > "$T/pack-mode"; run
ok "结果 最新，真的没跑" '[[ $res == "结果 最新" && ! -e $T/pack-real && ! -f $T/here/.git/zhimo-update-pending ]]'

print "骨骼包坏了（--dry-run 说不通过）：跑真的修复，交给面板重载、留记录等确认"
pack_repo; print bad > "$T/pack-mode"; run
h=$(gh here rev-parse HEAD)
ok "真的跑了一次，改了骨骼包，待生效 h h，结果 已更新 0" '[[ $(cat $T/pack-real) == 1 && $out == *"改了 桌面骨骼包/宿主入口.local.json"* && $out == *"待生效 $h $h"* && $res == "结果 已更新 0" ]]'
ok "建了更新记录和素材记录" '[[ -f $T/here/.git/zhimo-update-pending ]] && grep -Fxq "桌面骨骼包/宿主入口.local.json" "$T/here/.git/zhimo-update-assets"'

print -- "--dry-run 的输出认不出：照样跑真的"
pack_repo; print 乱 > "$T/pack-mode"; run
ok "真的跑了一次" '[[ $(cat $T/pack-real) == 1 ]]'

publish_lfs_asset() {
  gh other lfs install --local &&
    cp "$T/asset" "$T/other/asset.sample" &&
    gh other add -- asset.sample &&
    cmp -s "$T/asset" "$T/other/.git/lfs/objects/${oid[1,2]}/${oid[3,4]}/$oid" &&
    gh other commit -qm 'Add LFS fixture asset' &&
    gh other push -q origin main
}

if (export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; command -v git-lfs >/dev/null); then
  new
  print -n 'fixture asset' > "$T/asset"
  oid=$(shasum -a 256 < "$T/asset" | cut -d' ' -f1)
  gh here config filter.lfs.process ''
  gh here config filter.lfs.smudge cat
  gh here config filter.lfs.clean cat
  gh here config lfs.url "file://$T/missing-lfs"
  push_other .gitattributes '*.sample filter=lfs -text'
  publish_lfs_asset || exit 1
  run
  ok "指针保留素材的 SHA-256" 'grep -Fq "$oid" "$T/here/asset.sample"'
  ok "Git 推进后，下载失败的素材仍是指针" '[[ $res == *素材没下载全* ]] && grep -Fq "$oid" "$T/here/asset.sample"'
  object="$T/here/.git/lfs/objects/${oid[1,2]}/${oid[3,4]}/$oid"
  mkdir -p "${object:h}"
  cp "$T/asset" "$object"
  run
  ok "Git 已追平时仍补齐素材并保留重载路径" 'cmp -s "$T/asset" "$T/here/asset.sample" && [[ $res == "结果 已更新 0" && $out == *"改了 asset.sample"* ]]'

  # 同 HEAD、没有更新记录、工作区是 LFS 指针的 here（#146）；$1 给了就同时放一个 装机.sh 桩（第一次校验失败）
  same_head_repo() {
    new
    gh here config filter.lfs.process ''
    gh here config filter.lfs.smudge cat
    gh here config filter.lfs.clean cat
    gh here config lfs.url "file://$T/missing-lfs"
    push_other .gitattributes '*.sample filter=lfs -text'
    if [[ -n ${1:-} ]]; then
      rm -f "$T/validate-attempts"
      mkdir -p "$T/other/integrations/natsume-hammerspoon/hammerspoon/plugins/natsume"
      print -r -- '-- 测试桩' > "$T/other/integrations/natsume-hammerspoon/hammerspoon/plugins/natsume/natsume.lua"
      push_other 装机.sh 'marker="${0:A:h}/../validate-attempts"
n=$(( $(cat "$marker" 2>/dev/null || print 0) + 1 ))
print $n > "$marker"
(( n > 1 )) || { print "  校验 测试中的暂时失败"; exit 1; }
print "  不变  本机素材校验通过"'
    fi
    publish_lfs_asset || exit 1
    gh here pull -q origin main 2>/dev/null
    same_head=$(gh here rev-parse HEAD)
    object="$T/here/.git/lfs/objects/${oid[1,2]}/${oid[3,4]}/$oid"
  }
  records() { [[ -f $T/here/.git/zhimo-update-pending && -f $T/here/.git/zhimo-update-assets ]] }
  no_records() { [[ ! -f $T/here/.git/zhimo-update-pending && ! -f $T/here/.git/zhimo-update-assets ]] }

  print "Git 已追平、没有更新记录、素材还是 LFS 指针：照样补齐，留记录等确认（#146）"
  same_head_repo
  ok "前提：和 GitHub 同一提交、没有更新记录、工作区是指针" '[[ $same_head == $(gh other rev-parse HEAD) ]] && no_records && grep -Fq "$oid" "$T/here/asset.sample"'
  run
  ok "缓存里没有素材：待重试，不建记录" '[[ $res == *待重试*素材没下载全* ]] && no_records && grep -Fq "$oid" "$T/here/asset.sample"'
  mkdir -p "${object:h}"; cp "$T/asset" "$object"
  run
  ok "补齐素材、逐字节一致，按改到的素材交给面板重载" 'cmp -s "$T/asset" "$T/here/asset.sample" && [[ $res == "结果 已更新 0" && $out == *"改了 asset.sample"* ]]'
  ok "输出待生效（两个提交一样），建更新记录和素材记录" '[[ $out == *"待生效 $same_head $same_head"* && $(gh here rev-parse HEAD) == $same_head ]] && records && grep -Fxq asset.sample "$T/here/.git/zhimo-update-assets"'
  run
  ok "没确认生效就再点：仍交给面板重载，不报最新" '[[ $res == "结果 已更新 0" && $out == *"改了 asset.sample"* && $out == *"待生效 $same_head $same_head"* ]]'
  ok "确认后两份记录都删掉" 'NATSUME_CODE_REPO=$T/here ZHIMO_ROOT=$T/here zsh "$HERE/update.sh" --ack $same_head $same_head && no_records'
  run
  ok "素材齐了、确认过再点：直接报最新" '[[ $res == "结果 最新" ]]'

  print "只补了素材、桌宠素材校验失败：下次点没有指针了也照样重新校验"
  same_head_repo 装机桩
  mkdir -p "${object:h}"; cp "$T/asset" "$object"
  run
  ok "第一次校验失败：待重试，素材已补上，记录留着" '[[ $(cat $T/validate-attempts) == 1 && $res == *待重试*桌宠素材校验失败* ]] && cmp -s "$T/asset" "$T/here/asset.sample" && records'
  run
  ok "再点：没有指针也重新校验，交给面板重载" '[[ $(cat $T/validate-attempts) == 2 && $res == "结果 已更新 0" && $out == *"改了 asset.sample"* && $out == *"待生效 $same_head $same_head"* ]]'
else
  print "  ○ 跳过素材重试用例（更新脚本的 PATH 里没有 git-lfs）"
fi

print "PRO-745：旧名偏好、两台错开更新和较旧的新名文件"
newp
old_set=设置.json old_voc=语音词表.json old_menu=右键菜单.json # rename:keep-legacy
git clone -q -b prefs "$T/origin.git" "$T/old-mac"
git -C "$T/old-mac" mv settings.json "$old_set"
git -C "$T/old-mac" mv voice-vocabulary.json "$old_voc"
git -C "$T/old-mac" mv context-menu.json "$old_menu"
printf '%s merge=zhimo-prefs\n' "$old_set" "$old_voc" "$old_menu" > "$T/old-mac/.gitattributes"
git -C "$T/old-mac" add -- .gitattributes
git -C "$T/old-mac" commit -qm "旧版的三份偏好"
git -C "$T/old-mac" push -q origin prefs
old_head=$(git -C "$T/old-mac" rev-parse HEAD)
old_same() {
  [[ $(git -C "$T/origin.git" rev-parse "prefs:$1") == $(git -C "$T/origin.git" rev-parse "$old_head:$1") ]]
}
gh other fetch -q origin prefs
gh other worktree add -q --track -b prefs "$T/other-偏好" origin/prefs
prun --只设置
ok "只有旧名时：补齐三个新名，三个旧 Git 对象都保持原样" '
  [[ $prefs_rc == 0 && -f $T/here-偏好/settings.json && -f $T/here-偏好/voice-vocabulary.json &&
     -f $T/here-偏好/context-menu.json ]] && old_same "$old_set" && old_same "$old_voc" && old_same "$old_menu"'
新设置 here 12 soniox false
touch -t 200101010000 "$T/here-偏好/settings.json"
prun --只设置
ok "新旧同在时：即使新名时间更早也保留新名的 12" '
  [[ $prefs_rc == 0 && $(远端 settings.json listen.wakeIdle) == "[12]" && $(远端 "$old_set" listen.wakeIdle) == "[8]" ]]'
新设置 other 8 soniox true
prun_at other --只设置
ok "两台各自从旧名创建新名：按共同旧名识别各自改过的项" '
  [[ $prefs_rc == 0 && $(远端 settings.json listen.wakeIdle roam.mouse) == "[12, true]" ]] && old_same "$old_set"'
git -C "$T/old-mac" pull -q --ff-only origin prefs
设置文本 8 whisper false > "$T/old-mac/$old_set"
git -C "$T/old-mac" commit -qm "旧版改听写引擎" -- "$old_set"
git -C "$T/old-mac" push -q origin prefs
old_head=$(git -C "$T/old-mac" rev-parse HEAD)
新设置 here 16 soniox false
prun --只设置
combined='[16, "whisper"]'
ok "两台错开：新版 16 和旧版 whisper 逐项合进新名，旧名仍是旧版那次提交的内容" '
  [[ $prefs_rc == 0 && $(远端 settings.json listen.wakeIdle listen.asr) == "$combined" &&
     $(远端 "$old_set" listen.wakeIdle) == "[8]" ]] && old_same "$old_set"'
prun --只设置
ok "再同步一遍既不重复导入，也不重写旧名" '
  [[ $prefs_result == 无变化 && $(远端 settings.json listen.wakeIdle listen.asr) == "$combined" ]] && old_same "$old_set"'

print "\n$pass 过，$fail 失败"
(( fail == 0 ))
