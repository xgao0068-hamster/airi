import type { InferOutput } from 'valibot'

import { defineInvokeEventa } from '@moeru/eventa'
import { literal, maxLength, minLength, optional, pipe, strictObject, string, variant } from 'valibot'

/** A question is one spoken sentence or a short typed line, so a longer one is a mistake. */
export const maxQuestionCharacters = 4000

const idSchema = pipe(string(), minLength(1), maxLength(128))
const questionSchema = pipe(string(), minLength(1), maxLength(maxQuestionCharacters))

/** One line that a local client sends to the ask socket. Unknown types and fields are refused. */
export const natsumeAskMessageSchema = variant('type', [
  strictObject({
    v: literal(1),
    type: literal('ask'),
    id: idSchema,
    /** The conversation of an earlier answer. Without it, the question goes to the active conversation. */
    session: optional(idSchema),
    text: questionSchema,
  }),
  strictObject({
    v: literal(1),
    type: literal('cancel'),
    id: idSchema,
  }),
])

export type NatsumeAskMessage = InferOutput<typeof natsumeAskMessageSchema>

/** Why the app did not take a question. The client maps each code to a message for the user. */
export type NatsumeAskRefusal = 'not-ready' | 'no-chat' | 'no-session' | 'archived'

export type NatsumeAskPreparation
  = | { ok: true, sessionId: string }
    | { ok: false, code: NatsumeAskRefusal }

export type NatsumeAskResult
  = | { ok: true, text: string }
    | { ok: false, code: 'failed' | 'empty' | 'cancelled' }

export interface NatsumeAskPrepareRequest {
  sessionId?: string
}

export interface NatsumeAskRunRequest {
  requestId: string
  sessionId: string
  text: string
}

/** Main asks the stage window which conversation takes a question, before it confirms the question to the client. */
export const electronNatsumeAskPrepare = defineInvokeEventa<NatsumeAskPreparation, NatsumeAskPrepareRequest>('eventa:invoke:natsume:ask-prepare')

/** Main runs one question as a normal chat turn in the stage window. An abort of the invoke cancels the turn. */
export const electronNatsumeAskRun = defineInvokeEventa<NatsumeAskResult, NatsumeAskRunRequest>('eventa:invoke:natsume:ask-run')
