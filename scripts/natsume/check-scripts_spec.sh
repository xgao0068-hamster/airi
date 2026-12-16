#!/usr/bin/env bash
# Tests for check-names.sh and scan-secrets.sh.
# A `grep` stub rejects `-P`, as the macOS grep does. The fixtures are built at run time, so this file has
# no non-English name and no text that looks like a secret.
# Usage: bash scripts/natsume/check-scripts_spec.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
ok() {
  if eval "$2"; then echo "  ok: $1"; pass=$((pass + 1)); else echo "  FAIL: $1"; fail=$((fail + 1)); fi
}

real_grep="$(command -v grep)"
real_python="$(command -v python3)"
mkdir -p "$T/stubs"
cat >"$T/stubs/grep" <<STUB
#!/bin/sh
for arg in "\$@"; do
  case "\$arg" in
    --) break ;;
    --*) ;;
    -*P*) echo "grep: invalid option -- P" >&2; exit 2 ;;
  esac
done
exec "$real_grep" "\$@"
STUB
chmod +x "$T/stubs/grep"
export PATH="$T/stubs:$PATH"

run() { out="$(bash "$here/$1" --dir "$2" 2>&1)"; code=$?; }

# Two bytes of one CJK character in UTF-8, plus the third.
wide="$(printf '\344\270\255')"
mkdir -p "$T/clean" "$T/badname" "$T/badcode" "$T/secret"
printf -- '-- %s\nlocal name = "%s"\n' "$wide" "$wide" >"$T/clean/ok.lua"
: >"$T/badname/$wide.txt"
printf 'local %s = 1\n' "$wide" >"$T/badcode/bad.lua"
printf 'first line\nid %s%s\n' AKI AABCDEFGHIJKLMNOP >"$T/secret/key.txt"
printf -- '-----BEGIN %s KEY-----\n' PRIVATE >"$T/secret/block.txt"
printf 'API_KEY = "%s"\n' abcdefghijklmnopqrstuvwx0123 >"$T/secret/assigned.txt"

echo "check-names.sh"
run check-names.sh "$T/clean"
ok "passes a clean directory" '[ $code -eq 0 ] && [ "$out" = "check-names: ok (1 files)" ]'
run check-names.sh "$T/badname"
ok "fails for a non-English file name" '[ $code -eq 1 ] && echo "$out" | grep -q "file or directory name"'
run check-names.sh "$T/badcode"
ok "fails for a non-English identifier" '[ $code -eq 1 ] && echo "$out" | grep -q "character in code"'

echo "scan-secrets.sh"
run scan-secrets.sh "$T/clean"
ok "passes a clean directory" '[ $code -eq 0 ] && [ "$out" = "scan-secrets: ok (1 files)" ]'
run scan-secrets.sh "$T/secret"
ok "reports the rule, the file, and the line" '[ $code -eq 1 ] && echo "$out" | grep -q "aws-access-key-id: key.txt:2" && echo "$out" | grep -q "private-key-block: block.txt:1" && echo "$out" | grep -q "assigned-secret: assigned.txt:1"'
ok "never prints the matched text" '! echo "$out" | grep -q -E "ABCDEFGHIJKLMNOP|abcdefghijklmnopqrstuvwx|BEGIN"'

echo "a tool that fails"
printf '#!/bin/sh\nexit 1\n' >"$T/stubs/python3"
chmod +x "$T/stubs/python3"
run check-names.sh "$T/clean"
ok "check-names does not pass when python3 fails" '[ $code -eq 3 ] && ! echo "$out" | grep -q "ok ("'
run scan-secrets.sh "$T/clean"
ok "scan-secrets does not pass when python3 fails" '[ $code -eq 3 ] && ! echo "$out" | grep -q "ok ("'
printf '#!/bin/sh\ncase "$*" in *strip-code.py*) exit 1 ;; esac\nexec "%s" "$@"\n' "$real_python" >"$T/stubs/python3"
run check-names.sh "$T/clean"
ok "check-names does not pass when strip-code.py fails" '[ $code -eq 3 ] && ! echo "$out" | grep -q "ok ("'

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
