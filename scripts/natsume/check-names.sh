#!/usr/bin/env bash
# Check that new files and code use English names only.
#
# Rules:
#   1. A file name or directory name has no non-ASCII character.
#   2. Lua, TypeScript, and Rust code has no non-ASCII character
#      after comments and string literals are removed.
#   3. `packages/i18n` values and `docs/` text are not checked.
#
# Usage:
#   check-names.sh --base <ref>   check files added, renamed, or changed since <ref> (default origin/dev)
#   check-names.sh --all          check all tracked files under the Natsume directories
#   check-names.sh --dir <dir>    check all files in a directory, with no git (for samples)
# Exit code: 0 when clean, 1 when a problem is found, 2 for a usage error.
set -euo pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
strip="$here/strip-code.py"
scope=(integrations/natsume-hammerspoon scripts/natsume)
skip_re='^(packages/i18n/|docs/)'

mode=base
ref=origin/dev
dir=
while [ $# -gt 0 ]; do
  case "$1" in
    --base) mode=base; ref="${2:?--base needs a ref}"; shift 2 ;;
    --all) mode=all; shift ;;
    --dir) mode=dir; dir="${2:?--dir needs a directory}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# Each line is a path. The root for reading the file is $root.
list="$(mktemp)"
trap 'rm -f "$list"' EXIT
root=.
case "$mode" in
  base)
    # Added and renamed paths get a name check. Added and modified paths get a code check.
    git diff --name-only --diff-filter=ACMR -z "$ref...HEAD" | tr '\0' '\n' >"$list"
    ;;
  all)
    git ls-files -z -- "${scope[@]}" | tr '\0' '\n' >"$list"
    ;;
  dir)
    root="$dir"
    (cd "$dir" && find . -type f | sed 's|^\./||') >"$list"
    ;;
esac

bad=0
report() { echo "FAIL: $1"; bad=1; }

while IFS= read -r path; do
  [ -n "$path" ] || continue
  if printf '%s' "$path" | grep -q -P '[^\x00-\x7F]'; then
    report "non-English character in the file or directory name: $path"
    continue
  fi
  if printf '%s' "$path" | grep -q -E "$skip_re"; then
    continue
  fi
  case "$path" in
    *.lua) lang=lua ;;
    *.ts|*.tsx|*.mts|*.cts) lang=ts ;;
    *.rs) lang=rust ;;
    *) continue ;;
  esac
  [ -f "$root/$path" ] || continue
  if python3 "$strip" "$lang" "$root/$path" | grep -n -P '[^\x00-\x7F]' >/dev/null; then
    report "non-English character in code (outside comments and strings): $path"
  fi
done <"$list"

if [ "$bad" -eq 0 ]; then
  echo "check-names: ok ($(wc -l <"$list" | tr -d ' ') files)"
fi
exit "$bad"
