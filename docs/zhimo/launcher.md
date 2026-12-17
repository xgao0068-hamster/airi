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
  `{ "type": "voiceCommand", "id": "hide" }` runs one command of the voice command screen.
- `clipboardHistoryPath` is optional. It replaces the default path of the Hammerspoon clipboard history.
- `currencyTargets` lists the currencies of a conversion with no target. It defaults to `["CNY", "AUD"]`.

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
| ⌘Return | Show a file or app in Finder. On an event, open Calendar. On the Ask row, open Claude in the browser. |
| ⌥Return | Open the folder of a file in Warp. |
| ⌘1 to ⌘9 | Run that row of the screen. |
| ⌘C | Copy the path, address, result, or clipboard entry. |
| ⌘⌫ | Remove a clipboard entry or a timer. It needs a second press. |
| ⌫ | With an empty input, on a timer: remove it. It needs a second press. |
| ⌘/ or `?` | Open the help screen. |
| ⌘R | On the color screen, pick a color on the screen. |
| Esc | Clear the input. Press it again to close and give the focus back. |
| ⌘Q, ⌘W | Close the launcher. They do not quit an app. |

A held key and a double click run no second time, so they cannot confirm a row.
A quick command for a system command that needs a second Return also needs it.
The text of a launcher that closed without an action comes back for 30 seconds, also after Esc cleared it.

| Start the input with | List |
| --- | --- |
| `f ` | Files |
| `k ` | Running apps, with memory and processor use |
| `c ` | Clipboard history. Return pastes. The pane on the right shows the text or the image. |
| `dl ` | Latest downloads |
| `ss ` | Recent screenshots |
| `cal ` | Events of today and tomorrow |
| `osu! ` | osu! records of today and this week |
| `vc ` | Voice commands, which include the actions of the character |
| `t ` | Tabs, bookmarks, and history |
| `m ` | The player |
| `color ` | Colors |

In the main list you can also type:

- A timer (`25m tea`), an alarm (`alarm 7:30`), or a time to stay awake (`awake 2h`).
- A time zone query (`Tokyo now`, `Tokyo 3pm`).

The **Ask Natsume** row sends the text to the chat of the character. Nothing goes to a model before you run that row.

## What needs Hammerspoon

Hammerspoon stays on the Mac for the voice keys, and it owns some data. A second owner in this app would lose changes.
So the launcher asks Hammerspoon through the `hs` tool. `init.lua` loads `hs.ipc` for it.

| Feature | Owner in Hammerspoon |
| --- | --- |
| Timers and alarms | `launcher-daily`, the same table as the voice alarm |
| Paste, image copy, and delete of a clipboard entry | `launcher-clipboard` |
| Screen text recognition | `launcher-daily`. The character tells the result. |
| Calendar events | `natsume-reminders` |
| osu! records | `natsume-desktop` |
| Voice commands | `natsume-listen` |
| Latin input while the launcher is open | `hs.keycodes` |

If Hammerspoon does not answer, these rows say so, or a notification appears. A copy of clipboard text still works.
The launcher sends data to `hs` as base64, so no text that you type becomes Lua code.

## Web pages

- `t ` lists the open tabs of Dia, Chrome, Arc, and Safari. It also finds bookmarks and history.
- The main search shows five web rows at most. Each row names its browser.
- Return on a tab switches to it. Return on a bookmark or history page opens it in that browser.
- Bookmarks and history come from Dia only.
- The first `t ` can show one Automation prompt for each browser that runs.
- Before that, the main search reads no tab, so it shows no prompt. It shows Dia bookmarks and history.
- Tabs and pages stay on the Mac. Nothing goes to a model or to the network.

## Player

- `m ` shows what plays, then the commands. The window stays open after Return.
- In the main search, a player command closes the window. `vol 40` or `音量 40` sets the system volume.
- A video can only pause and change the volume.
- With nothing to control, Play opens NetEase Cloud Music.
- NetEase Cloud Music is controlled through its menu. This needs Automation and Accessibility.
- A video, or a refused menu item, uses the media key. This needs Accessibility.

## Colors

- `color ` shows Pick a color and up to 20 recent colors.
- A color such as `color #9fb8a4` shows HEX, RGB, OKLCH, and SwiftUI forms. Return copies one.
- A pick shows a still picture of the screen under the pointer, with a lens.
- Click or press Return to pick. Press Esc or right-click to cancel. The arrows move by one pixel.
- The first pick asks for Screen Recording. The picture stays in memory and goes nowhere.
- The lens, the result, and the copy show one sRGB value of one pixel of one picture.
- On macOS, a helper in the app captures the display. It reads the color profile of the capture, and Core Graphics converts the pixels to sRGB once.
  This also works for a wide gamut display and for a display with a custom profile.
- The helper needs macOS 14 or later. A macOS 12 or 13, Windows, and Linux keep the thumbnail as it is, so a wide gamut display there still gives its own values.
  The choice follows the system version only. On macOS 14 or later, a refused permission or a failed helper is a failed pick, and the thumbnail never replaces it.
- The pick fails, with no window and nothing copied, when the helper is missing, fails, or has no answer in 10 seconds.
  A cancel or a timeout ends the helper.

## Currency

- `100 usd`, `100 usd to cny`, and `100 美元换人民币` show a result. Return copies the number.
- An unknown code gets a message when the input still reads as a conversion. `3 min` shows no row.
- Without a result, the state row is selected. It says that the rates load, that there are none, or that a code is unknown.
- Return and a held Return then do nothing. The web search and the Ask row run only after you select them.
- Without a rate table, two ISO codes or a currency word make a conversion. So `10 top` waits and `2 pdf` does not.
- A result that arrives late takes the selection, unless you moved it with a key or the mouse.
- Rates come from the European Central Bank through frankfurter.dev. open.er-api.com adds other currencies.
- The app fetches the table when the cached one is 20 hours old. The request holds no amount.
- Without a network, the row shows the cached rate and says so. With no table, it says that there are no rates.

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

The test instance talks to the Hammerspoon of this Mac, so it changes real timers and the real clipboard history.
Use a label such as `test` for a timer, and remove only entries that you copied for the test.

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

"Code" means that the code exists. Nobody has run it on a Mac, so no row is a passed test.
Paths of tests are in `apps/stage-tamagotchi/src`. `main/` stands for `main/services/natsume/launcher/`,
and `shared/` for `shared/natsume-launcher/`.

| Behavior of the old launcher | State | State owner | Second press | Test | Check on a Mac |
| --- | --- | --- | --- | --- | --- |
| Apps, file names, Chinese names, hidden uninstallers | Code | NatsumeAIRI | No | `main/apps.test.ts` | Yes |
| Pinyin and English localization names | Code | macOS text transform | No | `main/apps.test.ts` | The transform runs through `osascript` |
| System Settings pages | Code | NatsumeAIRI | No | | Yes |
| Match order and usage weight | Code. The history starts empty. | NatsumeAIRI | No | `shared/rows.test.ts` | |
| Recent and running apps on an empty input | Code | NatsumeAIRI | No | `shared/rows.test.ts` | |
| Web search, address, calculator | Code | NatsumeAIRI | No | `shared/rows.test.ts` | |
| Text comes back within 30 seconds, also after Esc | Code | The page | No | `shared/keys.test.ts` | Selection and focus |
| File search (`f `) | Code | Spotlight index | No | `main/files.test.ts` | |
| ⌥Return and "open a terminal here" | Code | Warp, Finder | No | `main/execute.test.ts` | Automation permission for Finder |
| Clipboard: paste, images, full text, delete | Code | Hammerspoon | Delete | `main/clipboard.test.ts`, `main/hammerspoon.test.ts` | Paste into the earlier app |
| Quit a running app (`k `), with processor use | Code. Apps in the Applications folders. | NatsumeAIRI | No, as before | `main/processes.test.ts` | |
| Lock, sleep, Trash, eject, hide and quit apps | Code | NatsumeAIRI | Trash, quit | `main/execute.test.ts` | |
| Keep awake, with a duration | Code | NatsumeAIRI | No | `main/awake.test.ts` | The end does not survive a restart |
| Latest downloads | Code | NatsumeAIRI | No | | |
| Recent screenshots | Code | NatsumeAIRI | No | `main/screenshots.test.ts` | Folder permission |
| macOS Shortcuts | Code | NatsumeAIRI | No | | |
| Timers and alarms | Code | Hammerspoon | Cancel | `shared/time.test.ts`, `main/hammerspoon.test.ts` | Sound and notification |
| Time zone conversion | Code | NatsumeAIRI | No | `shared/timezones.test.ts` | |
| Screen text recognition | Code | Hammerspoon | No | `main/hammerspoon.test.ts` | Screen Recording permission, Esc |
| Calendar events | Code | Hammerspoon | No | `main/hammerspoon.test.ts`, `shared/rows.test.ts` | Calendar permission |
| osu! records and the daily summary | osu! today and week. No "today" screen. | Hammerspoon | No | `shared/rows.test.ts` | |
| Ask a model | Code. Ask Natsume in place of DeepSeek. | Chat of the character | No | `shared/rows.test.ts` | The reply shows |
| Help screen | Code | NatsumeAIRI | No | `shared/rows.test.ts` | |
| Voice command screen and character actions | Code. `vc `, not by voice. | Hammerspoon | No, as before | `shared/rows.test.ts` | |
| Local phrases before the model | Code. Quick commands and voice command names. | NatsumeAIRI, Hammerspoon | As the command | `shared/rows.test.ts` | |
| Switch the input source to ABC | Code | Hammerspoon | No | | The earlier source comes back |
| Browser tabs, bookmarks, and history (`t `) | Code. No setting for the history count. | The browsers | No | `shared/browser.test.ts`, `main/browser.test.ts` | Automation permission |
| Player control (`m ` and the commands) | Code. A web video shows the browser name. No volume bar. | The players | No | `main/player.test.ts` | Automation and Accessibility permissions |
| Color picker | Code. The lens works on a still picture of the screen. | NatsumeAIRI | No | `main/color-picker.test.ts`, `shared/color.test.ts` | Screen Recording permission |
| Currency conversion | Code. No setting turns it off. | NatsumeAIRI | No | `main/rates.test.ts`, `shared/currency.test.ts` | Network and offline |
| Sync config and Hammerspoon reload, console, and quit | Stays in Hammerspoon | | | | |

While a gap is open, the Hammerspoon launcher stays the daily launcher.
