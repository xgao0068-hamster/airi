#!/bin/zsh
# Switch a Mac to the fork or restore its previous setup.
set -uo pipefail
source "${0:A:h}/lifecycle.zsh"

fail() { print -ru2 -- "$1"; exit 1; }
usage() {
  print 'Usage: switch.sh [--dry-run] [--pre-release <commit>]'
  print '       switch.sh [--dry-run] --rollback --to-old [<old-main-commit>]'
  exit 2
}
dry=0
rollback=0
pre_release=
old_commit=
while (( $# )); do
  case $1 in
    --dry-run|-n) dry=1; shift ;;
    --pre-release) [[ -n ${2:-} && -z $pre_release ]] || usage; pre_release=$2; shift 2 ;;
    --rollback)
      [[ ${2:-} == --to-old ]] || usage
      rollback=1
      shift 2
      if [[ -n ${1:-} && $1 != -* ]]; then old_commit=$1; shift; fi
      ;;
    *) usage ;;
  esac
done
(( ! rollback )) || [[ -z $pre_release ]] || usage
[[ -z $pre_release ]] || test_machine || fail 'Set zhimo.preReleaseMachine on the designated test Mac first.'
[[ -z $pre_release || $pre_release =~ '^[0-9a-f]{40}$' ]] || fail 'Use the full pre-release commit SHA.'

prefs_repo=$(prefs_checkout)
assets_root=$(assets_checkout "$prefs_repo")
target=$code_repo/integrations/natsume-hammerspoon
files="$integration/lifecycle-files.py"
hs_bin=${NATSUME_HS:-hs}
if [[ $hs_bin == hs ]] && ! command -v hs >/dev/null; then
  hs_bin=/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs
fi

cg() { git -C "$code_repo" "$@"; }
pg() { git -C "$prefs_repo" "$@"; }
clean() {
  local changes
  changes=$(git -C "$1" status --porcelain --untracked-files=normal) &&
    [[ -z $changes && -z $(git -C "$1" ls-files --unmerged) ]]
}
hs_query() { "$hs_bin" -q -n -t 2 -c "$1" </dev/null 2>/dev/null; }
reload_and_check() {
  local expected=$1
  local end=$(( SECONDS + 30 ))
  if ! hs_query 'natsumeSwitchReload = hs.timer.doAfter(0.3, hs.reload)' >/dev/null; then
    open -a Hammerspoon || return 1
  fi
  # Let the scheduled reload run before checking the new process state.
  sleep 1
  while (( SECONDS < end )); do
    if [[ $(hs_query 'return require("core.paths").root') == "$expected" &&
          $(hs_query 'return tostring(natsume and natsume.visible and natsume.visible())') == true ]]; then
      return 0
    fi
    sleep 1
  done
  return 1
}
restore_local_settings() {
  local key value
  for key in assets prefs; do
    value=$(python3 -I "$files" read "$key") || return 1
    case $key in
      assets) key=zhimo.assetsRoot ;;
      prefs) key=zhimo.prefsRepoRoot ;;
    esac
    if [[ -n $value ]]; then defaults write "$bundle_id" "$key" -string "$value" || return 1
    elif local_setting "$key" >/dev/null; then defaults delete "$bundle_id" "$key" || return 1
    fi
  done
}
clear_record() {
  local destination
  destination=$(mktemp -d "$state_dir/switch-history.XXXXXXXX") &&
    mv -- "$switch_record" "$destination"
}
old_renderer="$old_app/夏目渲染器.sh" # rename:keep-legacy

if (( rollback )); then
  [[ -r $switch_record/snapshot.json ]] || fail 'The switch record is missing. Restore the original links and hooks from a backup.'
  prefs_repo=$(python3 -I "$files" read checkout) || exit 1
  [[ -n $old_commit ]] || old_commit=$(python3 -I "$files" read commit) || exit 1
  [[ -n $old_commit ]] || fail 'The previous commit was not recorded. Pass the old main commit.'
  git_root "$prefs_repo" && clean "$prefs_repo" || fail 'The settings checkout is missing or has local changes.'
  old_commit=$(pg rev-parse --verify --end-of-options "$old_commit^{commit}") || exit 1
  pg cat-file -e "${old_commit}:$old_renderer" 2>/dev/null ||
    fail 'The recorded commit has no old renderer. Pass the old main commit.'
  pg merge-base --is-ancestor "$old_commit" refs/remotes/origin/main ||
    fail 'The rollback commit must be on the settings repository main branch.'
  print -r -- "Detach the settings checkout at $old_commit."
  print 'Back up new settings. Restore the original Hammerspoon links and Claude Code hooks.'
  print 'Remove the fork marker. Build the old renderer, reload Hammerspoon, and check that Natsume is visible.'
  (( dry )) && exit 0
  lock_switch || fail 'Another Natsume switch is in progress.'
  [[ -r $switch_record/snapshot.json ]] || fail 'The switch was already rolled back.'
  pg switch --detach "$old_commit" || exit 1
  backup=$(python3 -I "$files" backup-settings "$prefs_dir") || exit 1
  print -r -- "Settings backup: $backup"
  python3 -I "$files" restore && restore_local_settings || exit 1
  rm -f -- "$code_marker" "$state_dir/pre-release" || exit 1
  zsh "$prefs_repo/$old_renderer" || exit 1
  reload_and_check "${prefs_repo:A}/$old_app/hammerspoon" ||
    fail 'Hammerspoon did not verify the old setup. The switch record is ready for a retry.'
  clear_record || exit 1
  print 'Restored the old checkout. Settings saved after the switch are in the backup.'
  exit 0
fi

[[ ! -e $code_marker && ! -e $switch_record ]] ||
  fail 'A Natsume switch is already recorded. Use install.sh for repairs or roll back the switch.'

print '1. Check the code checkout, settings checkout, asset pack, and prefs worktree.'
if [[ ! -e $code_repo && ! -L $code_repo ]]; then
  branch=main
  [[ -z $pre_release ]] || branch=dev
  print -r -- "   Clone $fork_url at $branch into $code_repo."
fi
[[ -z $pre_release ]] || print -r -- "   Use pinned dev commit $pre_release on the test Mac."
print -r -- "   Asset path (zhimo.assetsRoot): $assets_root"
print '2. Record the links, hooks, and current settings repository commit.'
print '3. Build the fork renderer.'
print '4. Set assetsRoot and prefsRepoRoot, link the fork config, remove the two old links, and replace the hooks.'
print '5. Set up the voice environment, reload Hammerspoon, and check the config path and visible renderer.'
print -r -- "6. Write the fork marker $code_marker."

if (( dry )) && [[ ! -e $code_repo && ! -e $prefs_repo ]]; then
  print '   Install the private assets and prefs worktree before the first switch.'
  exit 0
fi
git_root "$prefs_repo" && clean "$prefs_repo" || fail 'The settings checkout is missing or has local changes.'
prefs_branch=$(pg symbolic-ref -q --short HEAD)
[[ $prefs_branch == main || ( -n $pre_release && $prefs_branch == dev ) ]] ||
  fail 'Use main in the settings checkout. A test Mac can also use dev.'
prefs_commit=$(pg rev-parse HEAD) || exit 1
prefs_common=$(pg rev-parse --path-format=absolute --git-common-dir) || exit 1
[[ -f $prefs_dir/.git && $(git -C "$prefs_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) == "$prefs_common" ]] ||
  fail 'Set up the prefs worktree from the settings checkout before switching.'
if [[ ! -f $prefs_dir/settings.json || ! -f $prefs_dir/voice-vocabulary.json || ! -f $prefs_dir/context-menu.json ]]; then
  [[ -f $prefs_dir/设置.json && -f $prefs_dir/语音词表.json && -f $prefs_dir/右键菜单.json ]] || # rename:keep-legacy
    fail 'The prefs worktree must have all three settings files.'
fi
if [[ ! -e $code_repo && ! -L $code_repo ]]; then
  if (( ! dry )); then
    GIT_LFS_SKIP_SMUDGE=1 git clone --branch "$branch" "$fork_url" "$code_repo" || exit 1
    [[ -z $pre_release ]] || cg switch --detach "$pre_release" || exit 1
  fi
fi
if [[ -e $code_repo || -L $code_repo ]]; then
  git_root "$code_repo" && clean "$code_repo" || fail 'The fork checkout is missing or has local changes.'
  if [[ -n $pre_release ]]; then
    [[ $(cg rev-parse HEAD) == "$pre_release" ]] &&
      cg merge-base --is-ancestor "$pre_release" refs/remotes/origin/dev ||
      fail 'Check out the given fork dev commit before switching.'
  else
    [[ $(cg symbolic-ref -q --short HEAD) == main ]] || fail 'Use main in the fork checkout.'
  fi
else
  target=$integration
fi
pack=$(pack_path "$target")
[[ $assets_root == /* && -n $pack && -s $assets_root/$pack ]] ||
  fail 'Set zhimo.assetsRoot and assemble the asset pack first with the settings checkout installer (夏目素材).'
python3 -I "$files" plan "$target" || exit 1
(( dry )) && exit 0

lock_switch || fail 'Another Natsume switch is in progress.'
python3 -I "$files" snapshot "$target" "${prefs_repo:A}" "$prefs_commit" \
  "$(local_setting zhimo.assetsRoot)" "$(local_setting zhimo.prefsRepoRoot)" || exit 1
if ! NATSUME_ASSETS_ROOT=$assets_root zsh "$target/renderer.sh"; then
  clear_record
  fail 'The fork renderer did not build.'
fi
finish_switch() {
  defaults write "$bundle_id" zhimo.assetsRoot -string "$assets_root" &&
    defaults write "$bundle_id" zhimo.prefsRepoRoot -string "${prefs_repo:A}" &&
    python3 -I "$files" switch-links "$target" &&
    install_hooks "$target" "$prefs_repo" &&
    ZHIMO_NO_RELOAD=1 zsh "$target/env.sh" &&
    reload_and_check "${target:A}/hammerspoon" &&
    python3 -I "$files" mark pre-release "$pre_release" &&
    python3 -I "$files" mark code-repo "${code_repo:A}"
}
if ! finish_switch; then
  print -u2 'The switch failed. Restoring the previous links, hooks, and settings.'
  if python3 -I "$files" restore && restore_local_settings; then
    rm -f -- "$state_dir/pre-release"
    if [[ -e $HOME/.hammerspoon/init.lua ]]; then
      hs_query 'natsumeSwitchReload = hs.timer.doAfter(0.3, hs.reload)' >/dev/null ||
        fail 'Reload the restored Hammerspoon settings. The switch record is still available.'
    fi
    clear_record
  fi
  exit 1
fi
print 'Natsume is running from the fork.'
