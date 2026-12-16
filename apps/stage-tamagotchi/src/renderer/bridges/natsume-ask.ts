import type { getElectronEventaContext } from '@proj-airi/electron-vueuse'
import type { useChatStore } from '@proj-airi/stage-ui/stores/chat'
import type { useChatSessionStore } from '@proj-airi/stage-ui/stores/chat/session-store'

import type { NatsumeAskPreparation, NatsumeAskResult } from '../../shared/eventa/natsume-ask'

import { defineInvokeHandler } from '@moeru/eventa'
import { errorMessageFrom } from '@moeru/std'
import { extractMessageText } from '@proj-airi/stage-ui/libs/chat-sync/wire-message'

import { electronNatsumeAskPrepare, electronNatsumeAskRun } from '../../shared/eventa/natsume-ask'

/**
 * Takes the questions of the ask socket into the normal chat of this window.
 *
 * A question is a turn that the user sent, so the reply is spoken and shown like the reply of a typed message.
 * Only the question text reaches the chat. A follow-up goes to the conversation of the earlier answer, also when the
 * user has opened another one.
 */
export function initializeNatsumeAsk(options: {
  context: ReturnType<typeof getElectronEventaContext>
  chat: Pick<ReturnType<typeof useChatStore>, 'send' | 'cancelTurn' | 'chatReadyFor'>
  session: Pick<ReturnType<typeof useChatSessionStore>, 'activeSessionId' | 'sessionMetas' | 'loadSession'>
}): () => void {
  const { context, chat, session } = options

  const stopPrepare = defineInvokeHandler(context, electronNatsumeAskPrepare, async ({ sessionId: requested }): Promise<NatsumeAskPreparation> => {
    const sessionId = requested ?? session.activeSessionId
    if (!sessionId || !await session.loadSession(sessionId))
      return { ok: false, code: requested ? 'no-session' : 'not-ready' }
    if (session.sessionMetas[sessionId]?.archivedAt !== undefined)
      return { ok: false, code: 'archived' }
    if (!chat.chatReadyFor(sessionId))
      return { ok: false, code: 'no-chat' }
    return { ok: true, sessionId }
  })

  const stopRun = defineInvokeHandler(context, electronNatsumeAskRun, async ({ requestId, sessionId, text }, invokeOptions): Promise<NatsumeAskResult> => {
    const signal = invokeOptions?.abortController?.signal ?? new AbortController().signal
    if (signal.aborted)
      return { ok: false, code: 'cancelled' }
    const cancel = () => {
      void chat.cancelTurn({ sessionId, turnId: requestId }).catch((error) => {
        console.warn('[natsume] Failed to cancel a question:', errorMessageFrom(error))
      })
    }
    signal.addEventListener('abort', cancel, { once: true })
    try {
      const { messages } = await chat.send({ sessionId, messageId: requestId, text })
      if (signal.aborted)
        return { ok: false, code: 'cancelled' }
      // The slice can hold a later turn of the same conversation, so read the reply that follows this question.
      const asked = messages.findIndex(message => message.id === requestId)
      const assistant = messages.slice(asked + 1).find(message => message.role === 'assistant')
      const reply = assistant ? extractMessageText(assistant).trim() : ''
      return reply ? { ok: true, text: reply } : { ok: false, code: 'empty' }
    }
    catch (error) {
      if (signal.aborted)
        return { ok: false, code: 'cancelled' }
      console.warn('[natsume] A question failed:', errorMessageFrom(error))
      return { ok: false, code: 'failed' }
    }
    finally {
      signal.removeEventListener('abort', cancel)
    }
  })

  return () => {
    stopPrepare()
    stopRun()
  }
}
