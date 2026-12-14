// Pure appearance helpers shared by main (window chrome) and the renderer (theme resolution). One light and one dark
// palette in an opaque window (PRD v1.263); the theme is the user's pick or follows macOS (v1.267).
import type { ThemePreference } from './settings'

export type ResolvedTheme = 'dark' | 'light'

/** Window background per theme: the window's colour (`--glass-shell-color` in tokens.css), which the sidebar floats on. */
export const WINDOW_BACKGROUND: Record<ResolvedTheme, string> = {
  dark: '#1e1e1e',
  light: '#ffffff'
}

export function resolveTheme(preference: ThemePreference, systemPrefersDark: boolean): ResolvedTheme {
  if (preference !== 'system') return preference
  return systemPrefersDark ? 'dark' : 'light'
}
