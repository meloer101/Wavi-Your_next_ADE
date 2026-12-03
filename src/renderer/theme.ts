// <html data-theme> follows macOS (PRD v1.263: there is no theme setting). boot.js sets it for the first frame.
import { resolveTheme } from '@shared/appearance'

export function initTheme(): void {
  const query = window.matchMedia('(prefers-color-scheme: light)')
  const render = (): void => {
    document.documentElement.dataset.theme = resolveTheme(!query.matches)
  }
  // One listener for the window's lifetime.
  query.addEventListener('change', render)
  render()
}
