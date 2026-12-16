#!/usr/bin/env bash
# Tests for build.sh, install.sh, and create-signing-cert.sh. Every command runs against stubs in a temporary directory.
# Nothing is built, signed, or installed. The stubs make the scripts believe that they run on macOS.
# Usage: bash scripts/natsume/app-scripts_spec.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
ok() {
  if eval "$2"; then echo "  ok: $1"; pass=$((pass + 1)); else echo "  FAIL: $1"; fail=$((fail + 1)); fi
}

export HOME="$T/home"
mkdir -p "$HOME" "$T/stubs"
export NATSUME_PLISTBUDDY="$T/stubs/plistbuddy"
export PATH="$T/stubs:$PATH"
log="$T/calls.log"

stub() {
  printf '#!/bin/sh\n%s\n' "$2" >"$T/stubs/$1"
  chmod +x "$T/stubs/$1"
}
stub uname 'echo Darwin'
stub security 'echo "  1) ABCDEF \"${STUB_IDENTITY:-Natsume AIRI Local Signing}\"" ; echo "     1 valid identities found"'
stub codesign 'echo "codesign $*" >> "$STUB_LOG"'
stub ditto 'echo "ditto $*" >> "$STUB_LOG"; mkdir -p "$2"; cp -R "$1/." "$2/"'
stub pgrep 'exit 1'
stub open 'echo "open $*" >> "$STUB_LOG"'
stub plistbuddy 'cat "$(dirname "$3")/bundle-id"'
export STUB_LOG="$log"
# What `electron-builder` makes: `<mac.executableName>.app`. Without that field the upstream name `airi` applies.
# Usage: fake-builder <bundle ID>
cat >"$T/stubs/fake-builder" <<'STUB'
#!/bin/sh
name="$(sed -n "s/^ *executableName: '\([^']*\)'.*/\1/p" apps/stage-tamagotchi/electron-builder.natsume.config.ts)"
contents="apps/stage-tamagotchi/dist/mac-arm64/${name:-airi}.app/Contents"
mkdir -p "$contents"
echo "$1" >"$contents/bundle-id"
: >"$contents/Info.plist"
STUB
chmod +x "$T/stubs/fake-builder"

make_repo() {
  # A fake checkout with the files that build.sh reads.
  rm -rf "$1"
  mkdir -p "$1/scripts/natsume" "$1/apps/stage-tamagotchi"
  cp "$here/build.sh" "$1/scripts/natsume/build.sh"
  # The real config: the `electron-builder` stub takes the app name from it.
  cp "$here/../../apps/stage-tamagotchi/electron-builder.natsume.config.ts" "$1/apps/stage-tamagotchi/"
  printf '{\n  "packageManager": "pnpm@9.9.9"\n}\n' >"$1/package.json"
}
make_app() {
  mkdir -p "$1/Contents"
  echo "$2" >"$1/Contents/bundle-id"
  : >"$1/Contents/Info.plist"
}

echo "build.sh"
repo="$T/airi-app-build"
make_repo "$repo"
export STUB_APP="$repo/apps/stage-tamagotchi/dist/mac-arm64/NatsumeAIRI.app"
stub pnpm 'echo "pnpm $*" >> "$STUB_LOG"; case "$*" in *electron-builder*) fake-builder dev.natsume.airi ;; esac'

: >"$log"
out="$(bash "$repo/scripts/natsume/build.sh" 2>&1)"; code=$?
ok "builds in a separate directory and prints the app path last" '[ $code -eq 0 ] && [ "$(echo "$out" | tail -n 1)" = "$STUB_APP" ]'
# The exact pnpm calls, one per line and in order: a missing, extra, or swapped step fails.
expected_calls='pnpm install --frozen-lockfile
pnpm build:packages
pnpm -F @proj-airi/stage-tamagotchi build
pnpm -F @proj-airi/stage-tamagotchi exec electron-builder --config electron-builder.natsume.config.ts --mac dir -c.appId=dev.natsume.airi'
ok "runs install, packages, app build, and packaging in order" '[ "$(grep "^pnpm " "$log")" = "$expected_calls" ]'
ok "prints the time of each step and the disk use" 'echo "$out" | grep -q "install dependencies took" && echo "$out" | grep -q "disk use"'

: >"$log"
bash "$repo/scripts/natsume/build.sh" --skip-install >/dev/null 2>&1; code=$?
ok "--skip-install builds and skips the dependency install" '[ $code -eq 0 ] && grep -q "electron-builder" "$log" && ! grep -q "install --frozen-lockfile" "$log"'

# `security` writes its second line late. A reader that stops at the first match then breaks the pipe.
cp "$T/stubs/security" "$T/security.fast"
stub security 'echo "  1) ABCDEF \"Natsume AIRI Local Signing\""; sleep 0.1; echo "     1 valid identities found"'
: >"$log"
bash "$repo/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "finds the identity when security writes slowly" '[ $code -eq 0 ] && [ "$(grep -c "^pnpm " "$log")" -eq 4 ]'
bash "$here/create-signing-cert.sh" >"$T/out" 2>&1; code=$?
ok "create-signing-cert keeps an existing identity when security writes slowly" '[ $code -eq 0 ] && grep -q "identity already exists" "$T/out"'
cp "$T/security.fast" "$T/stubs/security"

# A machine with no `pnpm` on PATH: the stubs without pnpm, plus the system tools.
mkdir -p "$T/nopnpm"
cp "$T/stubs/uname" "$T/stubs/security" "$T/stubs/codesign" "$T/stubs/fake-builder" "$T/nopnpm/"
cp "$T/stubs/pnpm" "$T/pnpm.stub"
printf '#!/bin/sh\necho "npm $*" >> "$STUB_LOG"; mkdir -p "$3/node_modules/.bin"; cp "%s" "$3/node_modules/.bin/pnpm"\n' "$T/pnpm.stub" >"$T/nopnpm/npm"
chmod +x "$T/nopnpm/npm"
: >"$log"
PATH="$T/nopnpm:/usr/bin:/bin" bash "$repo/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "installs the declared pnpm next to the checkout when pnpm is missing" '[ $code -eq 0 ] && grep -q "npm install --prefix $repo-tools pnpm@9.9.9" "$log" && grep -q "pnpm build:packages" "$log"'
: >"$log"
PATH="$T/nopnpm:/usr/bin:/bin" bash "$repo/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "uses the pnpm next to the checkout at the next run" '[ $code -eq 0 ] && ! grep -q "^npm " "$log" && grep -q "pnpm build:packages" "$log"'

STUB_IDENTITY="Other Name" bash "$repo/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "stops when the signing identity is missing" '[ $code -eq 1 ] && grep -q "create-signing-cert.sh" "$T/out"'

mkdir -p "$HOME"
make_repo "$HOME/airi"
bash "$HOME/airi/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "refuses to build in the daily code root" '[ $code -eq 1 ] && grep -q "do not build in" "$T/out"'

stub pnpm 'echo "pnpm $*" >> "$STUB_LOG"; case "$*" in *electron-builder*) fake-builder ai.moeru.airi ;; esac'
bash "$repo/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "fails when the bundle ID is the official one" '[ $code -eq 1 ] && grep -q "expected dev.natsume.airi" "$T/out"'

echo "config"
config="$here/../../apps/stage-tamagotchi/electron-builder.natsume.config.ts"
ok "signs without the Apple timestamp server" 'grep -q "^ *timestamp: .none.,$" "$config"'
ok "keeps the Natsume package.json files out of the pnpm workspace" 'grep -q "^  - .!integrations/natsume-hammerspoon/\*\*.$" "$here/../../pnpm-workspace.yaml"'

echo "install.sh"
app="$T/built/NatsumeAIRI.app"
make_app "$app" dev.natsume.airi
apps="$T/Applications"
bin="$T/bin"
: >"$log"
bash "$here/install.sh" --app "$app" --applications "$apps" --bin "$bin" >"$T/out" 2>&1; code=$?
ok "installs the app and the launcher" '[ $code -eq 0 ] && [ -d "$apps/NatsumeAIRI.app" ] && [ -x "$bin/natsume-airi" ]'
ok "the launcher sets the data directory and the port" 'grep -q "APP_USER_DATA_PATH=$HOME/Library/Application Support/NatsumeAIRI" "$bin/natsume-airi" && grep -q "SERVER_CHANNEL_PORT=6122" "$bin/natsume-airi"'
ok "the launcher uses open so the grants stay on the app" 'grep -q "exec open --env" "$bin/natsume-airi"'
ok "creates the data directory" '[ -d "$HOME/Library/Application Support/NatsumeAIRI" ]'

NATSUME_CHANNEL_PORT=7000 NATSUME_USER_DATA_PATH="$T/data" bash "$here/install.sh" --app "$app" --applications "$apps" --bin "$bin" >/dev/null 2>&1
ok "takes another port and data directory from the environment" 'grep -q "SERVER_CHANNEL_PORT=7000" "$bin/natsume-airi" && grep -q "APP_USER_DATA_PATH=$T/data" "$bin/natsume-airi"'

NATSUME_CHANNEL_PORT=6121 bash "$here/install.sh" --app "$app" --applications "$apps" --bin "$bin" >/dev/null 2>&1; code=$?
ok "refuses the official port" '[ $code -eq 2 ]'
NATSUME_USER_DATA_PATH="$HOME/Library/Application Support/ai.moeru.airi" bash "$here/install.sh" --app "$app" --applications "$apps" --bin "$bin" >/dev/null 2>&1; code=$?
ok "refuses the official data directory" '[ $code -eq 2 ]'
NATSUME_USER_DATA_PATH="relative/path" bash "$here/install.sh" --app "$app" --applications "$apps" --bin "$bin" >/dev/null 2>&1; code=$?
ok "refuses a relative data directory" '[ $code -eq 2 ]'

official="$T/built/Official.app"
make_app "$official" ai.moeru.airi
bash "$here/install.sh" --app "$official" --applications "$T/Applications2" --bin "$bin" >/dev/null 2>&1; code=$?
ok "refuses an app with the official bundle ID and leaves no copy" '[ $code -eq 1 ] && [ ! -e "$T/Applications2/NatsumeAIRI.app" ]'

bash "$here/install.sh" >/dev/null 2>&1; code=$?
ok "needs --app" '[ $code -eq 2 ]'

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
