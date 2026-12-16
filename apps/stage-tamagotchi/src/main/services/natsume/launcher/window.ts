import type { I18n } from '../../../libs/i18n'
import type { ServerChannel } from '../../airi/channel-server'

import { BrowserWindow, screen } from 'electron'
import { isMacOS } from 'std-env'

import icon from '../../../../../resources/icon.png?asset'

import { baseUrl, getPreloadPath, getRendererRoot, load, withHashRoute } from '../../../libs/electron/location'
import { createWindowContext } from '../../../libs/electron/window-context'
import { excludeWindowFromTaskbar } from '../../../windows/shared/app-icon'
import { protectPrivilegedWindowNavigation, setupBaseWindowElectronInvokes, transparentWindowConfig } from '../../../windows/shared/window'

// The size and place of the Hammerspoon launcher: nine rows, with the top edge a fifth below the screen top.
const WIDTH = 640
const HEIGHT = 508
const TOP_RATIO = 1 / 5

export function launcherBounds() {
  const { bounds } = screen.getDisplayNearestPoint(screen.getCursorScreenPoint())
  return {
    x: Math.round(bounds.x + (bounds.width - WIDTH) / 2),
    y: Math.round(bounds.y + bounds.height * TOP_RATIO),
    width: WIDTH,
    height: HEIGHT,
  }
}

/**
 * Creates the hidden launcher window. The caller registers its handlers, and then calls `load`.
 * The window is built before the first press, so that a press only shows it.
 */
export async function createLauncherWindow(params: { serverChannel: ServerChannel, i18n: I18n }) {
  const window = new BrowserWindow({
    ...transparentWindowConfig(),
    titleBarStyle: undefined,
    title: 'Natsume Launcher',
    width: WIDTH,
    height: HEIGHT,
    show: false,
    resizable: false,
    maximizable: false,
    minimizable: false,
    fullscreenable: false,
    skipTaskbar: true,
    alwaysOnTop: true,
    icon,
    // A panel takes the keyboard without making this app the active one, so the app in front keeps its place.
    ...(isMacOS ? { type: 'panel' } : {}),
    webPreferences: {
      preload: getPreloadPath(),
      sandbox: false,
      // The hidden page must keep the index current and answer the first press at once.
      backgroundThrottling: false,
    },
  })

  excludeWindowFromTaskbar(window)
  protectPrivilegedWindowNavigation(window)
  window.setAlwaysOnTop(true, 'pop-up-menu')
  // Without `skipTransformProcessType`, macOS hides the Dock icon of the app.
  window.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true, skipTransformProcessType: true })

  const { context } = createWindowContext(window)
  await setupBaseWindowElectronInvokes({ context, window, i18n: params.i18n, serverChannel: params.serverChannel })

  return {
    window,
    context,
    load: () => load(window, withHashRoute(baseUrl(getRendererRoot()), '/natsume-launcher', {
      query: {
        'stage-runtime': 'minimal',
        'synced-leader': 'false',
      },
    })),
  }
}
