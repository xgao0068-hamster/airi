# Natsume for Hammerspoon

The source revision is recorded in `paired-with.txt`. Set the local `zhimo.assetsRoot` key to the absolute path to the separately installed assets. The optional `zhimo.prefsRepoRoot` key selects the checkout that owns the settings worktree. The renderer build also accepts `NATSUME_ASSETS_ROOT`.

During the switch this snapshot uses asset pack 0.3.25. `focus-companion_spec.js` and `weight-shift_spec.js` check that version. When upgrading to 0.3.27, update the assertions and restore the seam, bow segment, and hand-attachment cases in the source regression suite.

The plugin workshop and the old art inspection tools stay in the source repository.

## Install and switch on macOS

1. Prepare the settings checkout with an assembled asset pack and its `prefs` worktree.
2. Preview the switch with `zsh integrations/natsume-hammerspoon/switch.sh --dry-run`.
3. Run `switch.sh` to build the renderer, move the Hammerspoon links, and record the previous setup.
4. Use `install.sh` for later repairs and the settings panel to update both checkouts.

On the designated test Mac, set the local Hammerspoon preference `zhimo.preReleaseMachine` to true.
Check out the selected fork dev commit and pass its full SHA with `switch.sh --pre-release`.
Use an isolated settings checkout with a local remote for pre-release prefs sync.
The update skips prefs sync during pre-release when the remote is on the network.

To return to the earlier setup, run `switch.sh --rollback --to-old`.
If the saved revision already has the old code removed, pass the old main SHA after `--to-old`.
The rollback keeps copies of the newer settings in the switch history directory.

## NatsumeAIRI reply bubble

If the built-in renderer host of NatsumeAIRI is on, the reply shows only on its character, and this socket does not open.
See `apps/stage-tamagotchi/src/main/services/natsume/renderer-host/README.md`.

The `natsume-airi` plugin shows the final reply of a message that you send in NatsumeAIRI on the Natsume bubble.
The mouth moves and no voice plays. The reply is cut to 200 characters. It is off until you turn on both sides.
A reply that arrives while Natsume is hidden is dropped, and it does not show later.

The app user data directory of NatsumeAIRI is `$APP_USER_DATA_PATH` when you set it.
Without it, look under `~/Library/Application Support` for the directory of the app.

Turn it on:

1. Create the switch file, then restart NatsumeAIRI.

   ```sh
   mkdir -p "<user data>/natsume-bubble" && touch "<user data>/natsume-bubble/enabled"
   ```

2. Give Hammerspoon the socket path and reload the plugin.

   ```sh
   hs -c 'hs.settings.set("zhimo.natsume-airi.socket", "<user data>/natsume-bubble/reply.sock"); core.reload("natsume-airi")'
   ```

Turn it off:

```sh
hs -c 'hs.settings.clear("zhimo.natsume-airi.socket"); core.reload("natsume-airi")'
rm "<user data>/natsume-bubble/enabled"
```

Restart NatsumeAIRI after you delete the file. Each side also works alone when the other side is off or closed.

## NatsumeAIRI question bridge

A free question by right ⌘ can go to the normal chat of NatsumeAIRI. It is off until you turn on both sides.
The hotkey, the recording, and the check of the heard text stay in Hammerspoon.

A question goes to NatsumeAIRI only if all of these are true:

- No text is selected, and you drew no box on the screen.
- The words are not a writing command, for example "翻译", "改短", or "帮我写".
- The words do not name the clipboard, and they do not match a preset.

All other questions use DeepSeek as before. The `writing` list of the `llm` voice words adds writing commands.

What you get:

- NatsumeAIRI receives only the words of the question. It gets no app name, window title, or clipboard.
- The reply shows once on the answer card, when it is complete. ↩ copies it.
- NatsumeAIRI speaks the reply and shows its reply bubble, as it does for a typed message.
- A follow-up on the same card goes to the same conversation, also if it is a writing command.
- Esc or a closed card cancels the question.

The app user data directory is the one of the reply bubble below. Turn the bridge on:

1. Create the switch file, then restart NatsumeAIRI.

   ```sh
   mkdir -p "<user data>/natsume-ask" && touch "<user data>/natsume-ask/enabled"
   ```

2. Turn on the `natsume-airi` plugin, then give it the socket path.

   ```sh
   hs -c 'hs.settings.set("zhimo.natsume-airi.askSocket", "<user data>/natsume-ask/ask.sock")'
   ```

Turn it off with one command. The next question uses DeepSeek:

```sh
hs -c 'hs.settings.clear("zhimo.natsume-airi.askSocket")'
```

To close the socket too, delete `<user data>/natsume-ask/enabled` and restart NatsumeAIRI.

When a question fails, the card gives the reason and stays open. No question goes to DeepSeek by itself.
↩ tries again. A retry after a lost connection asks for the result of the same question.
The button "关掉桥接" clears the setting. After that, ↩ sends the question to DeepSeek.

The socket takes one JSON object in each line. Only the current user can open it, and each test instance has its own.

## Release

From a Mac, run `release.sh --dry-run <commit>` after the manual Natsume CI run passes on that dev commit.
Run the same command without `--dry-run` to confirm and fast-forward fork main.
