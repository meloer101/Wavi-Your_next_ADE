// Main-side appearance effects (PRD §4 F7, v1.263 / v1.266): every window is opaque, filled with the theme's background.
// The theme setting is nativeTheme's source, so a picked theme wins over macOS (here and in every renderer's
// prefers-color-scheme) and 'system' follows it live.
import { nativeTheme } from 'electron'
import { resolveTheme, WINDOW_BACKGROUND } from '@shared/appearance'
import { allAppWindows } from './app-windows'
import { getSettings, onSettingsChange } from './settings'

/** What a window is filled with before (and behind) its page. shouldUseDarkColors already reflects themeSource. */
export const windowBackground = (): string => WINDOW_BACKGROUND[resolveTheme('system', nativeTheme.shouldUseDarkColors)]

export function registerAppearanceEffects(): void {
  // New windows take the colour from their options (windows.ts); a change of theme repaints the ones that exist.
  nativeTheme.on('updated', () => {
    for (const win of allAppWindows()) if (!win.isDestroyed()) win.setBackgroundColor(windowBackground())
  })
  nativeTheme.themeSource = getSettings().appearance.theme
  onSettingsChange((settings) => {
    nativeTheme.themeSource = settings.appearance.theme
  })
}
