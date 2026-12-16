import type { InferOutput } from 'valibot'

import { isAbsolute } from 'node:path'

import { useLogg } from '@guiiai/logg'
import { array, boolean, check, object, optional, pipe, regex, string } from 'valibot'

import { quickCommandsSchema } from '../../../../shared/natsume-launcher/types'
import { createConfig } from '../../../libs/electron/persistence'

/** A shortcut that no other owner uses, for a test next to the daily launcher. */
export const TEST_SHORTCUT = 'Ctrl+Alt+Shift+L'

const launcherConfigSchema = object({
  enabled: boolean(),
  shortcut: optional(string(), TEST_SHORTCUT),
  quickCommands: quickCommandsSchema,
  /** Currencies that an amount without a target converts to. */
  currencyTargets: optional(array(pipe(string(), regex(/^[A-Z]{3}$/))), ['CNY', 'AUD']),
  /** `history.json` of the Hammerspoon clipboard plugin. The default is its location in the home folder. */
  clipboardHistoryPath: optional(pipe(string(), check(isAbsolute, 'The path must be absolute'))),
})

export type LauncherConfig = InferOutput<typeof launcherConfigSchema>

/**
 * Reads `natsume-launcher-config.json` in the user data directory.
 *
 * The app never writes this file. With no file, or with an invalid file, the launcher is off.
 */
export function createLauncherConfig() {
  return createConfig('natsume-launcher', 'config.json', launcherConfigSchema, {
    autoHeal: false,
    onValidationFailure: ({ issues }) => useLogg('natsume-launcher')
      .useGlobalConfig()
      .withField('issues', issues?.map(issue => issue.message))
      .warn('The config is not valid, so the launcher is off'),
  })
}
