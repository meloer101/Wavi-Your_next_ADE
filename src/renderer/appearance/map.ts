// Pure mapping from AppearanceSettings to what the renderer needs: xterm options, CSS variables for the chat and <html>
// data attributes. No DOM access, so it is unit tested. Colours are not settings (PRD v1.263): they come from the theme (theme.ts).
import type { AppearanceSettings, ChatWidth } from '@shared/settings'
import type { TerminalAppearance } from '../terminal/surface'

export function toTerminalAppearance(a: AppearanceSettings): TerminalAppearance {
  return {
    fontFamily: a.latinFont,
    cjkFontFamily: a.cjkFont,
    fontSize: a.fontSize,
    lineHeight: a.lineHeight,
    ligatures: a.ligatures,
    screenReader: a.screenReader
  }
}

export interface AppearanceDom {
  /** Custom properties on <html>. */
  vars: Record<string, string>
  /** Attributes on <html>. */
  attrs: Record<string, string>
}

/** 对话宽度 (Figma 51): the chat column; `full` fills the card. Claude desktop's Narrow / Medium / Wide plus a full one. */
export const CHAT_COLUMN: Record<ChatWidth, string> = { narrow: '720px', medium: '960px', wide: '1280px', full: '100%' }

export function toAppearanceDom(a: AppearanceSettings): AppearanceDom {
  const chat = a.chat
  return {
    vars: {
      // 对话 (Figma 51D): GUI sessions read these (gui/Chat.module.css).
      '--chat-column': CHAT_COLUMN[chat.width],
      '--chat-weight': String(chat.fontWeight),
      '--chat-size': `${chat.fontSize}px`,
      // 14 / 22 today: the same leading at every size.
      '--chat-leading': `${Math.round(chat.fontSize * (22 / 14))}px`
    },
    // The window is opaque; tokens.css's colours for it hang off this attribute (public/boot.js sets it first).
    attrs: { 'data-material': 'solid' }
  }
}
