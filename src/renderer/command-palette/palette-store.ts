// Module-level open/closed store for the palette, plus the global ⌘K shortcut. Lives outside React: the menu
// commands and the key listener open it without prop plumbing.
import { create } from 'zustand'
import { noteKeyCommand } from '../state/key-commands'
import { useWorkspace } from '../state/workspace'
import { everyWindow, keyDocument, windowOf } from '../app-shell/windows-runtime'
import { isPaletteShortcut } from './keys'

export const usePaletteOpen = create<{ open: boolean }>()(() => ({ open: false }))

/** The element that had focus when the palette opened (xterm's textarea, the composer, ...). */
let restoreTo: HTMLElement | null = null

export function isCommandPaletteOpen(): boolean {
  return usePaletteOpen.getState().open
}

function openCommandPalette(): void {
  if (isCommandPaletteOpen()) return
  // The palette opens in the window with the keyboard (F20 · 多窗口).
  const doc = keyDocument()
  const active = doc.activeElement
  restoreTo = active && active !== doc.body && 'focus' in active ? (active as HTMLElement) : null
  usePaletteOpen.setState({ open: true })
}

/**
 * Closes the palette and puts focus back where it was. Focus moves on the next frame, not
 * synchronously: when ↵ closes the palette, the keypress/keyup that follow the keydown must
 * not land on the terminal (xterm would send a stray carriage return). `restoreFocus: false`
 * when the chosen entry moves the keyboard itself (a session's terminal).
 */
export function closeCommandPalette({ restoreFocus = true }: { restoreFocus?: boolean } = {}): void {
  if (!isCommandPaletteOpen()) return
  const target = restoreFocus ? restoreTo : null
  restoreTo = null
  usePaletteOpen.setState({ open: false })
  ;(windowOf(useWorkspace.getState().keyWindow) ?? window).requestAnimationFrame(() => {
    if (!isCommandPaletteOpen() && target?.isConnected) target.focus()
  })
}

export function toggleCommandPalette(): void {
  if (isCommandPaletteOpen()) closeCommandPalette()
  else openCommandPalette()
}

// Capture phase on window: wins over xterm and the composer, which stop key events in bubble phase.
const onKeyDown = (e: KeyboardEvent) => {
  if (!isPaletteShortcut(e)) return
  e.preventDefault()
  e.stopPropagation()
  noteKeyCommand('command-palette')
  toggleCommandPalette()
}
// In every window (F20 · 多窗口).
const uninstall = everyWindow((win) => {
  win.addEventListener('keydown', onKeyDown, true)
  return () => win.removeEventListener('keydown', onKeyDown, true)
})
if (import.meta.hot) import.meta.hot.dispose(uninstall)
