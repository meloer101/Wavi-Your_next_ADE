import { describe, expect, it } from 'vitest'
import type { GitChanges, GitFileChange } from '@shared/git-graph/log'
import { preflightKey, pruneUnticked, tickedPaths } from './changes-model'

const file = (path: string, extra: Partial<GitFileChange> = {}): GitFileChange => ({ path, status: 'M', added: 1, removed: 1, ...extra })

const changes = (patch: Partial<GitChanges> = {}): GitChanges => ({
  branch: 'work',
  base: 'main',
  baseRef: 'refs/heads/main',
  ahead: 2,
  behind: 0,
  uncommitted: [],
  untrackedOmitted: 0,
  committed: [],
  ...patch
})

describe('ticked files (合入链路 v2)', () => {
  const list = [file('a.ts'), file('b.ts'), file('vendor', { nested: true, added: null, removed: null })]

  it('every tickable row starts ticked; unticked paths stay out; a nested repository is never committed', () => {
    expect(tickedPaths(list, new Set())).toEqual(['a.ts', 'b.ts'])
    expect(tickedPaths(list, new Set(['b.ts']))).toEqual(['a.ts'])
  })

  it('forgets paths that left the list, and keeps the same set when nothing left', () => {
    const unticked = new Set(['a.ts', 'gone.ts'])
    expect([...pruneUnticked(unticked, list)]).toEqual(['a.ts'])
    const same = new Set(['a.ts'])
    expect(pruneUnticked(same, list)).toBe(same)
  })
})

describe('preflightKey', () => {
  const parts = { gh: 'ready', changes: changes(), pr: null, head: 'aaa', shipping: false }
  it('changes with the branch head, not only with the counts', () => {
    expect(preflightKey(parts)).toBe(preflightKey({ ...parts }))
    expect(preflightKey({ ...parts, head: 'bbb' })).not.toBe(preflightKey(parts))
    expect(preflightKey({ ...parts, changes: changes({ ahead: 3 }) })).not.toBe(preflightKey(parts))
    expect(preflightKey({ ...parts, shipping: true })).not.toBe(preflightKey(parts))
  })
})
