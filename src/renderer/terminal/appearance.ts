// Pure helpers that turn design tokens into xterm options.
import type { ITheme } from '@xterm/xterm'
import { isDarkColor, mixHex } from '@shared/color'
import type { TerminalAppearance } from './surface'

/** 13px JetBrains Mono at its natural line height, like a normal terminal (xterm's lineHeight multiplies it). */
export const DEFAULT_APPEARANCE: TerminalAppearance = {
  fontFamily: 'JetBrains Mono Variable',
  cjkFontFamily: 'PingFang SC',
  fontSize: 13,
  lineHeight: 1,
  ligatures: false
}

function quoteFamily(family: string): string {
  const trimmed = family.trim()
  // Already a stack or already quoted: leave it alone.
  return /["',]/.test(trimmed) ? trimmed : `"${trimmed}"`
}

/** `"<latin>", "<cjk>", monospace` — a CJK family is always present so CJK takes 2 cells. */
export function buildFontStack(appearance: Pick<TerminalAppearance, 'fontFamily' | 'cjkFontFamily'>): string {
  return [quoteFamily(appearance.fontFamily), quoteFamily(appearance.cjkFontFamily), 'monospace'].join(', ')
}

export { mixHex }

/** Builds the xterm theme from the `--term-*` variables. `read` returns a variable's resolved value. */
export function buildXtermTheme(read: (name: string) => string): ITheme {
  const bg = read('--term-bg')
  const fg = read('--term-fg')
  const dim = read('--term-dim')
  const red = read('--term-red')
  const green = read('--term-green')
  const yellow = read('--term-yellow')
  const blue = read('--term-blue')
  const violet = read('--term-violet')
  const cyan = read('--term-cyan')
  const selection = read('--term-selection')

  // ANSI black/white are the two neutrals; keep both legible against the background.
  const dark = isDarkColor(bg)
  const black = dark ? mixHex(bg, fg, 0.12) : fg
  const white = dark ? fg : mixHex(bg, fg, 0.12)

  return {
    background: bg,
    foreground: fg,
    cursor: fg,
    cursorAccent: bg,
    selectionBackground: selection,
    selectionInactiveBackground: selection,
    black,
    red,
    green,
    yellow,
    blue,
    magenta: violet,
    cyan,
    white,
    // Chroma stays low: bright variants share the hue, only the neutrals step.
    brightBlack: dim,
    brightRed: red,
    brightGreen: green,
    brightYellow: yellow,
    brightBlue: blue,
    brightMagenta: violet,
    brightCyan: cyan,
    brightWhite: dark ? mixHex(fg, '#ffffff', 0.4) : bg
  }
}

export function readThemeFromDocument(): ITheme {
  const style = getComputedStyle(document.documentElement)
  return buildXtermTheme((name) => style.getPropertyValue(name).trim())
}
