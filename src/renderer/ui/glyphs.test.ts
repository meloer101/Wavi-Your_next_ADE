import { describe, expect, it } from 'vitest'
import { GLYPHS, glyphPaths, type GlyphName } from './glyphs'

const names = Object.keys(GLYPHS) as GlyphName[]

describe('glyphs', () => {
  // ui/icons.tsx and the iPhone's assets draw the paths only: an element of another kind would be lost silently.
  it.each(names)('%s is a 256-unit SVG made of paths only', (name) => {
    const svg = GLYPHS[name]
    expect(svg).toContain('viewBox="0 0 256 256"')
    const elements = Array.from(svg.matchAll(/<([a-z]+)/gi), (match) => match[1])
    expect(elements.filter((element) => element !== 'svg' && element !== 'path')).toEqual([])
    expect(glyphPaths(name)).toHaveLength(elements.length - 1)
    expect(glyphPaths(name).length).toBeGreaterThan(0)
  })
})
