# Natsume renderer host

This module starts the native Natsume renderer (`natsume-render`) from the AIRI desktop app.
The protocol is in `integrations/natsume-hammerspoon/engine/render-protocol.md`.

The host is off by default. It does not use the renderer, the socket, or the settings of the Hammerspoon install.

## When to use it

Use it to show the character from a test install of the app.
The character blinks in its waiting pose. About 30 seconds after the start, it goes to its idle pose.

Do not use it to replace the Hammerspoon install.
It does not handle speech bubbles, clicks, drag, walking, random gestures, or more than one display.

## Turn it on

1. Build the renderer with `integrations/natsume-hammerspoon/renderer.sh`.
2. Write `natsume-renderer-host-config.json` in the user data directory of the test app.
3. Start the app.

```json
{
  "enabled": true,
  "binaryPath": "/home/user/natsume-render",
  "packPath": "/home/user/pack/entry.json",
  "shellPath": "/home/user/engine/core/shell.json",
  "enabledListPath": "/home/user/natsume/enabled.json",
  "feedbackTablePath": "/home/user/natsume/feedback-table.json"
}
```

`scale` (default 2), `level` (default 3), and `position` (`{ "x": 40, "y": 600 }`) are optional.
Without `position`, the character stands near the bottom left corner of the primary display.

To turn the host off, set `enabled` to `false` and start the app again. The host stops its process when the app quits.

## Files at runtime

- Socket: `render.sock` in a new `/tmp/natsume-airi-*` directory for each launch.
- Renderer output: `natsume-renderer-host.log` in the user data directory.
