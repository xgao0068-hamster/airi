import type { ClipboardEntry } from '../../../../shared/natsume-launcher/types'

import { array, fallback, object, optional, safeParse, string, unknown } from 'valibot'

// The history file of the Hammerspoon clipboard plugin. That plugin already skips password managers and
// concealed items, and it stays the only recorder. The launcher only reads the file.
const historySchema = array(object({
  id: unknown(),
  kind: string(),
  text: optional(string(), ''),
  files: fallback(optional(array(string()), []), []),
}))

const LIST_TEXT = 4000

/** Reads the history. Images are left out, and unreadable data gives an empty list. */
export function parseClipboardHistory(raw: string): (ClipboardEntry & { fullText: string })[] {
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
  return parsed.output
    .filter(item => item.kind !== 'image' && (item.text || item.files.length))
    .map(item => ({ id: String(item.id), text: item.text.slice(0, LIST_TEXT), fullText: item.text, files: item.files }))
}
