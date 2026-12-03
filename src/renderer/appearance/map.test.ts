import { describe, expect, it } from 'vitest'
import { DEFAULT_SETTINGS, type AppearanceSettings } from '@shared/settings'
import { toAppearanceDom, toTerminalAppearance } from './map'

const base: AppearanceSettings = DEFAULT_SETTINGS.appearance

describe('toTerminalAppearance', () => {
  it('maps font settings one to one', () => {
    expect(toTerminalAppearance({ ...base, latinFont: 'Fira Code', cjkFont: 'Hiragino Sans GB', fontSize: 16, lineHeight: 1.4, ligatures: true })).toEqual({
      fontFamily: 'Fira Code',
      cjkFontFamily: 'Hiragino Sans GB',
      fontSize: 16,
      lineHeight: 1.4,
      ligatures: true,
      screenReader: false
    })
    expect(toTerminalAppearance({ ...base, screenReader: true }).screenReader).toBe(true)
  })
})

describe('toAppearanceDom', () => {
  it('sets the chat column, weight, size and leading', () => {
    const vars = toAppearanceDom({ ...base, chat: { width: 'medium', fontWeight: 500, fontSize: 16 } }).vars
    expect(vars).toEqual({ '--chat-column': '960px', '--chat-weight': '500', '--chat-size': '16px', '--chat-leading': '25px' })
  })

  it('reads as 720 wide at 14 / 22, weight 400 by default', () => {
    expect(toAppearanceDom(base).vars).toEqual({ '--chat-column': '720px', '--chat-weight': '400', '--chat-size': '14px', '--chat-leading': '22px' })
  })

  it('names the opaque window on <html>', () => {
    expect(toAppearanceDom(base).attrs).toEqual({ 'data-material': 'solid' })
  })
})
