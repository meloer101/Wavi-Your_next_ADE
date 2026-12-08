// Pure parts of the session header's tab strip (PRD v1.294): which tab a step lands on, where a dragged tab drops.
import type { Session, SessionId } from '@shared/types'

/** The tabs of the worktree that `sessionId` lives in, in tab order (the order of `sessions`). */
export function tabsOf(sessions: readonly Session[], sessionId: SessionId | null): Session[] {
  const worktreeId = sessions.find((s) => s.id === sessionId)?.worktreeId
  return worktreeId === undefined ? [] : sessions.filter((s) => s.worktreeId === worktreeId)
}

/**
 * ⌃Tab / ⇧⌘] (`delta` 1) and ⌃⇧Tab / ⇧⌘[ (-1): the neighbouring tab, wrapping round. A tab another pane shows (`skip`)
 * is passed over, so the keys never move the keyboard to another pane. Null when there is no other tab to go to.
 */
export function stepTab(tabs: readonly SessionId[], current: SessionId, delta: 1 | -1, skip: ReadonlySet<SessionId> = new Set()): SessionId | null {
  const at = tabs.indexOf(current)
  if (at === -1) return null
  for (let step = 1; step < tabs.length; step++) {
    const id = tabs[(at + delta * step + tabs.length * step) % tabs.length]!
    if (!skip.has(id)) return id
  }
  return null
}

/**
 * Where a dragged tab would go: the index among `centers` (the other tabs' middles, left to right) of the first tab
 * whose middle is right of `x`, i.e. the tab it lands before; `centers.length` means after the last one.
 */
export function insertionAt(centers: readonly number[], x: number): number {
  const at = centers.findIndex((c) => x < c)
  return at === -1 ? centers.length : at
}
