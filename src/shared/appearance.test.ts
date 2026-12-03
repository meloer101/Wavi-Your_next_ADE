import { describe, expect, it } from 'vitest'
import { resolveTheme } from './appearance'

describe('resolveTheme', () => {
  it('is the system appearance under 跟随系统', () => {
    expect(resolveTheme('system', true)).toBe('dark')
    expect(resolveTheme('system', false)).toBe('light')
  })

  it('keeps a picked theme whatever macOS shows', () => {
    expect(resolveTheme('dark', false)).toBe('dark')
    expect(resolveTheme('light', true)).toBe('light')
  })
})
