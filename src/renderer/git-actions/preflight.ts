// The ship preflight per worktree (PRD F16): the header's git button asks for it and keeps the answer here, so Git ·
// 变更, ⌘K and the commands read the same state. `generation` is bumped after a step changed the worktree's git state
// that the change list may not show, so the button asks again.
import { create } from 'zustand'
import type { PrTarget } from '@shared/pull-requests'
import type { ShipPreflight } from '@shared/ship'

interface PreflightStore {
  preflights: Record<string, ShipPreflight>
  generation: Record<string, number>
}

export const usePreflights = create<PreflightStore>()(() => ({ preflights: {}, generation: {} }))

export function acceptPreflight(worktree: string, preflight: ShipPreflight): void {
  usePreflights.setState((s) => ({ preflights: { ...s.preflights, [worktree]: preflight } }))
}

const asked = new Map<string, number>()

/** Asks main for the worktree's preflight and keeps it (an answer to an older question is dropped); a failed call is
 *  kept as a failed preflight. */
export async function loadPreflight(target: PrTarget): Promise<ShipPreflight> {
  const serial = (asked.get(target.worktree) ?? 0) + 1
  asked.set(target.worktree, serial)
  const preflight: ShipPreflight = await window.tr.ship
    .preflight(target)
    .catch((error: unknown) => ({ ok: false, message: error instanceof Error ? error.message : String(error) }))
  if (asked.get(target.worktree) === serial) acceptPreflight(target.worktree, preflight)
  return preflight
}

export function bumpPreflight(worktree: string): void {
  usePreflights.setState((s) => ({ generation: { ...s.generation, [worktree]: (s.generation[worktree] ?? 0) + 1 } }))
}
