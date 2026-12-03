// Pure appearance helpers shared by main (window chrome) and the renderer (theme resolution). There is one appearance
// (PRD v1.263): the theme follows macOS and the window is opaque.

export type ResolvedTheme = 'dark' | 'light'

/** Window background per theme; must equal `--bg-app` in tokens.css so there is no flash. */
export const WINDOW_BACKGROUND: Record<ResolvedTheme, string> = {
  dark: '#0d0d10',
  light: '#ffffff'
}

export function resolveTheme(systemPrefersDark: boolean): ResolvedTheme {
  return systemPrefersDark ? 'dark' : 'light'
}
