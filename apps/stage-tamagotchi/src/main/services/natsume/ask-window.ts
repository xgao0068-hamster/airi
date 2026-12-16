import type { WebContents } from 'electron'

import type { NatsumeAskRunner } from './ask-bridge'

import { useLogg } from '@guiiai/logg'
import { defineInvoke } from '@moeru/eventa'
import { BrowserWindow } from 'electron'

import { electronNatsumeAskPrepare, electronNatsumeAskRun } from '../../../shared/eventa/natsume-ask'
import { createWindowContext } from '../../libs/electron/window-context'
import { startNatsumeAskServer } from './ask-bridge'

/** Runs each question in the window that `getRuntime` names at that moment. */
function windowRunner(getRuntime: () => WebContents | undefined): NatsumeAskRunner {
  async function inWindow<T>(missing: T, call: (context: ReturnType<typeof createWindowContext>['context']) => Promise<T>) {
    const sender = getRuntime()
    const window = sender && !sender.isDestroyed() ? BrowserWindow.fromWebContents(sender) : null
    if (!window || window.isDestroyed())
      return missing
    const { context, dispose } = createWindowContext(window)
    try {
      return await call(context)
    }
    finally {
      await dispose()
    }
  }

  return {
    prepare: (request, signal) => inWindow<Awaited<ReturnType<NatsumeAskRunner['prepare']>>>(
      { ok: false, code: 'not-ready' },
      context => defineInvoke(context, electronNatsumeAskPrepare)(request, { signal }),
    ),
    run: (request, signal) => inWindow<Awaited<ReturnType<NatsumeAskRunner['run']>>>(
      { ok: false, code: 'failed' },
      context => defineInvoke(context, electronNatsumeAskRun)(request, { signal }),
    ),
  }
}

/** Connects the ask socket to the stage window. Without the switch file, nothing starts. */
export async function setupNatsumeAsk(options: {
  userDataPath: string
  getRuntime: () => WebContents | undefined
}): Promise<{ close: () => Promise<void> }> {
  try {
    const server = await startNatsumeAskServer(options.userDataPath, windowRunner(options.getRuntime))
    return { close: async () => server?.close() }
  }
  catch (error) {
    // The bridge is optional, so the app starts without it.
    useLogg('natsume-ask').useGlobalConfig().withError(error).warn('Failed to start the ask socket')
    return { close: async () => {} }
  }
}
