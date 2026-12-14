// Window layout rules (phase 2b · B13, F17). Pure, so the breakpoints are unit-tested.
// Widths mirror tokens.css (--card-gap, --sidebar-inset, --main-min-width); the sidebar's and the panel's widths are the user's. Main's
// minimum counts inside the surface's padding (AppShell .surface), so the glass at the window's edge never squeezes it.

import { PANEL_WIDTH_MIN, SIDEBAR_WIDTH_MIN } from '@shared/workspace-file'

export const MAIN_MIN_WIDTH = 560
/** The glass between the right panel's card and main (= --card-gap). */
export const PANEL_INSET = 6
/** The glass between the cards' surface and the window's edges or the sidebar (= --card-gap). */
export const WINDOW_INSET = 6
/** How far the floating sidebar sits in from the window's left edge (= --sidebar-inset). */
export const SIDEBAR_INSET = 8

/** The width beside main that is not main or the panel: the surface's margins, and the sidebar's inset while it is shown. */
const surfaceGutters = (sidebarWidth: number): number => WINDOW_INSET * 2 + (sidebarWidth > 0 ? SIDEBAR_INSET : 0)

/** docked = a column beside main; overlay = floats over main's right edge, so main never drops below its minimum. */
export type PanelMode = 'docked' | 'overlay'

/** The sidebar's width as shown: the saved width, narrowed so main keeps its minimum (never below the sidebar's own). */
export function sidebarWidthFor(windowWidth: number, savedWidth: number): number {
  return Math.max(SIDEBAR_WIDTH_MIN, Math.min(savedWidth, windowWidth - SIDEBAR_INSET - WINDOW_INSET * 2 - MAIN_MIN_WIDTH))
}

/**
 * The right panel's width as shown: the saved width, narrowed so main keeps its minimum — never below the panel's own
 * minimum (then it floats, panelMode). `sidebarWidth` is 0 when the sidebar is hidden. The saved width stays as it is.
 */
export function panelWidthFor(windowWidth: number, sidebarWidth: number, savedWidth: number): number {
  return Math.max(PANEL_WIDTH_MIN, Math.min(savedWidth, windowWidth - sidebarWidth - surfaceGutters(sidebarWidth) - PANEL_INSET - MAIN_MIN_WIDTH))
}

/** `sidebarWidth` is 0 when the sidebar is hidden; `panelWidth` is the card's own width as shown (panelWidthFor). */
export function panelMode(windowWidth: number, sidebarWidth: number, panelWidth: number): PanelMode {
  const left = windowWidth - sidebarWidth - surfaceGutters(sidebarWidth) - panelWidth - PANEL_INSET
  return left >= MAIN_MIN_WIDTH ? 'docked' : 'overlay'
}

/**
 * Attributes on the shell's elements whose changes show, hide or move a card without resizing it: a drawer's phase and
 * mode, the hidden terminals behind the overview, the sidebar shown or hidden. The base layer re-cuts its holes on
 * them (ui/GlassBase, PRD v1.183).
 */
export const GLASS_WATCH: readonly string[] = ['data-phase', 'data-mode', 'data-hidden', 'data-sidebar']
