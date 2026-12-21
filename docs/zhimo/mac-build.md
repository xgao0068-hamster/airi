# Build and install the Natsume AIRI app on macOS

The Natsume build runs next to the official AIRI. It has its own bundle ID, data directory, channel port, and signing certificate.

| Item | Natsume build | Official AIRI |
| --- | --- | --- |
| Bundle ID | `dev.natsume.airi` | `ai.moeru.airi` |
| App | `/Applications/NatsumeAIRI.app` | the official app |
| Data directory | `~/Library/Application Support/NatsumeAIRI` | the default |
| Channel port | 6122 | 6121 |

The app has the data directory and the port built in. You can start it from `/Applications`, the Dock, or a macOS login item. No environment variable is needed.
To test in isolation or to install elsewhere, set `APP_USER_DATA_PATH` or `SERVER_CHANNEL_PORT`. The variable wins over the built-in value.
The renderer asks the main process for its channel port and connects to `ws://127.0.0.1:<port>/ws`. An isolated run on port 16122 connects to 16122, not to 6121 or 6122.

## Steps

1. Clone the fork into a separate directory, for example `~/airi-app-build`. Do not build in `~/airi`. Hammerspoon reads that directory, and `build.sh` refuses it.
2. Run `scripts/natsume/create-signing-cert.sh` once. It puts a self-signed certificate in the login keychain. macOS asks for the login password to trust it.
3. Run `scripts/natsume/build.sh`. See [Models and caches](#models-and-caches) if a download fails. It compiles the screen capture helper with `xcrun swiftc` (Xcode or the Command Line Tools), and the helper goes into the app bundle. It prints the time of each step, the disk use, and the path of the app. If `pnpm` is not on `PATH`, the script installs the version from `package.json` into `<checkout>-tools` (for example `~/airi-app-build-tools`), not globally.
4. Run `scripts/natsume/install.sh --app <path>`. It copies the app to `/Applications` and writes the launcher `~/.local/bin/natsume-airi`.
5. Start the app from `/Applications`, the Dock, a login item, or the launcher. The launcher uses `open`, so the macOS grants stay on the app. It adds `--env` only when `NATSUME_USER_DATA_PATH` or `NATSUME_CHANNEL_PORT` is not the default.

## Models and caches

Each build bundles the wake word model and the voiceprint model. [`build-models.txt`](../../scripts/natsume/build-models.txt) lists their revisions and SHA-256 hashes. The files are in `<checkout>/.cache/sherpaw/<id>/<revision>/`.

Before the Electron build, `build.sh` prints one line for each file: a verified cache, a verified copy, or a download URL. It removes a cached file with a wrong hash. After the build, it checks all the files again.

If a download fails, the script prints the model, the revision, and the path of each missing file. Then do one of these:

- Run `scripts/natsume/build.sh --skip-install` to download again. The download plugin makes 4 attempts for each file.
- Run `scripts/natsume/build.sh --skip-install --model-cache <dir>`. `<dir>` is the `.cache` directory of another checkout. The script copies only files with the correct hash.

If the network needs a proxy, set `HTTPS_PROXY` to an `http://` or `https://` URL. The script then sets `NODE_USE_ENV_PROXY=1` for the Electron build, because Node `fetch` ignores proxy variables without it. Node 22.21, 24, and later read this variable. A SOCKS proxy and the macOS system proxy setting do not apply. `HF_ENDPOINT` selects a model mirror.

The Turbo cache is in `<checkout>/.turbo/cache`. Without this setting, Turbo can use the cache of the main checkout from a linked worktree. If `TURBO_CACHE_DIR` is set, the script keeps it.

## Keep the permissions

macOS keeps the Accessibility, Microphone, and Screen Recording grants by the code signature. Sign each build with the same certificate. If you delete the certificate, you must grant the three permissions again.
The color picker runs the helper `Contents/Resources/natsume-screen-capture` from the app. The helper needs macOS 14 or later, and it uses the Screen Recording grant of the app. On macOS 12 and 13 the picker keeps the thumbnail path.

The certificate and its password stay in the keychain of the Mac. They never enter the repository, a card, or a PR.

## No update, no notarization, no timestamp

The Natsume config sets `publish` to `null`, `notarize` to `false`, and `hardenedRuntime` to `false`. The app has no update feed. It sets `timestamp` to `none`, because a local self-signed build needs no trusted timestamp from a network server. `mac.executableName` gives the app its directory name, `NatsumeAIRI.app`.

## Tests

`scripts/natsume/app-scripts_spec.sh` tests `build.sh`, `install.sh`, and `create-signing-cert.sh` with stubs. It builds and signs nothing.

`scripts/natsume/screen-capture_spec.sh` compiles the capture helper and tests its color conversion. It runs on macOS only. On another system it prints a note and passes.

`scripts/natsume/check-scripts_spec.sh` tests `check-names.sh` and `scan-secrets.sh` with a `grep` that rejects `-P`.
