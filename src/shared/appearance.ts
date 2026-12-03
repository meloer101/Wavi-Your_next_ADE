// Pure appearance helpers shared by main (window chrome) and the renderer (theme resolution). There is one appearance
// (PRD v1.263): the theme follows macOS and the window is opaque.

export type ResolvedTheme = 'dark' | 'light'

/** Window background per theme: the shell colour (`--glass-shell-color` in tokens.css), so the first frame matches the sidebar. */
export const WINDOW_BACKGROUND: Record<ResolvedTheme, string> = {
  dark: '#070708',
  light: '#f4f4f5'
}

export function resolveTheme(systemPrefersDark: boolean): ResolvedTheme {
  return systemPrefersDark ? 'dark' : 'light'
}
