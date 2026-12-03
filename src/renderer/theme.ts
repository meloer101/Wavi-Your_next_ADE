// Theme preference → <html data-theme>. The source of truth is AppSettings.appearance.theme (shared by
// every window through window.tr.settings); localStorage only mirrors it so the next launch can set
// data-theme synchronously, before the first paint and before the async settings read returns.
import { resolveTheme } from '@shared/appearance'
import type { ThemePreference } from '@shared/settings'

/** public/boot.js reads the same key. */
const BOOT_KEY = 'tr.theme.boot'

function isPreference(value: unknown): value is ThemePreference {
  return value === 'dark' || value === 'light' || value === 'system'
}

/** Sets the theme synchronously from the boot mirror, then follows settings (and their changes) and, on 'system', macOS. */
export function initTheme(): void {
  const query = window.matchMedia('(prefers-color-scheme: light)')
  let current: ThemePreference = 'system'
  const render = (): void => {
    document.documentElement.dataset.theme = resolveTheme(current, !query.matches)
  }
  const set = (preference: ThemePreference): void => {
    current = preference
    render()
    try {
      localStorage.setItem(BOOT_KEY, preference)
    } catch {
      // Storage unavailable: first paint may use the system theme for one frame.
    }
  }

  try {
    const boot = localStorage.getItem(BOOT_KEY)
    if (isPreference(boot)) current = boot
  } catch {
    // Fall through to the default.
  }
  // One listener for the window's lifetime.
  query.addEventListener('change', render)
  render()

  // A change that lands while the first read is in flight is newer than that read: the read then changes nothing.
  let changed = false
  window.tr.settings.onChange((settings) => {
    changed = true
    set(settings.appearance.theme)
  })
  void window.tr.settings
    .get()
    .then((settings) => {
      if (!changed) set(settings.appearance.theme)
    })
    .catch(() => {})
}
