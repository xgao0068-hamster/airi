import type { createContext } from '@moeru/eventa/adapters/electron/main'

import type { NatsumeReplyBubbleServer } from './reply-bubble'

import { useLogg } from '@guiiai/logg'
import { defineInvokeHandler } from '@moeru/eventa'

import { electronNatsumeReplyBubble } from '../../../shared/eventa/natsume-reply-bubble'
import { createReplyGate, startNatsumeReplyBubbleServer } from './reply-bubble'

/**
 * Connects the renderer to one display target of the reply. The handler also answers while the bridge is off.
 *
 * With `showReply`, the built-in renderer host is the only target. The socket does not open, so the
 * Hammerspoon install of the same Mac cannot show the reply too. Without it, the target is the local socket.
 */
export async function setupNatsumeReplyBubble(options: {
  context: ReturnType<typeof createContext>['context']
  userDataPath: string
  showReply?: (text: string) => void
}): Promise<{ close: () => Promise<void> }> {
  const { showReply } = options
  if (showReply) {
    const gate = createReplyGate()
    defineInvokeHandler(options.context, electronNatsumeReplyBubble, (input) => {
      const reply = gate(input)
      if (reply)
        showReply(reply.text)
    })
    return { close: async () => {} }
  }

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
