// Main-side appearance effects (PRD §4 F7, v1.263): every window is opaque, filled with the theme's background. The
// theme follows macOS, which is nativeTheme's own 'system' source, so nothing sets it.
import { nativeTheme } from 'electron'
import { resolveTheme, WINDOW_BACKGROUND } from '@shared/appearance'
import { allAppWindows } from './app-windows'

/** What a window is filled with before (and behind) its page. */
export const windowBackground = (): string => WINDOW_BACKGROUND[resolveTheme(nativeTheme.shouldUseDarkColors)]

export function registerAppearanceEffects(): void {
  // New windows take the colour from their options (windows.ts); the OS flipping repaints the ones that exist.
  nativeTheme.on('updated', () => {
    for (const win of allAppWindows()) if (!win.isDestroyed()) win.setBackgroundColor(windowBackground())
  })
}
