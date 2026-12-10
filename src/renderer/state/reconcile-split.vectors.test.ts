// Inputs and outputs of workspace-model.ts `reconcileSplit` (the split kept in step with the session shown and the
// sessions listed, PRD F20) for the native app's Swift port to replay (PRD §6.21). `WAVI_WRITE_VECTORS=1 npx vitest
// run src/renderer/state/reconcile-split.vectors.test.ts` writes the file after a deliberate change. Replayed by
// mac/WaviPackage/Tests/WaviKitTests/SplitLayoutTests.swift.
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { pane, PICKER_PANE, type SplitNode } from '@shared/split-layout'
import type { Session, Worktree } from '@shared/types'
import { reconcileSplit, type WorkspaceData } from './workspace-model'

const FILE = join(__dirname, '../../../mac/WaviPackage/Tests/WaviKitTests/Vectors/reconcile-split.json')

const row = (...children: SplitNode[]): SplitNode => ({ type: 'split', dir: 'row', children, sizes: children.map(() => 1 / children.length) })
const column = (...children: SplitNode[]): SplitNode => ({ type: 'split', dir: 'column', children, sizes: children.map(() => 1 / children.length) })

const SPLITS: Array<SplitNode | null> = [
  null,
  row(pane('a'), pane('b')),
  row(pane('a'), column(pane('b'), pane('c'))),
  row(column(pane('a'), pane('c')), column(pane('b'), pane('d'))),
  row(pane('a'), pane(PICKER_PANE)),
  row(pane('a'), column(pane('b'), pane(PICKER_PANE)))
]
const ACTIVE = [null, 'a', 'b', 'c', 'd', 'e']
const LISTED = [
  ['a', 'b', 'c', 'd', 'e'],
  ['b', 'c', 'd', 'e'],
  ['a', 'c', 'd', 'e'],
  ['a', 'e'],
  ['e'],
  []
]

/** Every session in one worktree; `listed` ones in a live worktree, the rest archived. */
function data(split: SplitNode | null, active: string | null, listed: readonly string[]): WorkspaceData {
  const worktrees = [{ id: 'w-live' }, { id: 'w-gone', archived: { at: 0 } }] as unknown as Worktree[]
  const sessions = ['a', 'b', 'c', 'd', 'e'].map((id) => ({ id, worktreeId: listed.includes(id) ? 'w-live' : 'w-gone' })) as unknown as Session[]
  return { projects: [], worktrees, sessions, activeSessionId: active, split }
}

function compute() {
  const cases: unknown[] = []
  for (const split of SPLITS)
    for (const active of ACTIVE)
      for (const previous of ACTIVE)
        for (const listed of LISTED) {
          const out = reconcileSplit(data(split, active, listed), data(split, previous, LISTED[0]!))
          cases.push({ split, active, previous, listed, out: { split: out.split ?? null, active: out.activeSessionId } })
        }
  return { cases }
}

describe('reconcileSplit vectors', () => {
  it('mac/WaviPackage/Tests/WaviKitTests/Vectors/reconcile-split.json is what the TS computes', () => {
    const now = JSON.stringify(compute()) + '\n'
    if (process.env.WAVI_WRITE_VECTORS === '1') writeFileSync(FILE, now)
    expect(readFileSync(FILE, 'utf8')).toBe(now)
  })
})
