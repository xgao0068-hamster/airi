#!/usr/bin/env bash
# Build the signed Natsume AIRI app for macOS from this checkout.
#
# Run it in a separate checkout, for example `~/airi-app-build`. The script refuses the daily code root `~/airi`,
# because Hammerspoon reads that directory.
#
# Steps: install dependencies, build the workspace packages, build the Electron app, package and sign it with the
# certificate from `create-signing-cert.sh`. It prints the time of each step and the disk use at the end.
#
# Usage: build.sh [--skip-install]
# Output: apps/stage-tamagotchi/dist/mac-<arch>/NatsumeAIRI.app (the path is printed on the last line)
# Exit code: 0 on success, 1 for a failure, 2 for a usage error.
set -euo pipefail
# The tests replace PlistBuddy with a stub.
plist_buddy="${NATSUME_PLISTBUDDY:-/usr/libexec/PlistBuddy}"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd -P)"
app_dir="$repo/apps/stage-tamagotchi"
identity="${NATSUME_SIGN_IDENTITY:-Natsume AIRI Local Signing}"
app_id=dev.natsume.airi

skip_install=0
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-install) skip_install=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ "$(uname -s)" != Darwin ]; then
  echo "build: this script runs on macOS only" >&2
  exit 1
fi

daily_root="$(cd "$HOME/airi" 2>/dev/null && pwd -P || true)"
if [ -n "$daily_root" ] && [ "$repo" = "$daily_root" ]; then
  echo "build: do not build in $HOME/airi, use a separate checkout such as $HOME/airi-app-build" >&2
  exit 1
fi

if [ ! -f "$app_dir/electron-builder.natsume.config.ts" ]; then
  echo "build: the checkout has no electron-builder.natsume.config.ts, check out the dev branch in full" >&2
  exit 1
fi

if ! security find-identity -v -p codesigning 2>/dev/null | grep -F -q -- "\"$identity\""; then
  echo "build: no valid code signing identity named \"$identity\", run scripts/natsume/create-signing-cert.sh first" >&2
  exit 1
fi

step() {
  local label="$1"
  shift
  local start=$SECONDS
  echo "build: $label"
  "$@"
  echo "build: $label took $((SECONDS - start)) s"
}

cd "$repo"
total_start=$SECONDS
if [ "$skip_install" -eq 0 ]; then
  step "install dependencies" pnpm install --frozen-lockfile
fi
step "build workspace packages" pnpm build:packages
step "build the Electron app" pnpm -F @proj-airi/stage-tamagotchi build
step "package and sign" pnpm -F @proj-airi/stage-tamagotchi exec electron-builder \
  --config electron-builder.natsume.config.ts --mac dir "-c.appId=$app_id"
echo "build: total $((SECONDS - total_start)) s"

app="$(find "$app_dir/dist" -maxdepth 2 -name NatsumeAIRI.app -type d | head -n 1)"
if [ -z "$app" ]; then
  echo "build: the build made no NatsumeAIRI.app under $app_dir/dist" >&2
  exit 1
fi

codesign --verify --deep --strict "$app"
bundle_id="$("$plist_buddy" -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [ "$bundle_id" != "$app_id" ]; then
  echo "build: CFBundleIdentifier is $bundle_id, expected $app_id" >&2
  exit 1
fi

echo "build: disk use of the checkout: $(du -sh "$repo" | cut -f1), of the app: $(du -sh "$app" | cut -f1)"
echo "$app"
