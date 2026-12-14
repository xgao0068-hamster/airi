# Shared paths for installation, switching, and updating.
integration=${0:A:h}
state_dir=$HOME/.local/state/natsume
prefs_dir=${ZHIMO_PREFS:-$HOME/.local/state/纸墨/偏好}
code_marker=$state_dir/code-repo
switch_record=$state_dir/switch
bundle_id=${ZHIMO_BUNDLE_ID:-$(<"$integration/hammerspoon/core/bundle-id.txt")}
fork_url=https://github.com/xgao0068-hamster/airi
code_repo=$HOME/airi
default_prefs_repo=$HOME/自定义应用样式
old_app=Hammerspoon-界面设计

local_setting() { defaults read "$bundle_id" "$1" 2>/dev/null; }
prefs_checkout() {
  local repo
  repo=$(local_setting zhimo.prefsRepoRoot)
  print -r -- "${ZHIMO_ROOT:-${repo:-$default_prefs_repo}}"
}
assets_checkout() {
  local root
  root=$(local_setting zhimo.assetsRoot)
  print -r -- "${NATSUME_ASSETS_ROOT:-${root:-$1/$old_app/语音助手}}"
}
pack_path() {
  sed -nE 's/^[[:space:]]*modulePack[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' \
    "$1/hammerspoon/plugins/natsume/natsume.lua"
}
prepare_pack() {
  local repo=$1 pack=$2
  [[ -f "$repo/装机.sh" && -n $pack ]] || return 1
  local report
  if report=$(zsh "$repo/装机.sh" 夏目素材 --dry-run 2>&1) &&
      [[ $report == *"不变  本机素材校验通过"* && -s $pack ]]; then
    return 0
  fi
  zsh "$repo/装机.sh" 夏目素材 && [[ -s $pack ]]
}
test_machine() {
  case $(local_setting zhimo.preReleaseMachine) in
    1|true) return 0 ;;
    *) return 1 ;;
  esac
}
install_hooks() {
  python3 -I "$1/hammerspoon/plugins/natsume-desktop/install_hooks.py" --replace-from \
    "$2/$old_app/hammerspoon/plugins/natsume-desktop/claude-hook.sh"
}
git_root() {
  [[ $1 == /* && -d $1 && $(git -C "$1" rev-parse --show-toplevel 2>/dev/null) == ${1:A} ]]
}
lock_switch() {
  local lock_file="$state_dir/switch.lock"
  mkdir -p -- "$state_dir" && zmodload zsh/system &&
    : >> "$lock_file" && zsystem flock -t 0 -f switch_lock "$lock_file"
}
