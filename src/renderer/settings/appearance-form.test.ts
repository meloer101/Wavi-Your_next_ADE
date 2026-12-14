import { describe, expect, it } from 'vitest'
import { DEFAULT_SETTINGS } from '@shared/settings'
import { displayFamily, fontSizeOptions, previewCaption, formatLineHeight, lineHeightOptions } from './appearance-form'

describe('previewCaption', () => {
  it('matches the Figma caption', () => {
    expect(previewCaption(DEFAULT_SETTINGS.appearance)).toBe('JetBrains Mono 13 · PingFang SC · 1.00')
    expect(previewCaption({ ...DEFAULT_SETTINGS.appearance, lineHeight: 1.4 })).toBe('JetBrains Mono 13 · PingFang SC · 1.40')
  })
})

describe('displayFamily', () => {
  it('hides the Variable suffix only', () => {
    expect(displayFamily('JetBrains Mono Variable')).toBe('JetBrains Mono')
    expect(displayFamily('Variable Sans Pro')).toBe('Variable Sans Pro')
  })
})

describe('fontSizeOptions', () => {
  it('contains the current size exactly once, ascending', () => {
    expect(fontSizeOptions(13).filter((n) => n === 13)).toHaveLength(1)
    expect(fontSizeOptions(17)).toContain(17)
    expect(fontSizeOptions(17)).toEqual([...fontSizeOptions(17)].sort((a, b) => a - b))
  })
})

describe('行高 menu', () => {
  it('offers every 0.05 within the limits and keeps a value between two steps', () => {
    const steps = lineHeightOptions(1.2)
    expect([steps[0], steps[1], steps.at(-1), steps.length]).toEqual([1, 1.05, 2.2, 25])
    expect(lineHeightOptions(1.54).slice(10, 13)).toEqual([1.5, 1.54, 1.55])
    expect([1, 1.05, 1.2].map(formatLineHeight)).toEqual(['1.0', '1.05', '1.2'])
  })
})
