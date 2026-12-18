import type { Configuration } from 'electron-builder'

import { env } from 'node:process'

import upstream from './electron-builder.config'

/**
 * The bundle ID of the Natsume build. It differs from the official `ai.moeru.airi`, so macOS keeps the data,
 * the privacy permissions, and the login items of the two apps apart.
 */
export const natsumeAppId = 'dev.natsume.airi'

/**
 * The directory under the macOS app data folder that holds the Natsume data. The app reads it from its own
 * `package.json`, so a start from `/Applications`, the Dock, or a login item needs no environment variable.
 */
export const natsumeUserDataDirName = 'NatsumeAIRI'

/**
 * The channel port of the Natsume build. The official AIRI uses 6121.
 */
export const natsumeDefaultChannelPort = 6122

/**
 * The name of the code signing identity in the login keychain.
 * `scripts/natsume/create-signing-cert.sh` creates it. The certificate and its password never enter the repository.
 */
export const natsumeSignIdentity = env.NATSUME_SIGN_IDENTITY?.trim() || 'Natsume AIRI Local Signing'

// NOTICE:
// This file imports the upstream config and overrides only the fields below.
// The upstream `package.json` has `build.appId` and `build.extends`. The build script passes `--config` and `-c.appId`
// for this file, so that the upstream `package.json` value does not win.
// Source: `apps/stage-tamagotchi/electron-builder.config.ts` and `scripts/natsume/build.sh`.
// Removal condition: when upstream makes `appId` a config field only.
export default {
  ...upstream,
  appId: natsumeAppId,
  productName: 'NatsumeAIRI',
  // No update feed: the app does not read a feed and the build does not publish.
  publish: null,
  // The upstream list has a Godot stage engine that Natsume does not build.
  // The color picker runs the screen capture helper from `Contents/Resources`. `scripts/natsume/build.sh` compiles it first.
  extraResources: [
    { from: '../../.cache/natsume-helpers/natsume-screen-capture', to: 'natsume-screen-capture' },
  ],
  extraMetadata: {
    ...upstream.extraMetadata,
    // Electron derives the default user data directory and the single instance lock from this name.
    name: 'natsume-airi',
    // Electron derives `app.getName()` from `productName` first, so the default data directory is `NatsumeAIRI`.
    productName: natsumeUserDataDirName,
    // `src/main/services/natsume/runtime-defaults.ts` reads this field from `app.asar/package.json`.
    natsume: { userDataDirName: natsumeUserDataDirName, channelPort: natsumeDefaultChannelPort },
  },
  mac: {
    ...upstream.mac,
    publish: null,
    identity: natsumeSignIdentity,
    // A self-signed certificate cannot be notarized, and the hardened runtime then blocks the native modules
    // that are signed by a different identity.
    hardenedRuntime: false,
    notarize: false,
    // A local self-signed build needs no trusted timestamp. The default makes `codesign` call a network server,
    // and the build stops when that call fails.
    timestamp: 'none',
    // electron-builder names the `.app` directory and its main binary from this field, not from `productName`.
    // `build.sh` and `install.sh` expect `NatsumeAIRI.app`.
    executableName: 'NatsumeAIRI',
  },
} satisfies Configuration
