// The exit this repository used last (合并 or 创建 PR), which the button offers first (PRD F16 B4 / B5), and the PR a
// worktree's 撤销 closed (v1.272).
import type { ShipExitKind } from '@shared/ship'

const key = (root: string): string => `wavi.ship-exit:${root}`

export function readRemembered(root: string): ShipExitKind | null {
  try {
    const raw = localStorage.getItem(key(root))
    return raw === 'main' || raw === 'pr' ? raw : null
  } catch {
    return null
  }
}

export function remember(root: string, kind: ShipExitKind | null): void {
  try {
    if (kind) localStorage.setItem(key(root), kind)
    else localStorage.removeItem(key(root))
  } catch {
    // Not remembered; the preflight's suggestion stands.
  }
}

const undoneKey = (worktree: string): string => `wavi.pr-undone:${worktree}`

export function readUndonePr(worktree: string): number | null {
  try {
    const number = Number(localStorage.getItem(undoneKey(worktree)))
    return Number.isInteger(number) && number > 0 ? number : null
  } catch {
    return null
  }
}

export function rememberUndonePr(worktree: string, number: number | null): void {
  try {
    if (number !== null) localStorage.setItem(undoneKey(worktree), String(number))
    else localStorage.removeItem(undoneKey(worktree))
  } catch {
    // Not remembered: a reload reads the closed PR as closed.
  }
}
