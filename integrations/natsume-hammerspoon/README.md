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

## Release

From a Mac, run `release.sh --dry-run <commit>` after the manual Natsume CI run passes on that dev commit.
Run the same command without `--dry-run` to confirm and fast-forward fork main.
