import type { Configuration } from 'electron-builder'

import { env } from 'node:process'

import upstream from './electron-builder.config'

/**
 * The bundle ID of the Natsume build. It differs from the official `ai.moeru.airi`, so macOS keeps the data,
 * the privacy permissions, and the login items of the two apps apart.
 */
export const natsumeAppId = 'dev.natsume.airi'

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
  extraResources: [],
  extraMetadata: {
    ...upstream.extraMetadata,
    // Electron derives the default user data directory and the single instance lock from this name.
    name: 'natsume-airi',
  },
  mac: {
    ...upstream.mac,
    publish: null,
    identity: natsumeSignIdentity,
    // A self-signed certificate cannot be notarized, and the hardened runtime then blocks the native modules
    // that are signed by a different identity.
    hardenedRuntime: false,
    notarize: false,
    // The Apple timestamp server is for certificates from Apple. With a self-signed certificate, `codesign` stops
    // with "The timestamp service is not available".
    timestamp: 'none',
    // electron-builder names the `.app` directory and its main binary from this field, not from `productName`.
    // `build.sh` and `install.sh` expect `NatsumeAIRI.app`.
    executableName: 'NatsumeAIRI',
  },
} satisfies Configuration
