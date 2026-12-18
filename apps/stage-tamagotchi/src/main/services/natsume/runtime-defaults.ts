import { readFileSync } from 'node:fs'
import { join } from 'node:path'

/**
 * The defaults that the Natsume build writes into its own `package.json` (`extraMetadata.natsume`).
 */
export interface NatsumeRuntimeDefaults {
  userDataDirName: string
  channelPort: number
}

const upstreamChannelPort = 6121

function isSingleDirectoryName(value: unknown): value is string {
  return typeof value === 'string'
    && value.trim() !== ''
    && value === value.trim()
    && !/[/\\]/.test(value)
    && !value.includes('..')
}

function isPort(value: unknown): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= 65535
}

/**
 * Reads the Natsume defaults from the `package.json` of a packaged app.
 *
 * Use when:
 * - The app starts and no environment variable gives the data directory or the port.
 *
 * Returns `undefined` for a development run, for the upstream app (no `natsume` field), and for a file that
 * cannot be read or has invalid values.
 */
export function readPackagedNatsumeDefaults(options: { isPackaged: boolean, appPath: string }): NatsumeRuntimeDefaults | undefined {
  if (!options.isPackaged || !options.appPath)
    return undefined

  try {
    const metadata: unknown = JSON.parse(readFileSync(join(options.appPath, 'package.json'), 'utf8'))
    const natsume = typeof metadata === 'object' && metadata !== null ? (metadata as { natsume?: unknown }).natsume : undefined
    if (typeof natsume !== 'object' || natsume === null)
      return undefined

    const { userDataDirName, channelPort } = natsume as { userDataDirName?: unknown, channelPort?: unknown }
    if (!isSingleDirectoryName(userDataDirName) || !isPort(channelPort))
      return undefined

    return { userDataDirName, channelPort }
  }
  catch {
    return undefined
  }
}

/**
 * Picks the user data directory. `APP_USER_DATA_PATH` wins, then the Natsume default, then `undefined`
 * (the Electron default).
 */
export function resolveAppUserDataPath(options: {
  env: Record<string, string | undefined>
  appDataPath: string
  defaults?: NatsumeRuntimeDefaults
}): string | undefined {
  const fromEnv = options.env.APP_USER_DATA_PATH?.trim()
  if (fromEnv)
    return fromEnv

  if (options.defaults)
    return join(options.appDataPath, options.defaults.userDataDirName)

  return undefined
}

/**
 * Picks the server channel port. `SERVER_CHANNEL_PORT` wins, then the Natsume default, then the upstream 6121.
 */
export function resolveServerChannelPort(options: {
  env: Record<string, string | undefined>
  defaults?: NatsumeRuntimeDefaults
}): number {
  const fromEnv = options.env.SERVER_CHANNEL_PORT?.trim()
  if (fromEnv)
    return Number.parseInt(fromEnv, 10)

  return options.defaults?.channelPort ?? upstreamChannelPort
}
