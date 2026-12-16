# Global shortcuts in NatsumeAIRI: owners, test run, and switch order

This page comes from a reading of the code. Nobody has tried it on a Mac yet.
It changes no setting. The switch below starts only after PRO-838 passes every daily-use check.

## Owners now

| Entry | Keys | Owner | Where the keys are set |
| --- | --- | --- | --- |
| Launcher | ⌘Space (the other choice is ⌥Space) | Hammerspoon plugin `launcher` | `launcher.hotkey` in the shared `settings.json` |
| NatsumeAIRI launcher (off by default) | Ctrl+Alt+Shift+L when on | NatsumeAIRI | `natsume-launcher-config.json` |
| Ask by voice | Hold right ⌘ | Hammerspoon plugin `natsume-ask` | In the plugin code |
| Answer of a free question | Same key | DeepSeek, or NatsumeAIRI if the question bridge is on | See the integration README |
| Voice command | Hold right ⌥ | Hammerspoon plugin `natsume-listen` | In the plugin code |
| AIRI Spotlight (a chat input) | Ctrl+Shift+A | NatsumeAIRI | Settings → System → window shortcuts |
| AIRI Push to Talk | Ctrl+Shift+Space | NatsumeAIRI | Settings → System → window shortcuts |

Official AIRI has the same two default keys. Quit it before you test NatsumeAIRI.

## What AIRI does with a shortcut

- Spotlight: a press opens the input and gives it focus. A second press keeps it open. Esc or a click outside hides it.
- Push to Talk: key down starts the input and key up ends it. A held key sends one press.
- Two AIRI shortcuts cannot use one key combination. The settings page rejects the second one.
- If Spotlight does not register at start, a notification appears and the settings page says so.
- If Push to Talk does not register, the settings page gives the reason.
- AIRI releases its shortcuts when it quits. macOS releases them when the process stops.

Limits:

- Nobody has checked if macOS tells AIRI that another app holds the Spotlight keys. If it does not, no error appears.
- Push to Talk reads keys and does not take them. Another app with the same keys also reacts, with no error.
- After you allow Accessibility, record the key again or restart AIRI. The code does not register again by itself.

## Isolated test run

Use a new data directory, so your settings do not change. The test keys are Ctrl+Alt+Shift+K (Spotlight) and Ctrl+Alt+Shift+J (Push to Talk).

1. Make sure that no app holds the test keys. A table in the output means that the system uses the key:

   ```sh
   hs -c 'return hs.inspect(hs.hotkey.systemAssigned({"ctrl","alt","shift"}, "k"))'
   hs -c 'return hs.inspect(hs.hotkey.systemAssigned({"ctrl","alt","shift"}, "j"))'
   ```

   Then press each combination in a text editor. If an app reacts, choose other letters.
2. Quit every AIRI and NatsumeAIRI. Write the Spotlight test key first, so the new instance never takes the default:

   ```sh
   dir=$(mktemp -d)
   printf '%s\n' '{"spotlightShortcutAccelerator":{"modifiers":["ctrl","alt","shift"],"key":"KeyK"}}' > "$dir/app-options.json"
   open -n --env "APP_USER_DATA_PATH=$dir" --env SERVER_CHANNEL_PORT=6132 /Applications/NatsumeAIRI.app
   ```

3. Set the Push to Talk key and the Hearing input mode in this instance. See [voice-loop.md](voice-loop.md).
4. After the test, quit this instance and delete `$dir`.

## Switch order

Do this for one entry at a time. The old keys go first, because two owners of one key can both react.

### Launcher

NatsumeAIRI has its own launcher window. It is off until you turn it on. See [launcher.md](launcher.md) for the config, the gaps, and the test run.
Do not move ⌘Space for daily use before the gaps that you use are closed.
`launcher.hotkey` is in the shared settings, so one change reaches every Mac that syncs them.

1. In the Natsume settings panel, set the launcher key to ⌥Space. Check that ⌘Space no longer opens the launcher.
2. Run the NatsumeAIRI app. Then run the switch command:

   ```sh
   python3 -I -B scripts/natsume/launcher-handoff.py switch --data-dir "<NatsumeAIRI data directory>" \
     --settings "$(hs -c 'return require("core.paths").settings')"
   ```

3. Check that ⌘Space opens the new launcher once, that it takes focus, and that it survives a restart.
4. To go back, run the rollback command. After it prints the old key, set that key in the settings panel:

   ```sh
   python3 -I -B scripts/natsume/launcher-handoff.py rollback --data-dir "<NatsumeAIRI data directory>"
   ```

The command prints the old key only after NatsumeAIRI reports `off` or stops. A `failed` status is not enough.
If it refuses, quit NatsumeAIRI and run it again. A failed switch also tells you if NatsumeAIRI can still hold a key.

### Voice keys

Not possible yet. An AIRI shortcut needs a key that is not a modifier, so it cannot take right ⌘ or right ⌥ alone.
Keep both in Hammerspoon. AIRI Push to Talk uses its own combination.

Right ⌘ does not need this to reach NatsumeAIRI. The question bridge sends the heard text of a free question.
See [the integration README](../../integrations/natsume-hammerspoon/README.md#natsumeairi-question-bridge).

When AIRI can take a single modifier key:

1. Snapshot: write down the plugin switches of this Mac and the AIRI Push to Talk key.
2. Unbind the old key: turn off `natsume-ask` or `natsume-listen` on this Mac. The switch also removes the other features of the plugin.
3. Bind the new entry and check press and release.
4. If a step fails, remove the new binding first. Then turn the plugin on and hold the old key.
