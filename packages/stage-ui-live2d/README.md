# `@proj-airi/stage-ui-live2d`

This package provides the Live2D renderer, Vue components, and runtime APIs for
Project AIRI. Each `Live2DRoot` owns one isolated renderer context.

## Use this package

Use `Live2DScene` when a Stage surface needs a complete Live2D renderer. Pass a
`Live2DContext` when the parent must inspect or control that renderer.

Use the context APIs for expression and motion registration. Character-owned
control policies select which registered controls AIRI can use.

```ts
import { createLive2D } from '@proj-airi/stage-ui-live2d'

const live2d = createLive2D({
  controlPolicy: () => characterAvatarModel.config.controls,
})

await live2d.expressions.execute({ name: 'happy', duration: 3 })
await live2d.motions.execute('motions/wave.motion3.json')
```

## Motion layers

`Live2DScene` combines several motion sources on one model.

- The focus target of Pixi follows the cursor, follows the idle eye focus, or goes back to the center.
  `resolveLive2DFocusTargetMode` selects the mode.
- A manual pose, for example a MAGIC pose, comes from `useLive2DMotionControl`. Pass
  `{ broadcast: false }` to `setPose` for a source that runs in each renderer.
- With `focusBias`, the scene biases a manual pose toward the cursor. `createLive2DFocusBias` owns the fade and the gains.
  The head turns part of the way, and the eyes cover the rest. The generated motion continues under the bias.
- A tap or a pat on the canvas plays a reaction from `createLive2DTouchReaction`, and the scene emits `touch`.
  `Model.touchAt` resolves the head or the body from the author hit areas, the head box, or the drawable bounds.

## Multi-angle suites

A source that ends in `.json`, and is not a `.model3.json`, can be a `natsume-live2d-multi-angle-v1` manifest.
The manifest lists one model for each body direction. `Live2DScene` loads the direction of the stored body yaw first,
then loads the other directions in the background. All directions share one Pixi container, one scale, and one position.

- `useL2dBodyTurn().bodyYawDeg` holds the body yaw from -180° to 180°. Each display model stores its own value.
- `createMultiAngleSelector` picks the direction. It keeps the current direction until the yaw is more than
  `hysteresis_deg` past the edge of its range. The back range crosses 180°.
- A new direction fades in over the old one for `crossfade_ms`, on the ticker of the stage.
  The old direction stays opaque below it until the fade ends.
- `Model.selectAngleById` cuts to a direction by `switch_id`.
- A suite uses the `full-body` fit (`computeModelFit`). At user scale 1 and Y 0, the whole canvas shows, centered, with a margin. A single model keeps the `upper-body` fit.
- A direction can declare fewer expressions than the front. `live2d.expressions.declared` holds the names of the shown direction.
  The Stage publishes them through `useSharedLive2D`, and the settings window disables the others.
- The Natsume preset starts with the drop shadow off. The shadow filter carries the theme color, which shows as a cyan halo on the hair.
- Every direction keeps its textures until the scene unmounts. The Natsume suite has seven 4096 px textures. Each takes 64 MB of GPU memory before mipmaps.

A single model, a `.zip`, and a blob URL load as before.

## Do not use this package

Do not store Character state or cross-window state in this package. Keep that
state in `@proj-airi/stage-ui` and pass the required configuration to the
Live2D context.

Do not use the renderer context as persistent storage. Its state ends when its
owning Vue scope or renderer is disposed.
