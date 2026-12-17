#!/usr/bin/env bash
# Test of the color conversion in screen-capture.swift. It compiles the real file and runs its `--convert` mode.
# It needs macOS and Xcode or the Command Line Tools, and it needs no screen and no permission.
# On another system it prints a line and passes, because the CI of this fork runs on Linux.
# Usage: bash scripts/natsume/screen-capture_spec.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(uname -s)" != Darwin ]; then
  echo "screen-capture_spec: skipped, it runs on macOS only"
  exit 0
fi
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
ok() {
  if eval "$2"; then echo "  ok: $1"; pass=$((pass + 1)); else echo "  FAIL: $1"; fail=$((fail + 1)); fi
}

echo "screen-capture.swift"
helper="$T/natsume-screen-capture"
ok "compiles for macOS 14" 'xcrun swiftc -O -target "$(uname -m)-apple-macos14.0" "$here/screen-capture.swift" -o "$helper" 2>"$T/compile.log"'
if [ ! -x "$helper" ]; then
  cat "$T/compile.log"
  echo "screen-capture_spec: $pass passed, $((fail)) failed"
  exit 1
fi

# Usage: convert <space> <blue> <green> <red>   (one pixel, each value in decimal)
# Prints the 4 bytes of the output pixel in decimal, after the 8 bytes of its header.
convert() {
  printf "$(printf '\\%03o' 1 0 0 0 1 0 0 0 "$2" "$3" "$4" 255)" | "$helper" --convert "$1" 2>"$T/err" | od -An -tu1 -v | tr -s ' \n' ' ' | cut -d ' ' -f 10-13
}
# Usage: near "<4 numbers>" "<4 numbers>": every pair differs by 1 at most
near() {
  local -a actual=($1) expected=($2)
  local i diff
  [ "${#actual[@]}" -eq 4 ] && [ "${#expected[@]}" -eq 4 ] || return 1
  for i in 0 1 2 3; do
    diff=$((actual[i] - expected[i]))
    [ "${diff#-}" -le 1 ] || return 1
  done
}

# The Display P3 values of the capture of a known sRGB color, and the sRGB values that Core Graphics gives.
# The bytes are blue, green, red. The expected values are the independent conversion of a real capture.
out="$(convert display-p3 165 183 164)"; ok "converts a Display P3 pixel A4B7A5 to sRGB 9FB8A3" 'near "$out" "163 184 159 255"'
out="$(convert display-p3 82 142 213)"; ok "converts a Display P3 pixel D58E52 to sRGB E18A44" 'near "$out" "68 138 225 255"'
out="$(convert display-p3 156 103 64)"; ok "converts a Display P3 pixel 40679C to sRGB 3268A0" 'near "$out" "160 104 50 255"'
out="$(convert srgb 164 184 159)"; ok "keeps an sRGB pixel" '[ "$out" = "164 184 159 255" ]'
out="$(convert srgb 1 2 3)"; ok "keeps the order of the channels of an sRGB pixel" '[ "$out" = "1 2 3 255" ]'
out="$(convert adobe-rgb 128 128 128)"
ok "keeps a gray pixel gray in a third color space" 'set -- $out; [ "$1" -ge 126 ] && [ "$1" -le 130 ] && near "$1 $1 $1 255" "$2 $2 $2 255" && near "$1 $1 $1 255" "$3 $3 $3 255"'
ok "gives an opaque pixel" '[ "${out##* }" = 255 ]'
"$helper" --convert no-such-space </dev/null >/dev/null 2>&1; code=$?
ok "exits 64 for a color space that it does not know" '[ $code -eq 64 ]'
"$helper" >/dev/null 2>&1; code=$?
ok "exits 64 without an argument" '[ $code -eq 64 ]'

echo "screen-capture_spec: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
