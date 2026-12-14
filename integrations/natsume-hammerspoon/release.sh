#!/bin/zsh
# Verify a fork dev commit and advance main on macOS.
set -uo pipefail
source "${0:A:h}/lifecycle.zsh"

fail() { print -ru2 -- "Release stopped: $1"; exit 1; }
dry=0
yes=0
commit=
for value in "$@"; do
  case $value in
    --dry-run|-n) dry=1 ;;
    --yes|-y) yes=1 ;;
    -*) fail 'Usage: release.sh [--dry-run] [--yes] [<commit>]' ;;
    *) [[ -z $commit ]] || fail 'Give one release commit.'; commit=$value ;;
  esac
done
[[ $(uname -s) == Darwin ]] || fail 'Run this command on a Mac.'

repo=${integration:h:h}
g() { git -C "$repo" "$@"; }
fetch_url=$(g remote get-url origin) || exit 1
push_url=$(g remote get-url --push origin) || exit 1
[[ $push_url == "$fetch_url" ]] || fail 'Use the same fork URL for fetch and push.'
case $fetch_url in
  "$fork_url"|"$fork_url.git"|file:///*) ;;
  *) fail 'Set origin to the HTTPS fork URL or a local file:// fixture.' ;;
esac
g fetch -q origin refs/heads/main:refs/remotes/origin/main refs/heads/dev:refs/remotes/origin/dev ||
  fail 'Fetch fork main and dev first.'
target=$(g rev-parse --verify --end-of-options "${commit:-origin/dev}^{commit}") || exit 1
main=$(g rev-parse --verify refs/remotes/origin/main) || exit 1
g merge-base --is-ancestor "$target" refs/remotes/origin/dev ||
  fail 'The target must be on fork dev.'
g merge-base --is-ancestor "$main" "$target" || fail 'The release must fast-forward main.'

print -r -- "Check the Natsume CI run for $target."
run=$(gh run list --repo "${fork_url#https://github.com/}" --workflow natsume-ci.yml --branch dev \
  --event workflow_dispatch --commit "$target" --limit 1 \
  --json status,conclusion,headSha --jq '.[0] | select(.status == "completed" and .conclusion == "success") | .headSha') ||
  fail 'GitHub did not return the Natsume CI run.'
[[ $run == "$target" ]] || fail 'The latest manual Natsume CI run for this dev commit must pass.'

temp=$(mktemp -d "${TMPDIR:-/tmp}/natsume-release.XXXXXXXX") || exit 1
trap 'rm -rf -- "$temp"' EXIT
integration_path=integrations/natsume-hammerspoon
g archive "$target" -- "$integration_path" | tar -xf - -C "$temp" || fail 'Could not extract the target integration.'
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
print 'Build the renderer from the target commit.'
cargo build --locked --release --manifest-path "$temp/$integration_path/engine/renderer/Cargo.toml" ||
  fail 'The target renderer did not build.'

if (( dry )); then
  print -r -- "Dry run passed. main can advance from $main to $target."
  exit 0
fi
if (( ! yes )); then
  [[ -t 0 ]] || fail 'Use --yes to confirm release from a non-interactive shell.'
  read -q "?Advance main to $target? [y/N] " || exit 1
  print
fi
g push origin "${target}:refs/heads/main" || fail 'The push failed. Fetch and check the release again.'
print -r -- "Released $target on fork main."
