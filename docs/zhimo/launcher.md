# NatsumeAIRI launcher

NatsumeAIRI has a launcher window that can take over from the Hammerspoon launcher. It is off by default.
The code is in `apps/stage-tamagotchi/src/main/services/natsume/launcher`. Nobody has tried it on a Mac yet.

## Turn it on

Put `natsume-launcher-config.json` in the NatsumeAIRI data directory. The app reads it again each time it changes.

```json
{
  "enabled": true,
  "shortcut": "Ctrl+Alt+Shift+L",
  "quickCommands": [
    { "phrase": "docs", "action": { "type": "openUrl", "url": "https://example.com/docs" } }
  ]
}
```

- `shortcut` defaults to the test keys Ctrl+Alt+Shift+L. It needs Command, Control, Alt, or Super.
- `quickCommands` maps your phrase to one local action: `openPath`, `openUrl`, `runShortcut`, or `system`.
  A phrase that equals the input is the first row. No model sees it.
- `clipboardHistoryPath` is optional. It replaces the default path of the Hammerspoon clipboard history.

The app writes the result to `natsume-launcher-status.json`: `off`, `registered`, or `failed` with a reason.
If the shortcut does not register, a notification appears. A failed change keeps the earlier shortcut.
The app releases the shortcut when you turn the launcher off and when it quits.

Limits:

- The launcher refuses the Spotlight keys of AIRI. It cannot see the Push to Talk keys.
- macOS can accept a key that another app holds. So move the old key first, as [shortcuts.md](shortcuts.md) tells.

## Use it

| Key | Result |
| --- | --- |
| ↑ ↓, Control P, Control N | Move the selection. |
| Return | Run the row. A row that cannot be undone needs a second Return. |
| ⌘Return | Show a file or app in Finder. |
| ⌘1 to ⌘9 | Run that row of the screen. |
| ⌘C | Copy the path, address, or result. |
| Esc | Clear the input. Press it again to close and give the focus back. |
| ⌘Q, ⌘W | Close the launcher. They do not quit an app. |

A held key and a double click run no second time, so they cannot confirm a row.
A quick command for a system command that needs a second Return also needs it.

Start the input with `f ` for files, `k ` for running apps, `c ` for the clipboard, or `dl ` for downloads.

macOS can ask for permission on the first use of a command: Automation, Accessibility, or folder access.
Lock screen and Hide other apps need Accessibility.

## Test run

Use a new data directory, so your settings and the Hammerspoon launcher stay as they are.

1. Make sure that no app holds the test keys. A table in the output means that the system uses them:

   ```sh
   hs -c 'return hs.inspect(hs.hotkey.systemAssigned({"ctrl","alt","shift"}, "l"))'
   ```

2. Quit every AIRI and NatsumeAIRI. Then start one instance with the launcher on:

   ```sh
   dir=$(mktemp -d)
   printf '%s\n' '{"spotlightShortcutAccelerator":{"modifiers":["ctrl","alt","shift"],"key":"KeyK"}}' > "$dir/app-options.json"
   printf '%s\n' '{"enabled":true}' > "$dir/natsume-launcher-config.json"
   open -n --env "APP_USER_DATA_PATH=$dir" --env SERVER_CHANNEL_PORT=6132 /Applications/NatsumeAIRI.app
   ```

3. After the test, quit this instance and delete `$dir`.

## Speed

The app writes one line for each sample to `natsume-launcher-timing.log`. A line has a kind and milliseconds, and no input text.
Each open gives one `memory` and one `files` sample at most.

| Kind | From and to | p95 budget |
| --- | --- | --- |
| `open` | Shortcut event to a focused input | 100 ms |
| `memory` | First key after the open to the drawn rows | 50 ms |
| `files` | Last key before the first file batch to the drawn rows | 300 ms |
| `execute` | Return to the start of the local action | 50 ms |

Print the sample count and p95 of each kind:

```sh
python3 -I - "$dir/natsume-launcher-timing.log" <<'PY'
import json, math, sys
samples = {}
for line in open(sys.argv[1]):
    row = json.loads(line)
    samples.setdefault(row["kind"], []).append(row["ms"])
for kind, values in sorted(samples.items()):
    values.sort()
    print(kind, len(values), values[math.ceil(len(values) * 0.95) - 1])
PY
```

The `open` sample does not include the time from the key press to the shortcut event.
If a budget fails, record the kind, the samples, and the Mac. Then keep ⌘Space in Hammerspoon.

## Parity with the Hammerspoon launcher

"Done" means that the code exists. It does not mean that a Mac test passed.

| Behavior of the old launcher | NatsumeAIRI | State |
| --- | --- | --- |
| Apps, file names and Chinese names, hidden uninstallers | `apps.ts` | Done |
| Pinyin and English localization names of apps | | Gap |
| System Settings pages | `catalog.ts` | Done |
| Match order and usage weight | `match.ts`, `usage.ts` | Done. The history starts empty. |
| Recent apps on an empty input | `rows.ts` | Partial. It does not add the running apps. |
| Web search row, address row, calculator | `rows.ts` | Done |
| Text comes back within 30 seconds | `keys.ts` | Partial. It keeps the text, not an Esc-cleared text. |
| File search (`f `) | `files.ts` | Done |
| Open a terminal at a file (⌥Return) and "open a terminal here" | | Gap |
| Clipboard history (`c `) | `clipboard.ts` | Partial. It copies text and file paths from the Hammerspoon history. No paste, images, preview, or delete. |
| Quit a running app (`k `) | `processes.ts`, `execute.ts` | Partial. Apps in the Applications folders, memory only. |
| Lock, sleep, display off, Trash, eject, hide and quit apps | `execute.ts` | Done |
| Keep awake | `execute.ts` | Partial. No duration. |
| Latest downloads | `system.ts` | Done |
| Recent screenshots | | Gap |
| macOS Shortcuts | `system.ts`, `execute.ts` | Done |
| Local phrases before the model | `quickCommands` | Partial. No voice phrases and no character actions. |
| Browser tabs, bookmarks, and history (`t `) | | Gap |
| Player control (`m ` and the commands) | | Gap |
| Color picker | | Gap |
| Currency conversion | | Gap |
| Timers and alarms | | Gap |
| Time zone conversion | | Gap |
| Screen text recognition | | Gap |
| Calendar events | | Gap |
| osu! records and the daily summary | | Gap |
| "Ask DeepSeek" row | | Gap. The launcher sends nothing to a model. |
| Help screen and voice command screen | | Gap |
| Switch the input source to ABC | | Gap |
| Sync config and Hammerspoon reload, console, and quit | | Stays in Hammerspoon |

While a gap is open, the Hammerspoon launcher stays the daily launcher.
