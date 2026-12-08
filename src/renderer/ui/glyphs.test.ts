import { describe, expect, it } from 'vitest'
import { GLYPHS, glyphElements, type GlyphName } from './glyphs'

const names = Object.keys(GLYPHS) as GlyphName[]

describe('glyphs', () => {
  // ui/icons.tsx and the iPhone's assets draw these elements only: an element of another kind would be lost silently.
  it.each(names)('%s resolves to non-empty element data the drawer handles', (name) => {
    const elements = glyphElements(name)
    expect(elements.length).toBeGreaterThan(0)
    for (const { attrs } of elements) {
      expect(attrs).not.toHaveProperty('strokeWidth')
      expect(attrs).not.toHaveProperty('key')
    }
  })

  it('draws the 快速 on state solid and the off state as an outline', () => {
    expect(glyphElements('Zap').every(({ attrs }) => attrs.fill === 'currentColor')).toBe(true)
    expect(glyphElements('ZapOutline').some(({ attrs }) => attrs.fill === 'currentColor')).toBe(false)
  })
})
