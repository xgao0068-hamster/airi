# 夏目桌面互动 · 丙1 命令跑完：zsh 每跑完一条命令，跑了 5 秒以上的往 ~/Library/Caches/zhimo-natsume/cmd.log 追加一行 JSON，
# Hammerspoon 插件 natsume-desktop 盯着这个文件，够设置的秒数、而且你此刻不在那个命令行里时，她说一句。
# 11-07 另写 fail.log：失败的命令（不论长短）和失败后第一次成功，给「注意到你的状态」数同一个窗口里连着报了几次错。
# 由个人设置仓库 zhimo-dotfiles 里的 应用/zsh/zshrc 一行 source（三台 Mac 共用）。不用 hs -c：Hammerspoon 没开时它会弹窗。
#
# 只记可执行命令的末段名称（去掉路径），不记参数。命令开头的 VAR=1、sudo、time 等前缀跳过。
# 用 add-zsh-hook 追加，不冲掉 Warp 和纸墨提示符自己的钩子。

zmodload zsh/datetime 2>/dev/null
autoload -Uz add-zsh-hook

typeset -g _zn_log=$HOME/Library/Caches/zhimo-natsume/cmd.log
typeset -g _zn_fail=$HOME/Library/Caches/zhimo-natsume/fail.log   # 11-07 连着报错：失败的、失败后第一次成功的（不论长短）
typeset -gi _zn_nf=0
[[ -d ${_zn_log:h} ]] || mkdir -p ${_zn_log:h} 2>/dev/null

_zn_preexec() {
  setopt localoptions extendedglob
  typeset -g _zn_t0=$EPOCHREALTIME
  local -a words
  words=("${(@z)1}")
  typeset -g _zn_cmd='' _zn_has_args=false
  local i word
  for (( i = 1; i <= ${#words}; i++ )); do
    word=${words[i]}
    [[ $word == (sudo|time|env|noglob|command|nocorrect|exec|[A-Za-z_][A-Za-z_0-9]#=*) ]] && continue
    word=${(Q)word}
    [[ $word == [[:alnum:]_./+-]## && $word != -* ]] || break
    _zn_cmd=${word:t}
    local next=${words[i+1]}
    [[ -n $next && $next != (';'|'&&'|'||'|'|'|'&'|'('|')'|'<'|'>'|$'\n') ]] && _zn_has_args=true
    break
  done
}

_zn_precmd() {
  local st=$?
  [[ -n $_zn_t0 ]] || return 0
  local d=$(( EPOCHREALTIME - _zn_t0 ))
  local c=$_zn_cmd
  local has_args=$_zn_has_args
  unset _zn_t0 _zn_cmd _zn_has_args
  # 「注意到你的状态」连着报错：只记退出码、命令第一个词、是哪个命令行窗口（tty），不记输出。Ctrl-C、挂起、没这个命令不算
  if (( st != 0 && st != 127 && st != 130 && st != 146 && st != 148 )); then
    (( _zn_nf++ ))
    print -r -- "{\"ev\":\"fail\",\"cmd\":\"${c%% *}\",\"code\":$st,\"tty\":\"${TTY:t}\",\"app\":\"${__CFBundleIdentifier:-$TERM_PROGRAM}\",\"t\":${EPOCHSECONDS}}" >>| $_zn_fail 2>/dev/null
  elif (( st == 0 && _zn_nf > 0 )); then
    _zn_nf=0
    print -r -- "{\"ev\":\"ok\",\"tty\":\"${TTY:t}\",\"t\":${EPOCHSECONDS}}" >>| $_zn_fail 2>/dev/null
  fi
  (( d >= 5 )) && [[ -n $c ]] || return 0
  print -r -- "{\"cmd\":\"$c\",\"hasArgs\":$has_args,\"secs\":${d%.*},\"code\":$st,\"app\":\"${__CFBundleIdentifier:-$TERM_PROGRAM}\",\"t\":${EPOCHSECONDS}}" >>| $_zn_log 2>/dev/null
  return 0
}

add-zsh-hook preexec _zn_preexec
add-zsh-hook precmd _zn_precmd
