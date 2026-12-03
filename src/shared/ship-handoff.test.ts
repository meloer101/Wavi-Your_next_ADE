import { describe, expect, it } from 'vitest'
import { isWaviPrompt } from './ship-handoff'

describe('the Wavi mark', () => {
  it('tells a message Wavi submitted from the user’s own', () => {
    expect(isWaviPrompt('（Wavi 自动修复 第 1 次）')).toBe(true)
    expect(isWaviPrompt('(Wavi · fix CI)')).toBe(true)
    expect(isWaviPrompt('fix login')).toBe(false)
  })
})
