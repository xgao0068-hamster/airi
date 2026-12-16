import type { useChatStore } from '@proj-airi/stage-ui/stores/chat'

import type { NatsumeReply } from '../../shared/eventa/natsume-reply-bubble'

import { errorMessageFrom } from '@moeru/std'
import { extractMessageText } from '@proj-airi/stage-ui/libs/chat-sync/wire-message'

/**
 * Sends the final reply of each turn that the user sent to the desktop bubble.
 *
 * The turn-complete hook runs only in the window that generates the reply, and never for a cancelled turn.
 * These turns are not sent: input from an external module, a notice about background work, and a silent turn such as
 * a scene reply or a background task. The reply of a sent message shows even if the user opens another conversation
 * before it arrives. Each window selects its own conversation, so this window cannot know the one that the user sees.
 */
export function initializeNatsumeReplyBubble(options: {
  chat: Pick<ReturnType<typeof useChatStore>, 'onChatTurnComplete'>
  send: (reply: NatsumeReply) => Promise<unknown>
}): () => void {
  return options.chat.onChatTurnComplete(async ({ output }, context) => {
    const { sessionId, turnId, input, message, speaks } = context
    if (input || speaks === false || (message.role === 'user' && message.notice))
      return
    const text = extractMessageText(output).trim()
    if (!text)
      return
    // The chat waits for its hooks, so the send must not hold the turn.
    void options.send({ sessionId, turnId, text }).catch((error) => {
      console.warn('[natsume] Failed to send the reply to the bubble:', errorMessageFrom(error))
    })
  })
}
