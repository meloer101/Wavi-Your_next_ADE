// Pure appearance helpers shared by main (window chrome) and the renderer (theme resolution). One light and one dark
// palette in an opaque window (PRD v1.263); the theme is the user's pick or follows macOS (v1.266).
import type { ThemePreference } from './settings'

export type ResolvedTheme = 'dark' | 'light'

/** Window background per theme: the shell colour (`--glass-shell-color` in tokens.css), so the first frame matches the sidebar. */
export const WINDOW_BACKGROUND: Record<ResolvedTheme, string> = {
  dark: '#070708',
  light: '#f4f4f5'
}

export function resolveTheme(preference: ThemePreference, systemPrefersDark: boolean): ResolvedTheme {
  if (preference !== 'system') return preference
  return systemPrefersDark ? 'dark' : 'light'
}
