# Natsume launcher

The native launcher window of NatsumeAIRI. It is off by default.

Use it to open apps and files and to run local commands. It sends text to a model only when you run the Ask Natsume row.
For a chat input, use Spotlight.

[docs/zhimo/launcher.md](../../../../../../../docs/zhimo/launcher.md) tells the config, the keys, what needs Hammerspoon, the test run, and the gaps.

| File | Content |
| --- | --- |
| `index.ts` | Config, shortcut, window, and handlers. |
| `shortcut.ts`, `focus.ts` | The global shortcut and the open and close state. |
| `apps.ts`, `files.ts`, `processes.ts`, `clipboard.ts`, `screenshots.ts`, `browser.ts` | The providers. |
| `player.ts` | The state and the commands of the local players. |
| `rates.ts` | The cached exchange rate table. |
| `color-picker.ts`, `color-window.ts` | One color pick, and its screen and window boundary. |
| `color-capture.ts` | Runs the capture helper of the app bundle. The helper gives one display in sRGB. |
| `hammerspoon.ts` | The calls for the data that Hammerspoon owns. |
| `awake.ts` | Keep awake, with a duration. |
| `execute.ts` | The actions that the user selects. |
| `system.ts`, `window.ts` | The macOS and Electron boundaries. |

The ranking and the key map are in `src/shared/natsume-launcher`. The page is `src/renderer/pages/natsume-launcher.vue`.
The page of the color picker is `src/renderer/pages/natsume-color-picker.vue`.
The pixel read of the capture is in `src/shared/natsume-launcher/screen-bitmap.ts`. The helper is `scripts/natsume/screen-capture.swift`.
