import type { createContext } from '@moeru/eventa/adapters/electron/main'

import type { NatsumeReplyBubbleServer } from './reply-bubble'

import { useLogg } from '@guiiai/logg'
import { defineInvokeHandler } from '@moeru/eventa'

import { electronNatsumeReplyBubble } from '../../../shared/eventa/natsume-reply-bubble'
import { startNatsumeReplyBubbleServer } from './reply-bubble'

/** Connects the renderer to the local bubble socket. The handler also answers while the bridge is off. */
export async function setupNatsumeReplyBubble(options: {
  context: ReturnType<typeof createContext>['context']
  userDataPath: string
}): Promise<{ close: () => Promise<void> }> {
  let server: NatsumeReplyBubbleServer | undefined
  defineInvokeHandler(options.context, electronNatsumeReplyBubble, reply => server?.publish(reply))
  try {
    server = await startNatsumeReplyBubbleServer(options.userDataPath)
  }
  catch (error) {
    // The bridge is optional, so the app starts without it.
    useLogg('natsume-reply-bubble').useGlobalConfig().withError(error).warn('Failed to start the bubble socket')
  }
  return { close: async () => server?.close() }
}
