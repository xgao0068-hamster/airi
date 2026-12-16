/** One line of the help screen. `fill` puts an example in the input. */
export interface HelpEntry {
  id: string
  /** What to type or press. It is not translated, apart from the words in it. */
  say: string
  fill?: string
}

/** The help screen, in the order: prefixes, things to type, keys. The text of each line is in i18n. */
export const helpEntries: HelpEntry[] = [
  { id: 'files', say: 'f ', fill: 'f ' },
  { id: 'processes', say: 'k ', fill: 'k ' },
  { id: 'clipboard', say: 'c ', fill: 'c ' },
  { id: 'downloads', say: 'dl ', fill: 'dl ' },
  { id: 'screenshots', say: 'ss ', fill: 'ss ' },
  { id: 'calendar', say: 'cal ', fill: 'cal ' },
  { id: 'osu', say: 'osu! ', fill: 'osu! ' },
  { id: 'voice', say: 'vc ', fill: 'vc ' },
  { id: 'tabs', say: 't ', fill: 't ' },
  { id: 'player', say: 'm ', fill: 'm ' },
  { id: 'color', say: 'color ', fill: 'color ' },
  { id: 'currency', say: '100 usd', fill: '100 usd' },
  { id: 'timer', say: '25m tea', fill: '25m tea' },
  { id: 'alarm', say: 'alarm 7:30', fill: 'alarm 7:30' },
  { id: 'awake', say: 'awake 2h', fill: 'awake 2h' },
  { id: 'timezone', say: 'Tokyo 3pm', fill: 'Tokyo 3pm' },
  { id: 'calculator', say: '2*(3+4)', fill: '2*(3+4)' },
  { id: 'ask', say: 'Return' },
  { id: 'move', say: 'Up Down, Control P N' },
  { id: 'reveal', say: 'Command Return' },
  { id: 'terminal', say: 'Option Return' },
  { id: 'copy', say: 'Command C' },
  { id: 'pickColor', say: 'Command R' },
  { id: 'remove', say: 'Command Delete' },
  { id: 'pick', say: 'Command 1-9' },
  { id: 'escape', say: 'Esc' },
  { id: 'help', say: '? / Command /' },
]
