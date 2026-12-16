import type { ClipboardEntry } from '../../../../shared/natsume-launcher/types'

import { dirname, join } from 'node:path'

import { array, fallback, number, object, optional, safeParse, string, unknown } from 'valibot'

// The history file of the Hammerspoon clipboard plugin. That plugin already skips password managers and
// concealed items, and it stays the only recorder and writer. The launcher reads the file and its images,
// and it asks Hammerspoon for every change.
const historySchema = array(object({
  id: unknown(),
  kind: string(),
  text: optional(string(), ''),
  files: fallback(optional(array(string()), []), []),
  w: fallback(optional(number()), undefined),
  h: fallback(optional(number()), undefined),
}))

const LIST_TEXT = 4000
/** IDs name image files, so a path character is not allowed. */
const IMAGE_ID = /^[\w-]+$/

export type StoredClipboardEntry = ClipboardEntry & { fullText: string }

/** Reads the history. Unreadable data gives an empty list. */
export function parseClipboardHistory(raw: string): StoredClipboardEntry[] {
  let data: unknown
  try {
    data = JSON.parse(raw)
  }
  catch {
    return []
  }
  const parsed = safeParse(historySchema, data)
  if (!parsed.success)
    return []
  return parsed.output.flatMap((item): StoredClipboardEntry[] => {
    const id = String(item.id)
    if (item.kind === 'image')
      return IMAGE_ID.test(id) ? [{ id, kind: 'image', text: '', fullText: '', files: [], width: item.w, height: item.h }] : []
    if (!item.text && !item.files.length)
      return []
    return [{ id, kind: item.files.length ? 'file' : 'text', text: item.text.slice(0, LIST_TEXT), fullText: item.text, files: item.files }]
  })
}

/** The PNG file of an image entry, next to the history file. */
export function clipboardImagePath(historyPath: string, id: string): string {
  return join(dirname(historyPath), 'images', `${id}.png`)
}
