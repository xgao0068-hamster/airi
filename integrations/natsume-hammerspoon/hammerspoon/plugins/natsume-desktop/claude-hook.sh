#!/bin/sh
# 夏目桌面互动 · 盯着 Claude Code：Claude Code 的用户级钩子（~/.claude/settings.json，由 install_hooks.py 合并进去）调它，
#   claude-hook.sh start   UserPromptSubmit（开始一轮）
#   claude-hook.sh wait    Notification（要你批准 / 回答）
#   claude-hook.sh done    Stop（一轮做完）
# 从 stdin 读钩子给的 JSON，往 ~/Library/Caches/zhimo-natsume/claude.log 追加一行，插件 natsume-desktop 的 watch/claude.lua 盯着读。
# 只写：时间、哪一种、Notification 的类型、session_id 前 8 位、cwd 最后一段（项目名）、是哪个 App（命令行或 Claude App 的 bundle ID）。
# 不写 Claude 说的话、你打的字、transcript：prompt、message、last_assistant_message、transcript_path 一律不读。
# 钩子是 async 的，这里出什么错都只是不记这一行，不影响 Claude Code。解析用系统自带的 plutil（macOS 都有，几毫秒）。

ev=${1:-}
case $ev in start|wait|done) ;; *) exit 0 ;; esac
in=$(cat)
get() { printf '%s' "$in" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null; }
esc() { printf '%s' "$1" | /usr/bin/tr -d '\000-\037\\"'; }   # 去掉控制字符、反斜杠、引号，剩下的直接放进 JSON 字符串

sid=$(get session_id | /usr/bin/cut -c1-8)
cwd=$(get cwd)
type=''
[ "$ev" = wait ] && type=$(get notification_type)
app=${__CFBundleIdentifier:-${TERM_PROGRAM:-}}

dir=$HOME/Library/Caches/zhimo-natsume
[ -d "$dir" ] || /bin/mkdir -p "$dir" 2>/dev/null
printf '{"t":%s,"ev":"%s","type":"%s","session":"%s","project":"%s","app":"%s"}\n' \
  "$(/bin/date +%s)" "$ev" "$(esc "$type")" "$(esc "$sid")" "$(esc "${cwd##*/}")" "$(esc "$app")" >> "$dir/claude.log" 2>/dev/null
exit 0
