import { globSync, readdirSync } from 'node:fs'
import { join, parse } from 'node:path'

import { defineConfig } from '@x18n/cli'

import { translationKeys } from './.github/scripts/x18n-translation-keys'

const LOCALES_DIR = 'packages/i18n/src/locales'
const SOURCE_LOCALE = 'en'

/** The files whose key in the `index.ts` of the locale is not their file name. */
const KEY_PATHS: Record<string, string> = {
  'tamagotchi/natsume-launcher': 'tamagotchi/natsumeLauncher',
}

// NOTICE:
// x18n does not find the YAML files in subfolders of a locale, such as `tamagotchi/settings.yaml`.
// `compilePattern` turns `{namespaces}.yaml` into the glob `**.yaml`, which matches one path segment only.
// Source: `packages/builtins/src/finders/pattern.ts` in x18n-dev/x18n, checked on @x18n/cli 0.1.5.
// Remove `nestedResources` when `{namespaces}` finds the files in subfolders.
const nestedResources = globSync('*/**/*.yaml', { cwd: join(import.meta.dirname, LOCALES_DIR, SOURCE_LOCALE) })
  .map(file => file.replaceAll('\\', '/'))
  .sort()
  .map((file) => {
    const name = file.slice(0, -'.yaml'.length)
    return {
      pattern: `${LOCALES_DIR}/{locale}/${file}`,
      namespace: (KEY_PATHS[name] ?? name).replaceAll('/', '.'),
    }
  })

/** The first segments of the keys, such as `settings`. Each one is a YAML file or a folder of the source locale. */
const namespaces = readdirSync(join(import.meta.dirname, LOCALES_DIR, SOURCE_LOCALE))
  .filter(name => !name.endsWith('.ts'))
  .map(name => parse(name).name)

export default defineConfig({
  sourceLocale: SOURCE_LOCALE,
  presets: ['vue-i18n'],
  plugins: [translationKeys({ namespaces })],
  resources: [
    // The `index.ts` files only merge the YAML files, so x18n reads the YAML files alone.
    { pattern: `${LOCALES_DIR}/{locale}/{namespaces}.yaml` },
    ...nestedResources,
  ],
  usage: {
    // The Electron main process and the Natsume launcher rows get the translate function as a parameter.
    calls: [{ callee: 'params.i18n.t' }, { callee: 'input.translate' }],
    // Tests pass made-up keys to stub translate functions.
    exclude: ['**/*.test.ts', '**/*.spec.ts'],
  },
  // x18n checks how code uses the keys. Crowdin owns the translated locales, and
  // `.github/scripts/check-locales.ts` checks their content, so these checks stay off here.
  checks: {
    'missing-translation': 'off',
    'stale-translation': 'off',
    'placeholder-mismatch': 'off',
    'identical-to-source': 'off',
  },
  // Translators review on Crowdin.
  review: {
    enabled: false,
  },
})
