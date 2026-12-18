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
unset TURBO_CACHE_DIR HF_ENDPOINT NODE_USE_ENV_PROXY HTTPS_PROXY https_proxy HTTP_PROXY http_proxy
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
# `xcrun swiftc ... -o <file>` makes the helper file.
stub xcrun 'echo "xcrun $*" >> "$STUB_LOG"; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done; mkdir -p "$(dirname "$out")"; echo helper >"$out"; chmod +x "$out"'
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
# The config copies the compiled helper from the `from` path of the Natsume config, so this stub does the same.
if grep -q "natsume-helpers/natsume-screen-capture" apps/stage-tamagotchi/electron-builder.natsume.config.ts && [ -f .cache/natsume-helpers/natsume-screen-capture ]; then
  mkdir -p "$contents/Resources"
  cp .cache/natsume-helpers/natsume-screen-capture "$contents/Resources/natsume-screen-capture"
fi
STUB
chmod +x "$T/stubs/fake-builder"
# What the app build does with the models: it downloads each file that the cache does not have.
cat >"$T/stubs/fake-fetch" <<'STUB'
#!/bin/sh
for file in preload.data preload.js.metadata; do
  [ -e ".cache/sherpaw/fake-model/rev1/$file" ] && continue
  mkdir -p .cache/sherpaw/fake-model/rev1
  echo "bytes of $file" >".cache/sherpaw/fake-model/rev1/$file"
done
STUB
chmod +x "$T/stubs/fake-fetch"
export STUB_ENV_LOG="$T/env.log"
pnpm_stub() {
  # Usage: pnpm_stub <bundle ID of the built app>
  stub pnpm 'echo "pnpm $*" >> "$STUB_LOG"; echo "${TURBO_CACHE_DIR:-}|${NODE_USE_ENV_PROXY:-}|$*" >> "$STUB_ENV_LOG"; case "$*" in *electron-builder*) fake-builder '"$1"' ;; *"stage-tamagotchi build") fake-fetch ;; esac'
}
sha_of() { printf 'bytes of %s\n' "$1" | shasum -a 256 | cut -d ' ' -f 1; }

make_repo() {
  # A fake checkout with the files that build.sh reads.
  rm -rf "$1"
  mkdir -p "$1/scripts/natsume" "$1/apps/stage-tamagotchi"
  cp "$here/build.sh" "$1/scripts/natsume/build.sh"
  : >"$1/scripts/natsume/screen-capture.swift"
  # The real config: the `electron-builder` stub takes the app name from it.
  cp "$here/../../apps/stage-tamagotchi/electron-builder.natsume.config.ts" "$1/apps/stage-tamagotchi/"
  printf '{\n  "packageManager": "pnpm@9.9.9"\n}\n' >"$1/package.json"
  # A manifest that matches the bytes of `fake-fetch`.
  for file in preload.data preload.js.metadata; do
    echo "fake-model rev1 $file $(sha_of "$file")"
  done >"$1/scripts/natsume/build-models.txt"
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
pnpm_stub dev.natsume.airi

: >"$log"
out="$(bash "$repo/scripts/natsume/build.sh" 2>&1)"; code=$?
ok "builds in a separate directory and prints the app path last" '[ $code -eq 0 ] && [ "$(echo "$out" | tail -n 1)" = "$STUB_APP" ]'
# The exact pnpm calls, one per line and in order: a missing, extra, or swapped step fails.
expected_calls='pnpm install --frozen-lockfile
pnpm build:packages
pnpm -F @proj-airi/stage-tamagotchi build
pnpm -F @proj-airi/stage-tamagotchi exec electron-builder --config electron-builder.natsume.config.ts --mac dir -c.appId=dev.natsume.airi'
ok "runs install, packages, app build, and packaging in order" '[ "$(grep "^pnpm " "$log")" = "$expected_calls" ]'
compile_line="$(grep -n "^xcrun swiftc" "$log" | cut -d : -f 1)"
package_line="$(grep -n "electron-builder" "$log" | cut -d : -f 1)"
ok "compiles the screen capture helper before it packages" '[ -n "$compile_line" ] && [ "$compile_line" -lt "$package_line" ] && grep -q "^xcrun swiftc -O -target .*-apple-macos14.0 .*/scripts/natsume/screen-capture.swift -o $repo/.cache/natsume-helpers/natsume-screen-capture$" "$log"'
ok "the packaged app has the helper" '[ -x "$STUB_APP/Contents/Resources/natsume-screen-capture" ]'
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
cp "$T/stubs/uname" "$T/stubs/security" "$T/stubs/codesign" "$T/stubs/xcrun" "$T/stubs/fake-builder" "$T/stubs/fake-fetch" "$T/nopnpm/"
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

pnpm_stub ai.moeru.airi
bash "$repo/scripts/natsume/build.sh" >"$T/out" 2>&1; code=$?
ok "fails when the bundle ID is the official one" '[ $code -eq 1 ] && grep -q "expected dev.natsume.airi" "$T/out"'

echo "build.sh caches"
pnpm_stub dev.natsume.airi
repo="$T/isolated"
make_repo "$repo"
models="$repo/.cache/sherpaw/fake-model/rev1"
build() { : >"$log"; : >"$STUB_ENV_LOG"; bash "$repo/scripts/natsume/build.sh" "$@" >"$T/out" 2>&1; code=$?; }

build
ok "keeps the Turbo cache in the checkout for the install and the builds" '[ $code -eq 0 ] && [ "$(cut -d "|" -f 1 "$STUB_ENV_LOG" | sort -u)" = "$repo/.turbo/cache" ]'
ok "names the pinned version and the source of a download" 'grep -q "fake-model@rev1 preload.js.metadata: will download from https://huggingface.co/moeru-ai/fake-model/resolve/rev1/install/bin/wasm/preload.js.metadata" "$T/out"'
ok "does not turn on the Node proxy without a proxy" '! grep -q "|1|" "$STUB_ENV_LOG"'
build --skip-install
ok "uses a verified cache at the next run" 'grep -q "preload.data: verified cache $models/preload.data" "$T/out" && ! grep -q "will download" "$T/out"'
TURBO_CACHE_DIR="$T/turbo" build --skip-install
ok "keeps a Turbo cache directory that the caller sets" '[ "$(cut -d "|" -f 1 "$STUB_ENV_LOG" | sort -u)" = "$T/turbo" ]'
echo broken >"$models/preload.data"
build --skip-install
ok "removes a cached file with a wrong hash and downloads it again" '[ $code -eq 0 ] && grep -q "preload.data: wrong SHA-256, removed" "$T/out" && grep -q "bytes of preload.data" "$models/preload.data"'

mv "$repo/.cache" "$T/other-cache"
echo broken >"$T/other-cache/sherpaw/fake-model/rev1/preload.data"
build --skip-install --model-cache "$T/other-cache"
ok "copies only verified files from a model cache" 'grep -q "preload.js.metadata: verified copy from $T/other-cache" "$T/out" && grep -q "preload.data: no verified copy at $T/other-cache" "$T/out" && grep -q "bytes of preload.data" "$models/preload.data"'
build --model-cache "$T/no-such-directory"
ok "refuses a model cache that does not exist" '[ $code -eq 2 ]'

HTTPS_PROXY="http://192.0.2.1:3128/proxy-marker" build --skip-install
ok "turns on the Node proxy for the app build only" '[ "$(grep "|1|" "$STUB_ENV_LOG" | cut -d "|" -f 3)" = "-F @proj-airi/stage-tamagotchi build" ]'
ok "does not print the proxy URL" 'grep -q "proxy variables set: HTTPS_PROXY" "$T/out" && ! grep -q "proxy-marker" "$T/out"'
HTTPS_PROXY="socks5://192.0.2.1:1080" build --skip-install
ok "does not turn on the Node proxy for a SOCKS proxy" '[ $code -eq 0 ] && ! grep -q "|1|" "$STUB_ENV_LOG"'

rm -rf "$repo/.cache"
stub pnpm 'echo "pnpm $*" >> "$STUB_LOG"; case "$*" in *"stage-tamagotchi build") echo "fetch failed"; exit 1 ;; esac'
build --skip-install
ok "stops at a failed app build and does not package" '[ $code -eq 1 ] && ! grep -q "electron-builder" "$log"'
ok "names the missing pinned version and the recovery command" 'grep -q "fake-model@rev1 preload.js.metadata: no verified file" "$T/out" && grep -q -- "--skip-install --model-cache" "$T/out"'
pnpm_stub dev.natsume.airi

echo "build-models.txt"
list="$here/build-models.txt"
source_root="$here/../.."
# Usage: listed_revision <id>
listed_revision() { awk -v id="$1" '$1 == id { print $2 }' "$list" | sort -u; }
for info in packages/stage-ui/src/libs/voice/kws-model-info.ts packages/stage-shared/src/speaker-model.ts; do
  id="$(sed -n "s/^ *id: '\([^']*\)'.*/\1/p" "$source_root/$info")"
  revision="$(sed -n "s/^ *revision: '\([^']*\)'.*/\1/p" "$source_root/$info")"
  ok "lists the revision of $info" '[ -n "$revision" ] && [ "$(listed_revision "$id")" = "$revision" ]'
done
for hash in $(sed -n "s/.*sha256: '\([0-9a-f]*\)'.*/\1/p" "$source_root/packages/testing-audio/src/setup/wake-word-model.ts"); do
  ok "has the wake word hash ${hash%"${hash#????????}"}" 'grep -q "$hash" "$list"'
done

echo "config"
config="$here/../../apps/stage-tamagotchi/electron-builder.natsume.config.ts"
ok "signs without the Apple timestamp server" 'grep -q "^ *timestamp: .none.,$" "$config"'
ok "builds the default data directory into the app" 'grep -q "^export const natsumeUserDataDirName = .NatsumeAIRI.$" "$config" && grep -q "^export const natsumeDefaultChannelPort = 6122$" "$config"'
ok "copies the capture helper into the app" 'grep -q "from: .\.\./\.\./\.cache/natsume-helpers/natsume-screen-capture., to: .natsume-screen-capture." "$config"'
ok "keeps the Natsume package.json files out of the pnpm workspace" 'grep -q "^  - .!integrations/natsume-hammerspoon/\*\*.$" "$here/../../pnpm-workspace.yaml"'

echo "install.sh"
app="$T/built/NatsumeAIRI.app"
make_app "$app" dev.natsume.airi
apps="$T/Applications"
bin="$T/bin"
: >"$log"
bash "$here/install.sh" --app "$app" --applications "$apps" --bin "$bin" >"$T/out" 2>&1; code=$?
ok "installs the app and the launcher" '[ $code -eq 0 ] && [ -d "$apps/NatsumeAIRI.app" ] && [ -x "$bin/natsume-airi" ]'
ok "the default launcher adds no --env" '! grep -q -e "--env" "$bin/natsume-airi"'
ok "the launcher uses open so the grants stay on the app" 'grep -q "^exec open .$apps/NatsumeAIRI.app. " "$bin/natsume-airi"'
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
