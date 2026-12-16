import type { WebContents } from 'electron'

import type { NatsumeAskRunner } from './ask-bridge'

import { randomUUID } from 'node:crypto'

import { useLogg } from '@guiiai/logg'
import { defineInvoke } from '@moeru/eventa'
import { minutesToMilliseconds, secondsToMilliseconds } from 'date-fns'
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

/**
 * Sends one typed question to the chat of the stage window, as the ask socket does for a spoken one. The
 * chat shows and speaks the reply. It rejects with the refusal or failure code.
 */
export async function askInStageWindow(getRuntime: () => WebContents | undefined, text: string): Promise<void> {
  const runner = windowRunner(getRuntime)
  const prepared = await runner.prepare({}, AbortSignal.timeout(secondsToMilliseconds(5)))
  if (!prepared.ok)
    throw new Error(prepared.code)
  const result = await runner.run({ requestId: randomUUID(), sessionId: prepared.sessionId, text }, AbortSignal.timeout(minutesToMilliseconds(2)))
  if (!result.ok)
    throw new Error(result.code)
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
