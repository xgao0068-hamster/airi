#!/usr/bin/env bash
# Build the signed Natsume AIRI app for macOS from this checkout.
#
# Run it in a separate checkout, for example `~/airi-app-build`. The script refuses the daily code root `~/airi`,
# because Hammerspoon reads that directory.
#
# Steps: install dependencies, build the workspace packages, build the Electron app, package and sign it with the
# certificate from `create-signing-cert.sh`. It prints the time of each step and the disk use at the end.
#
# When `pnpm` is not on PATH, the script uses the one in `<checkout>-tools`, for example `~/airi-app-build-tools`.
# If that directory has none, it installs the version that `package.json` declares there. It installs nothing globally.
#
# The Turbo cache goes to `<checkout>/.turbo/cache`, unless `TURBO_CACHE_DIR` is set.
# Before the Electron build, it checks the pinned models of `build-models.txt` in `<checkout>/.cache`.
# A cached file with a wrong SHA-256 is removed. The build downloads each missing file.
#
# Usage: build.sh [--skip-install] [--model-cache <dir>]
#   --model-cache <dir>  copy missing models from the `.cache` directory of another checkout, after a SHA-256 check
# Environment: `HF_ENDPOINT` names a model mirror. With `HTTPS_PROXY`, the Electron build sets `NODE_USE_ENV_PROXY=1`.
# The color picker needs a helper that reads the color profile of a screen capture. Before packaging, the script compiles
# `screen-capture.swift` with `xcrun swiftc` to `<checkout>/.cache/natsume-helpers/`. The Natsume electron-builder config
# copies it to `Contents/Resources/` of the app, and the signing step signs it with the app.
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
# The Natsume electron-builder config reads this path. Keep both in step.
helper_name=natsume-screen-capture
helper_dir="$repo/.cache/natsume-helpers"

skip_install=0
model_cache=
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-install) skip_install=1; shift ;;
    --model-cache)
      [ -n "${2:-}" ] || { echo "--model-cache needs a directory" >&2; exit 2; }
      model_cache="$(cd "$2" 2>/dev/null && pwd -P)" || { echo "build: no such model cache directory: $2" >&2; exit 2; }
      shift 2 ;;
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

# No pipe here: with `pipefail`, a `grep` that exits at the first match can kill the writer with SIGPIPE,
# and the identity then looks missing.
if ! identities="$(security find-identity -v -p codesigning 2>/dev/null)" || [[ "$identities" != *"\"$identity\""* ]]; then
  echo "build: no valid code signing identity named \"$identity\", run scripts/natsume/create-signing-cert.sh first" >&2
  exit 1
fi

step() {
  local label="$1"
  shift
  local start=$SECONDS
  echo "build: $label"
  # A caller with `||` turns off `set -e` here, so return the failure explicitly.
  "$@" || return
  echo "build: $label took $((SECONDS - start)) s"
}

# The helper needs ScreenCaptureKit screenshots, so it targets macOS 14.
build_capture_helper() {
  mkdir -p "$helper_dir"
  xcrun swiftc -O -target "$(uname -m)-apple-macos14.0" "$here/screen-capture.swift" -o "$helper_dir/$helper_name"
}

manifest="$here/build-models.txt"
endpoint="${HF_ENDPOINT:-https://huggingface.co}"
while [ "${endpoint%/}" != "$endpoint" ]; do endpoint="${endpoint%/}"; done

# Usage: has_hash <file> <sha256>
has_hash() {
  local sum
  [ -f "$1" ] || return 1
  sum="$(shasum -a 256 "$1")" || return 1
  [ "${sum%% *}" = "$2" ]
}

# Checks the pinned models in the checkout cache, and fills gaps from `--model-cache`.
prepare_models() {
  local id revision file sha path target
  while read -r id revision file sha <&3; do
    case "$id" in ''|'#'*) continue ;; esac
    path="sherpaw/$id/$revision/$file"
    target="$repo/.cache/$path"
    if has_hash "$target" "$sha"; then
      echo "build: model $id@$revision $file: verified cache $target"
      continue
    fi
    # The download step trusts any file that exists, so a wrong one must go.
    if [ -e "$target" ]; then
      rm -f "$target"
      echo "build: model $id@$revision $file: wrong SHA-256, removed $target"
    fi
    if [ -n "$model_cache" ]; then
      if has_hash "$model_cache/$path" "$sha"; then
        mkdir -p "$(dirname "$target")"
        cp "$model_cache/$path" "$target"
        echo "build: model $id@$revision $file: verified copy from $model_cache/$path"
        continue
      fi
      echo "build: model $id@$revision $file: no verified copy at $model_cache/$path"
    fi
    echo "build: model $id@$revision $file: will download from $endpoint/moeru-ai/$id/resolve/$revision/install/bin/wasm/$file"
  done 3<"$manifest"
}

# Prints each pinned model that has no verified file in the checkout cache. Returns 1 when there is one.
check_models() {
  local id revision file sha bad=0
  while read -r id revision file sha <&3; do
    case "$id" in ''|'#'*) continue ;; esac
    if ! has_hash "$repo/.cache/sherpaw/$id/$revision/$file" "$sha"; then
      echo "build: model $id@$revision $file: no verified file at $repo/.cache/sherpaw/$id/$revision/$file" >&2
      bad=1
    fi
  done 3<"$manifest"
  return "$bad"
}

cd "$repo"
export TURBO_CACHE_DIR="${TURBO_CACHE_DIR:-$repo/.turbo/cache}"
echo "build: Turbo cache $TURBO_CACHE_DIR"
total_start=$SECONDS
if ! command -v pnpm >/dev/null 2>&1; then
  tools="$repo-tools"
  if [ ! -x "$tools/node_modules/.bin/pnpm" ]; then
    pnpm_version="$(sed -n 's/.*"packageManager"[[:space:]]*:[[:space:]]*"pnpm@\([0-9][0-9.]*\).*/\1/p' package.json)"
    if [ -z "$pnpm_version" ]; then
      echo "build: pnpm is not on PATH, and package.json declares no pnpm version" >&2
      exit 1
    fi
    step "install pnpm $pnpm_version" npm install --prefix "$tools" "pnpm@$pnpm_version"
  fi
  # The workspace scripts call `pnpm` again, so it must be on PATH.
  export PATH="$tools/node_modules/.bin:$PATH"
fi
if [ "$skip_install" -eq 0 ]; then
  step "install dependencies" pnpm install --frozen-lockfile
fi
step "build workspace packages" pnpm build:packages
prepare_models

# Node `fetch` downloads the models, and it ignores the proxy variables unless `NODE_USE_ENV_PROXY` is set.
# Node 22.21, 24, and later read it. Print only whether a variable is set, because a proxy URL can hold a password.
app_env=(env)
proxy_state=
usable_proxy=1
for name in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy; do
  [ -n "${!name:-}" ] || continue
  proxy_state="$proxy_state $name"
  case "${!name}" in http://*|https://*) ;; *) usable_proxy=0 ;; esac
done
if [ -n "${HTTPS_PROXY:-}${https_proxy:-}" ] && [ "$usable_proxy" -eq 1 ] && [ -z "${NODE_USE_ENV_PROXY:-}" ]; then
  app_env+=(NODE_USE_ENV_PROXY=1)
fi
echo "build: proxy variables set:${proxy_state:- none}, node $(node --version 2>/dev/null || echo unknown)"

if ! step "build the Electron app" "${app_env[@]}" pnpm -F @proj-airi/stage-tamagotchi build; then
  echo "build: the Electron app build failed" >&2
  if check_models; then
    echo "build: all pinned models are verified in $repo/.cache, so the failure is not a model download" >&2
  else
    echo "build: to retry the download, run: $here/build.sh --skip-install" >&2
    echo "build: to retry from a cache, run: $here/build.sh --skip-install --model-cache <another checkout>/.cache" >&2
  fi
  exit 1
fi
if ! check_models; then
  echo "build: the build passed, but the pinned models do not match $manifest" >&2
  exit 1
fi
step "build the screen capture helper" build_capture_helper
step "package and sign" pnpm -F @proj-airi/stage-tamagotchi exec electron-builder \
  --config electron-builder.natsume.config.ts --mac dir "-c.appId=$app_id"
echo "build: total $((SECONDS - total_start)) s"

apps="$(find "$app_dir/dist" -maxdepth 2 -name NatsumeAIRI.app -type d)"
app="${apps%%$'\n'*}"
if [ -z "$app" ]; then
  echo "build: the build made no NatsumeAIRI.app under $app_dir/dist" >&2
  exit 1
fi

if [ ! -x "$app/Contents/Resources/$helper_name" ]; then
  echo "build: the app has no executable $helper_name in Contents/Resources" >&2
  exit 1
fi
codesign --verify --deep --strict "$app"
codesign --verify --strict "$app/Contents/Resources/$helper_name"
bundle_id="$("$plist_buddy" -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [ "$bundle_id" != "$app_id" ]; then
  echo "build: CFBundleIdentifier is $bundle_id, expected $app_id" >&2
  exit 1
fi

echo "build: disk use of the checkout: $(du -sh "$repo" | cut -f1), of the app: $(du -sh "$app" | cut -f1)"
echo "$app"
