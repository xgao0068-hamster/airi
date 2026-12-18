#!/usr/bin/env bash
# Install the built Natsume AIRI app into /Applications and add a launcher for it.
#
# The official AIRI can stay installed and running. The Natsume build uses another bundle ID, another data directory,
# and another channel port. The app has the default directory (`NatsumeAIRI`) and the default port (6122) built in.
# So a start from /Applications, the Dock, a login item, or the launcher all behave the same.
# The launcher starts the app with `open`, which keeps the macOS privacy grants on the app and not on a terminal.
# It adds `--env` only for a value that `NATSUME_USER_DATA_PATH` or `NATSUME_CHANNEL_PORT` changes from the default.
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
default_data_path="$HOME/Library/Application Support/NatsumeAIRI"
default_port=6122
data_path="${NATSUME_USER_DATA_PATH:-$default_data_path}"
port="${NATSUME_CHANNEL_PORT:-$default_port}"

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

env_args=
if [ "$data_path" != "$default_data_path" ]; then
  env_args="$env_args--env 'APP_USER_DATA_PATH=$data_path' "
fi
if [ "$port" -ne "$default_port" ]; then
  env_args="$env_args--env 'SERVER_CHANNEL_PORT=$port' "
fi

launcher="$bin_dir/natsume-airi"
cat >"$launcher" <<LAUNCHER
#!/bin/sh
# Written by scripts/natsume/install.sh. Starts the Natsume AIRI app. The app has its own default data directory and port.
exec open ${env_args}'$target' "\$@"
LAUNCHER
chmod 755 "$launcher"

echo "install: installed $target"
echo "install: data directory $data_path, channel port $port"
echo "install: start it from $target, the Dock, a login item, or $launcher"
