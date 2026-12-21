import { describe, expect, it } from 'vitest'

import { resolveLocalServerChannelUrl } from './server-channel-url'

describe('resolveLocalServerChannelUrl', () => {
  // ROOT CAUSE:
  //
  // PRO-999: a fresh renderer connected to `ws://localhost:6121/ws`, the default of the shared store.
  // The Natsume build listens on 6122, and an isolated run listens on a port such as 16122.
  // The renderer got `ERR_CONNECTION_REFUSED` on every retry.
  //
  // We fixed this by asking the main process for its port and building the URL from it.
  it('PRO-1000 uses the port that the main process listens on', () => {
    expect(resolveLocalServerChannelUrl({ port: 16122, tls: false })).toBe('ws://127.0.0.1:16122/ws')
    expect(resolveLocalServerChannelUrl({ port: 6122, tls: false })).toBe('ws://127.0.0.1:6122/ws')
  })

  it('uses a secure scheme when the channel has TLS', () => {
    expect(resolveLocalServerChannelUrl({ port: 6122, tls: true })).toBe('wss://127.0.0.1:6122/ws')
  })
})
