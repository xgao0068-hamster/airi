import type { Point } from '../natsume-launcher/color'

import { defineInvokeEventa } from '@moeru/eventa'

// The main process registers these handlers only on the context of the color picker window.

/** The picture of the display, with its size in physical pixels. */
export const electronNatsumeColorPickerFrame = defineInvokeEventa<{ image: string, width: number, height: number }>('eventa:invoke:natsume:color-picker:frame')
/** The picture is drawn, so the window can show without a flash. */
export const electronNatsumeColorPickerReady = defineInvokeEventa<void>('eventa:invoke:natsume:color-picker:ready')
/** The picked pixel of the picture, or `null` when the user cancels. */
export const electronNatsumeColorPickerDone = defineInvokeEventa<void, { at: Point | null }>('eventa:invoke:natsume:color-picker:done')
