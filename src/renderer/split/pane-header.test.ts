// The header row's height lives in two places: the layout code (split/pane-header.ts) and the stylesheet (tokens.css).
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { PANE_HEADER_HEIGHT } from './pane-header'

describe('pane header height', () => {
  it('is the same number in split/pane-header.ts and in tokens.css (--pane-header-height)', () => {
    const css = readFileSync(join(__dirname, '../styles/tokens.css'), 'utf8')
    const match = /--pane-header-height:\s*(\d+(?:\.\d+)?)px\s*;/.exec(css)
    expect(match, '--pane-header-height is declared in px').not.toBeNull()
    expect(Number(match![1])).toBe(PANE_HEADER_HEIGHT)
  })
})
