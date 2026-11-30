// The exit this repository used last (合并 or 创建 PR), which the button offers first (PRD F16 B4 / B5).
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

export function remember(root: string, kind: ShipExitKind): void {
  try {
    localStorage.setItem(key(root), kind)
  } catch {
    // Not remembered; the preflight's suggestion stands.
  }
}
