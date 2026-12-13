#!/usr/bin/env bash
# Scan files for generic secrets: API keys, tokens, and private keys.
#
# This scan has generic patterns only. It has no personal keyword list.
# It prints the file, the line number, and the rule name. It never prints the matched text.
#
# Usage:
#   scan-secrets.sh --base <ref>   scan files added or changed since <ref> (default origin/dev)
#   scan-secrets.sh --all          scan all tracked files under the Natsume directories
#   scan-secrets.sh --dir <dir>    scan all files in a directory, with no git (for samples)
# Exit code: 0 when clean, 1 when a match is found, 2 for a usage error.
set -euo pipefail
export LC_ALL=C

scope=(integrations/natsume-hammerspoon scripts/natsume docs/zhimo .github)

# Format: rule name, then a PCRE pattern.
rules=(
  'aws-access-key-id|\b(AKIA|ASIA)[0-9A-Z]{16}\b'
  'github-token|\bgh[pousr]_[A-Za-z0-9]{36,}\b'
  'github-fine-grained-token|\bgithub_pat_[A-Za-z0-9_]{50,}\b'
  'slack-token|\bxox[abprs]-[A-Za-z0-9-]{10,}'
  'google-api-key|\bAIza[0-9A-Za-z_-]{35}\b'
  'stripe-live-key|\b[sr]k_live_[0-9A-Za-z]{20,}\b'
  'anthropic-api-key|\bsk-ant-[A-Za-z0-9_-]{20,}'
  'openai-style-api-key|\bsk-(proj-)?[A-Za-z0-9_-]{32,}'
  'linear-api-key|\blin_api_[A-Za-z0-9]{30,}'
  'private-key-block|-----BEGIN ([A-Z]+ )?PRIVATE KEY( BLOCK)?-----'
  'jwt|\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'
  'url-with-password|[a-z][a-z0-9+.-]*://[^/\s:@${}]+:[^/\s:@${}]{4,}@[^/\s]+'
  'assigned-secret|(?i)\b[a-z0-9_.-]*(api[_-]?key|secret|token|passw(or)?d)[a-z0-9_.-]*["'"'"']?\s*[:=]\s*["'"'"'][A-Za-z0-9/+_=.-]{24,}["'"'"']'
)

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

list="$(mktemp)"
trap 'rm -f "$list"' EXIT
root=.
case "$mode" in
  base) git diff --name-only --diff-filter=ACMR -z "$ref...HEAD" | tr '\0' '\n' >"$list" ;;
  all) git ls-files -z -- "${scope[@]}" | tr '\0' '\n' >"$list" ;;
  dir)
    root="$dir"
    (cd "$dir" && find . -type f | sed 's|^\./||') >"$list"
    ;;
esac

bad=0
count=0
while IFS= read -r path; do
  [ -n "$path" ] || continue
  [ -f "$root/$path" ] || continue
  count=$((count + 1))
  for rule in "${rules[@]}"; do
    name="${rule%%|*}"
    pattern="${rule#*|}"
    # -I skips binary files. -o with -n gives the line number. The sed removes the matched text.
    if hits="$(grep -I -n -o -P -- "$pattern" "$root/$path" 2>/dev/null | sed 's/:.*//')" && [ -n "$hits" ]; then
      for line in $hits; do
        echo "FAIL: $name: $path:$line"
      done
      bad=1
    fi
  done
done <"$list"

if [ "$bad" -eq 0 ]; then
  echo "scan-secrets: ok ($count files)"
fi
exit "$bad"
