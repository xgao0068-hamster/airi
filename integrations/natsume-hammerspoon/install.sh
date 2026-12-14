#!/bin/zsh
# Install Natsume links, the renderer, hooks, and the voice environment.
set -uo pipefail
source "${0:A:h}/lifecycle.zsh"

dry=0
links_only=0
for option in "$@"; do
  case $option in
    --dry-run|-n) dry=1 ;;
    --links-only) links_only=1 ;;
    *) print -u2 "Usage: install.sh [--dry-run] [--links-only]"; exit 2 ;;
  esac
done

files="$integration/lifecycle-files.py"
if [[ ! -f $code_marker ]]; then
  if (( links_only )); then
    print -u2 'Run switch.sh to install Natsume on this machine.'
    exit 1
  fi
  exec zsh "$integration/switch.sh" "$@"
fi
repo=$(<"$code_marker")
[[ $repo == /* ]] && git_root "$repo" || { print -u2 'The Natsume checkout in code-repo is unavailable.'; exit 1; }
target=$repo/integrations/natsume-hammerspoon
prefs_repo=$(prefs_checkout)
assets_root=$(assets_checkout "$prefs_repo")
if (( dry )); then
  python3 -I "$files" plan "$target" || exit 1
  if (( ! links_only )); then
    print -r -- "Check the asset pack in $assets_root (zhimo.assetsRoot)."
    print 'Build the renderer, install Claude Code hooks, and set up the voice environment.'
  fi
  exit 0
fi
lock_switch && [[ -f $code_marker && $(<"$code_marker") == "$repo" ]] ||
  { print -u2 'A Natsume switch is in progress. Retry the install after it finishes.'; exit 1; }
if (( links_only )); then
  python3 -I "$files" links "$target"
  exit $?
fi
pack=$(pack_path "$target")
[[ -n $pack && $assets_root == /* ]] || { print -u2 'Set zhimo.assetsRoot to the absolute asset directory.'; exit 1; }
prepare_pack "$prefs_repo" "$assets_root/$pack" || exit 1
NATSUME_ASSETS_ROOT=$assets_root zsh "$target/renderer.sh" || exit 1
python3 -I "$files" links "$target" || exit 1
install_hooks "$target" "$prefs_repo" || exit 1
zsh "$target/env.sh"
