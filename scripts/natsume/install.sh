#!/usr/bin/env bash
# Install the built Natsume AIRI app into /Applications and add a launcher that sets its own data directory and port.
#
# The official AIRI can stay installed and running. The Natsume build uses another bundle ID, another data directory
# (`APP_USER_DATA_PATH`), and another channel port (`SERVER_CHANNEL_PORT`).
# A macOS app that starts from Finder does not read shell variables. So the launcher starts the app with
# `open --env`, which keeps the macOS privacy grants on the app and not on a terminal.
#
# Usage: install.sh --app <path to NatsumeAIRI.app> [--applications <dir>] [--bin <dir>]
# Environment:
#   NATSUME_USER_DATA_PATH  data directory (default: ~/Library/Application Support/NatsumeAIRI)
#   NATSUME_CHANNEL_PORT    channel port (default: 6122, the official app uses 6121)
# Exit code: 0 on success, 1 for a failure, 2 for a usage error.
set -euo pipefail
# The tests replace PlistBuddy with a stub.
plist_buddy="${NATSUME_PLISTBUDDY:-/usr/libexec/PlistBuddy}"

app=
applications=/Applications
bin_dir="$HOME/.local/bin"
while [ $# -gt 0 ]; do
  case "$1" in
    --app) app="${2:?--app needs a path}"; shift 2 ;;
    --applications) applications="${2:?--applications needs a path}"; shift 2 ;;
    --bin) bin_dir="${2:?--bin needs a path}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ -z "$app" ]; then
  echo "usage: install.sh --app <path to NatsumeAIRI.app> [--applications <dir>] [--bin <dir>]" >&2
  exit 2
fi
if [ ! -d "$app" ]; then
  echo "install: no such app: $app" >&2
  exit 1
fi

official_id=ai.moeru.airi
expected_id=dev.natsume.airi
data_path="${NATSUME_USER_DATA_PATH:-$HOME/Library/Application Support/NatsumeAIRI}"
port="${NATSUME_CHANNEL_PORT:-6122}"

case "$port" in
  ''|*[!0-9]*) echo "install: the port is not a number: $port" >&2; exit 2 ;;
esac
if [ "$port" -eq 6121 ]; then
  echo "install: port 6121 is the official AIRI port, pick another" >&2
  exit 2
fi
case "$data_path" in
  /*) ;;
  *) echo "install: the data directory must be an absolute path" >&2; exit 2 ;;
esac
if [ "$data_path" = "$HOME/Library/Application Support/ai.moeru.airi" ] \
  || [ "$data_path" = "$HOME/Library/Application Support/AIRI" ]; then
  echo "install: the data directory is the official AIRI directory, pick another" >&2
  exit 2
fi

plist="$app/Contents/Info.plist"
bundle_id="$("$plist_buddy" -c 'Print :CFBundleIdentifier' "$plist")"
if [ "$bundle_id" = "$official_id" ] || [ "$bundle_id" != "$expected_id" ]; then
  echo "install: CFBundleIdentifier is $bundle_id, expected $expected_id" >&2
  exit 1
fi
codesign --verify --deep --strict "$app"

target="$applications/NatsumeAIRI.app"
# Quit only the Natsume app. The match is the full path of its binary, so the official AIRI is never touched.
if pgrep -f "$target/Contents/MacOS/" >/dev/null 2>&1; then
  osascript -e "tell application id \"$expected_id\" to quit" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -f "$target/Contents/MacOS/" >/dev/null 2>&1 || break
    sleep 1
  done
fi

mkdir -p "$applications" "$bin_dir" "$data_path"
rm -rf "$target"
# ditto keeps the signature, the symlinks, and the extended attributes of the bundle.
ditto "$app" "$target"
codesign --verify --deep --strict "$target"

launcher="$bin_dir/natsume-airi"
cat >"$launcher" <<LAUNCHER
#!/bin/sh
# Written by scripts/natsume/install.sh. Starts the Natsume AIRI app with its own data directory and port.
exec open --env 'APP_USER_DATA_PATH=$data_path' --env 'SERVER_CHANNEL_PORT=$port' '$target' "\$@"
LAUNCHER
chmod 755 "$launcher"

echo "install: installed $target"
echo "install: data directory $data_path, channel port $port"
echo "install: start it with $launcher"
