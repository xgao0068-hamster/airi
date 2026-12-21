/**
 * Gives the URL that a renderer of the desktop app uses to reach the server channel of its own main process.
 *
 * The main process picks the port: `SERVER_CHANNEL_PORT`, or the default of the build. A renderer must use that port,
 * and not a number from its own defaults, because an isolated run listens on another port.
 * The channel binds the loopback address, and its certificate trusts `127.0.0.1`.
 *
 * @example
 * resolveLocalServerChannelUrl({ port: 16122, tls: false })
 * // => 'ws://127.0.0.1:16122/ws'
 */
export function resolveLocalServerChannelUrl(options: { port: number, tls: boolean }): string {
  return `${options.tls ? 'wss' : 'ws'}://127.0.0.1:${options.port}/ws`
}
