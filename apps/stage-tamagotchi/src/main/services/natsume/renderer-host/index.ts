import { join } from 'node:path'

import { useLogg } from '@guiiai/logg'
import { errorMessageFrom } from '@moeru/std'
import { app } from 'electron'

import { createRendererHostConfig } from './config'
import { NatsumeRendererHost } from './host'
import { createRendererRuntime } from './runtime'

/**
 * Starts the native Natsume renderer when the local config turns it on. It is off by default.
 *
 * The start runs in the background and never rejects, so the renderer cannot delay or
 * fail the app start.
 */
export function setupNatsumeRendererHost(): { stop: () => Promise<void> } {
  const launch = createRendererHostConfig().get()
  if (!launch?.enabled)
    return { stop: async () => {} }

  const log = useLogg('natsume-renderer-host').useGlobalConfig()
  const runtime = createRendererRuntime(join(app.getPath('userData'), 'natsume-renderer-host.log'))
  const host = new NatsumeRendererHost(runtime, message => log.warn(message))
  host.start(launch)
    .then(() => log.log('The renderer is ready'))
    .catch(error => log.warn(`The renderer did not start: ${errorMessageFrom(error)}`))

  return host
}
