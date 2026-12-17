import type { Display } from 'electron'

import type { Point, Rgb } from '../../../../shared/natsume-launcher/color'
import type { I18n } from '../../../libs/i18n'
import type { ServerChannel } from '../../airi/channel-server'
import type { ColorPickIO, ScreenFrame } from './color-picker'

import { join } from 'node:path'
import process from 'node:process'

import { defineInvokeHandler } from '@moeru/eventa'
import { millisecondsInMinute, millisecondsInSecond } from 'date-fns/constants'
import { BrowserWindow, desktopCapturer, nativeImage, screen, systemPreferences } from 'electron'
import { isMacOS } from 'std-env'

import {
  electronNatsumeColorPickerDone,
  electronNatsumeColorPickerFrame,
  electronNatsumeColorPickerReady,
} from '../../../../shared/eventa/natsume-color-picker'
import { readPixel } from '../../../../shared/natsume-launcher/screen-bitmap'
import { baseUrl, getPreloadPath, getRendererRoot, load, withHashRoute } from '../../../libs/electron/location'
import { createWindowContext } from '../../../libs/electron/window-context'
import { excludeWindowFromTaskbar } from '../../../windows/shared/app-icon'
import { protectPrivilegedWindowNavigation, setupBaseWindowElectronInvokes } from '../../../windows/shared/window'
import { captureDisplay, supportsCaptureHelper } from './color-capture'

interface DisplayFrame extends ScreenFrame {
  display: Display
  /** The PNG of the picture, as a data URL. It has no color profile, so a reader takes its values as sRGB. */
  image: string
  /** The size of the picture in pixels. */
  width: number
  height: number
}

// The window covers the whole screen. These limits close it when the page does not answer.
const LOAD_TIMEOUT_MS = 5 * millisecondsInSecond
const PICK_TIMEOUT_MS = millisecondsInMinute

/** The helper that `scripts/natsume/build.sh` puts into the app bundle. */
const CAPTURE_HELPER = 'natsume-screen-capture'

/**
 * macOS gives the capture in the color space of the display, and the thumbnail of `desktopCapturer` has no
 * profile that tells which one. A guess from the properties of the display shows a wrong color for a custom profile.
 * So the helper reads the profile from the capture and converts the pixels to sRGB once.
 * The preview, the result, and the copy all come from that one bitmap.
 */
async function captureSrgb(display: Display, signal: AbortSignal): Promise<DisplayFrame> {
  const { bitmap, note } = await captureDisplay({ helper: join(process.resourcesPath, CAPTURE_HELPER), displayId: display.id, signal })
  console.info('[natsume-launcher] the color picker captured the display', { id: display.id, scaleFactor: display.scaleFactor, width: bitmap.width, height: bitmap.height }, note)
  const { width, height } = bitmap
  // The memory of `bitmap.bytes` is the only one that stays. This copy lives until `toDataURL()` ends.
  const image = nativeImage.createFromBitmap(Buffer.from(bitmap.bytes.buffer, bitmap.bytes.byteOffset, bitmap.bytes.byteLength), { width, height })
  return { display, image: image.toDataURL(), width, height, pixel: at => readPixel(bitmap, at) }
}

// Windows, Linux, and a macOS before 14 keep the thumbnail as it is. The helper needs ScreenCaptureKit screenshots.
// This choice is by the system version, not by an error, so a refused permission or a failed capture of the helper
// is a failed pick and never falls back to the thumbnail.
async function captureThumbnail(display: Display): Promise<DisplayFrame | undefined> {
  const sources = await desktopCapturer.getSources({
    types: ['screen'],
    thumbnailSize: {
      width: Math.round(display.bounds.width * display.scaleFactor),
      height: Math.round(display.bounds.height * display.scaleFactor),
    },
  })
  const source = sources.find(item => item.display_id === String(display.id))
  const image = source?.thumbnail
  if (!image || image.isEmpty())
    return
  const { width, height } = image.getSize()
  return {
    display,
    image: image.toDataURL(),
    width,
    height,
    pixel: ({ x, y }): Rgb => {
      // The bitmap has the bytes in the order blue, green, red, alpha.
      const [blue, green, red] = image.crop({ x, y, width: 1, height: 1 }).toBitmap()
      return [red, green, blue]
    },
  }
}

async function capture(signal: AbortSignal): Promise<DisplayFrame | undefined> {
  const display = screen.getDisplayNearestPoint(screen.getCursorScreenPoint())
  return isMacOS && supportsCaptureHelper(process.getSystemVersion()) ? captureSrgb(display, signal) : captureThumbnail(display)
}

async function select(params: { serverChannel: ServerChannel, i18n: I18n }, frame: DisplayFrame, signal: AbortSignal): Promise<Point | null> {
  const window = new BrowserWindow({
    ...frame.display.bounds,
    title: 'Natsume Color Picker',
    show: false,
    frame: false,
    hasShadow: false,
    roundedCorners: false,
    resizable: false,
    movable: false,
    minimizable: false,
    maximizable: false,
    fullscreenable: false,
    skipTaskbar: true,
    alwaysOnTop: true,
    enableLargerThanScreen: true,
    ...(isMacOS ? { type: 'panel' } : {}),
    webPreferences: { preload: getPreloadPath(), sandbox: false },
  })

  try {
    excludeWindowFromTaskbar(window)
    protectPrivilegedWindowNavigation(window)
    // Above the menu bar, so that its colors can be picked too.
    window.setAlwaysOnTop(true, 'screen-saver')
    window.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true, skipTransformProcessType: true })

    const { context } = createWindowContext(window)
    await setupBaseWindowElectronInvokes({ context, window, i18n: params.i18n, serverChannel: params.serverChannel })

    return await new Promise<Point | null>((resolve, reject) => {
      let timer = setTimeout(() => reject(new Error('The color picker window did not load')), LOAD_TIMEOUT_MS)
      const finish = (at: Point | null) => {
        clearTimeout(timer)
        resolve(at)
      }

      // A cancel can come during the setup above, and then its event already fired.
      if (signal.aborted)
        return finish(null)
      signal.addEventListener('abort', () => finish(null), { once: true })
      window.on('closed', () => finish(null))
      // A page that hangs cannot keep Esc from the user.
      window.webContents.on('before-input-event', (_event, input) => {
        if (input.key === 'Escape')
          finish(null)
      })

      defineInvokeHandler(context, electronNatsumeColorPickerFrame, () => {
        return { image: frame.image, width: frame.width, height: frame.height }
      })
      defineInvokeHandler(context, electronNatsumeColorPickerReady, () => {
        clearTimeout(timer)
        timer = setTimeout(finish, PICK_TIMEOUT_MS, null)
        window.setBounds(frame.display.bounds)
        window.show()
        window.focus()
        // Another window that takes the focus means that the user left the pick.
        window.once('blur', () => finish(null))
      })
      defineInvokeHandler(context, electronNatsumeColorPickerDone, payload => finish(payload?.at ?? null))

      load(window, withHashRoute(baseUrl(getRendererRoot()), '/natsume-color-picker', {
        query: { 'stage-runtime': 'minimal', 'synced-leader': 'false' },
      })).catch((error) => {
        clearTimeout(timer)
        reject(error)
      })
    })
  }
  finally {
    if (!window.isDestroyed())
      window.destroy()
  }
}

/** The screen and window boundary of the color picker. */
export function colorPickIO(params: { serverChannel: ServerChannel, i18n: I18n }): ColorPickIO<DisplayFrame> {
  return {
    capture,
    allowed: () => !isMacOS || systemPreferences.getMediaAccessStatus('screen') === 'granted',
    select: (frame, signal) => select(params, frame, signal),
  }
}
