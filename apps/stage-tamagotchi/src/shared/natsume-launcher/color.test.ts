import { describe, expect, it } from 'vitest'

import { addRecentColor, colorFormats, parseColor, pixelAt } from './color'

describe('launcher colors', () => {
  it.each([
    ['#9fb8a4', [159, 184, 164]],
    ['9fb', [153, 255, 187]],
    ['rgb(159, 184, 164)', [159, 184, 164]],
    ['159 184 164', [159, 184, 164]],
  ])('reads %s', (text, rgb) => {
    expect(parseColor(text)).toEqual(rgb)
  })

  it.each(['', '#12', '300 0 0', 'green'])('reads no color from "%s"', (text) => {
    expect(parseColor(text)).toBeNull()
  })

  it('writes one color in four ways', () => {
    expect(colorFormats([255, 0, 0]).map(format => format.value)).toEqual(['#FF0000', 'rgb(255 0 0)', 'oklch(0.63 0.258 29)', 'Color(hex: 0xFF0000)'])
  })

  it('keeps each recent color once, and 20 at most', () => {
    const list = Array.from({ length: 20 }, (_, i) => ({ hex: `#0000${i + 10}`, at: i }))

    expect(addRecentColor(list, '#000010', 100).map(color => color.hex).slice(0, 2)).toEqual(['#000010', '#000011'])
    expect(addRecentColor(list, '#FFFFFF', 100)).toHaveLength(20)
  })

  it('maps the pointer to a pixel of a picture with a higher density', () => {
    const view = { width: 100, height: 50 }
    const picture = { width: 200, height: 100 }

    expect(pixelAt({ x: 10, y: 5 }, view, picture, { x: 1, y: -1 })).toEqual({ x: 21, y: 9 })
    expect(pixelAt({ x: 100, y: 0 }, view, picture, { x: 0, y: -1 })).toEqual({ x: 199, y: 0 })
  })
})
