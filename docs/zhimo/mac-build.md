# Build and install the Natsume AIRI app on macOS

The Natsume build runs next to the official AIRI. It has its own bundle ID, data directory, channel port, and signing certificate.

| Item | Natsume build | Official AIRI |
| --- | --- | --- |
| Bundle ID | `dev.natsume.airi` | `ai.moeru.airi` |
| App | `/Applications/NatsumeAIRI.app` | the official app |
| Data directory (`APP_USER_DATA_PATH`) | `~/Library/Application Support/NatsumeAIRI` | the default |
| Channel port (`SERVER_CHANNEL_PORT`) | 6122 | 6121 |

## Steps

1. Clone the fork into a separate directory, for example `~/airi-app-build`. Do not build in `~/airi`. Hammerspoon reads that directory, and `build.sh` refuses it.
2. Run `scripts/natsume/create-signing-cert.sh` once. It puts a self-signed certificate in the login keychain. macOS asks for the login password to trust it.
3. Run `scripts/natsume/build.sh`. It prints the time of each step, the disk use, and the path of the app. If `pnpm` is not on `PATH`, the script installs the version from `package.json` into `<checkout>-tools` (for example `~/airi-app-build-tools`), not globally.
4. Run `scripts/natsume/install.sh --app <path>`. It copies the app to `/Applications` and writes the launcher `~/.local/bin/natsume-airi`.
5. Start the app with the launcher. The launcher uses `open --env`, so the macOS grants stay on the app.

## Keep the permissions

macOS keeps the Accessibility, Microphone, and Screen Recording grants by the code signature. Sign each build with the same certificate. If you delete the certificate, you must grant the three permissions again.

The certificate and its password stay in the keychain of the Mac. They never enter the repository, a card, or a PR.

## No update, no notarization, no timestamp

The Natsume config sets `publish` to `null`, `notarize` to `false`, and `hardenedRuntime` to `false`. The app has no update feed. It sets `timestamp` to `none`, because a local self-signed build needs no trusted timestamp from a network server. `mac.executableName` gives the app its directory name, `NatsumeAIRI.app`.

## Tests

`scripts/natsume/app-scripts_spec.sh` tests `build.sh`, `install.sh`, and `create-signing-cert.sh` with stubs. It builds and signs nothing.

`scripts/natsume/check-scripts_spec.sh` tests `check-names.sh` and `scan-secrets.sh` with a `grep` that rejects `-P`.
