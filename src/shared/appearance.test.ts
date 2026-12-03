import { describe, expect, it } from 'vitest'
import { resolveTheme } from './appearance'

describe('resolveTheme', () => {
  it('is the system appearance', () => {
    expect(resolveTheme(true)).toBe('dark')
    expect(resolveTheme(false)).toBe('light')
  })
})
