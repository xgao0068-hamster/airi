import { defineInvokeEventa } from '@moeru/eventa'
import { maxLength, minLength, object, pipe, string } from 'valibot'

const idSchema = pipe(string(), minLength(1), maxLength(128))

/** One final reply of a turn that the user sent. Main checks it again before it leaves the app. */
export const natsumeReplySchema = object({
  sessionId: idSchema,
  turnId: idSchema,
  text: pipe(string(), maxLength(200_000)),
})

export interface NatsumeReply {
  sessionId: string
  turnId: string
  text: string
}

export const electronNatsumeReplyBubble = defineInvokeEventa<void, NatsumeReply>('eventa:invoke:natsume:reply-bubble')
