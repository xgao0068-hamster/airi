# Natsume launcher

The native launcher window of NatsumeAIRI. It is off by default.

Use it to open apps and files and to run local commands. Do not use it to talk to a model. Spotlight does that.

[docs/zhimo/launcher.md](../../../../../../../docs/zhimo/launcher.md) tells the config, the keys, the test run, and the gaps.

| File | Content |
| --- | --- |
| `index.ts` | Config, shortcut, window, and handlers. |
| `shortcut.ts`, `focus.ts` | The global shortcut and the open and close state. |
| `apps.ts`, `files.ts`, `processes.ts`, `clipboard.ts` | The providers. |
| `execute.ts` | The actions that the user selects. |
| `system.ts`, `window.ts` | The macOS and Electron boundaries. |

The ranking and the key map are in `src/shared/natsume-launcher`. The page is `src/renderer/pages/natsume-launcher.vue`.
