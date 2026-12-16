import type { InferOutput } from 'valibot'

import { isAbsolute } from 'node:path'

import { useLogg } from '@guiiai/logg'
import { check, finite, gtValue, integer, literal, number, object, optional, pipe, string, variant } from 'valibot'

import { createConfig } from '../../../libs/electron/persistence'

// Each path must be absolute. The renderer runs in another process, so a relative path has no clear base.
const absolutePath = pipe(string(), check(isAbsolute, 'The path must be absolute'))
const coordinate = pipe(number(), finite())

const rendererHostConfigSchema = variant('enabled', [
  object({ enabled: literal(false) }),
  object({
    enabled: literal(true),
    binaryPath: absolutePath,
    packPath: absolutePath,
    shellPath: absolutePath,
    enabledListPath: absolutePath,
    feedbackTablePath: absolutePath,
    /** Size multiplier of the character. */
    scale: optional(pipe(number(), finite(), gtValue(0)), 2),
    /** Window level. The default, 3, is the macOS floating level, above normal windows. */
    level: optional(pipe(number(), integer()), 3),
    /**
     * Where the character starts, in points from the top-left of the primary display. It selects the display
     * and the left edge. The character always stands on the bottom edge of the work area.
     */
    position: optional(object({ x: coordinate, y: coordinate })),
  }),
])

export type RendererLaunch = Extract<InferOutput<typeof rendererHostConfigSchema>, { enabled: true }>

/**
 * Reads `natsume-renderer-host-config.json` in the user data directory.
 *
 * The host never writes this file. With no file, or with an invalid file, the host stays off.
 */
export function createRendererHostConfig() {
  const config = createConfig('natsume-renderer-host', 'config.json', rendererHostConfigSchema, {
    autoHeal: false,
    onValidationFailure: ({ issues }) => useLogg('natsume-renderer-host')
      .useGlobalConfig()
      .withField('issues', issues?.map(issue => issue.message))
      .warn('The config is not valid, so the renderer host stays off'),
  })
  config.setup()
  return config
}
