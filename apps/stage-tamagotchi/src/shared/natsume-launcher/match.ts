/**
 * Name matching of the launcher. It ports the ranking of the Hammerspoon launcher, so that the same query
 * gives the same order in both.
 */
export interface Match {
  /** 5 exact name, 4 prefix, 3 word start, 2 substring, 1 scattered characters. */
  tier: number
  /** Orders two scattered matches. It is 0 in the other tiers. */
  bonus: number
  /** Indexes of the matched characters. They are absent when the name is a full or prefix match. */
  positions?: number[]
}

const CJK = /[\u3400-\u9FFF\uF900-\uFAFF]/
// White space, punctuation, the full-width parentheses, and the middle dot.
const SEPARATOR = /[\s\-_.()\uFF08\uFF09\u00B7/:]/

function wordStarts(name: string): number[] {
  const out = [0]
  for (let i = 1; i < name.length; i++) {
    const previous = name[i - 1]
    const current = name[i]
    const afterSeparator = SEPARATOR.test(previous) && !/\s/.test(current)
    const camelCase = /[a-z]/.test(previous) && /[A-Z]/.test(current)
    const scriptChange = CJK.test(current) !== CJK.test(previous) && !/\s/.test(current)
    const firstDigit = /\d/.test(current) && !/\d/.test(previous)
    if (afterSeparator || camelCase || scriptChange || firstDigit)
      out.push(i)
  }
  return out
}

/** Lower case, with one space between words. Every query goes through this before it matches. */
export function normalizeQuery(query: string): string {
  return query.trim().toLowerCase().replace(/\s+/g, ' ')
}

/**
 * Matches `name` against a normalized query.
 *
 * @example
 * matchName('Visual Studio Code', 'stu')
 * // => { tier: 3, bonus: 0, positions: [7, 8, 9] }
 */
export function matchName(name: string, query: string): Match | null {
  const lower = name.toLowerCase()
  // Lower case can change the length of a few characters. Positions would then mark the wrong characters.
  const mapped = lower.length === name.length
  const run = (start: number) => mapped ? Array.from({ length: query.length }, (_, k) => start + k) : undefined

  if (lower.startsWith(query))
    return { tier: 4, bonus: 0 }

  const starts = wordStarts(name)
  const wordStart = starts.find(i => lower.startsWith(query, i))
  if (wordStart !== undefined)
    return { tier: 3, bonus: 0, positions: run(wordStart) }

  const at = lower.indexOf(query)
  if (at >= 0)
    return { tier: 2, bonus: 0, positions: run(at) }

  // Scattered: each character looks forward, and a word start wins over a nearer character.
  const isStart = new Set(starts)
  const positions: number[] = []
  let from = 0
  for (const character of query) {
    if (character === ' ')
      continue
    let near = -1
    let best = -1
    for (let i = from; i < lower.length; i++) {
      if (lower[i] !== character)
        continue
      if (near < 0)
        near = i
      if (isStart.has(i)) {
        best = i
        break
      }
    }
    const found = best >= 0 ? best : near
    if (found < 0)
      return null
    positions.push(found)
    from = found + 1
  }

  let bonus = 0
  positions.forEach((position, k) => {
    if (isStart.has(position))
      bonus += 10
    if (k > 0)
      bonus -= Math.min(position - positions[k - 1] - 1, 10)
  })
  return { tier: 1, bonus, positions: mapped ? positions : undefined }
}
