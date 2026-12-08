import { describe, expect, it } from 'vitest'
import type { Session } from '@shared/types'
import { insertionAt, stepTab, tabsOf } from './tabs-model'

const s = (id: string, worktreeId: string): Session => ({ id, worktreeId, kind: 'claude', title: id, status: 'idle', startedAt: 0, lastActivityAt: 0 })

describe('tabsOf', () => {
  it('lists the sessions of the worktree, in the order of the list', () => {
    const sessions = [s('a', 'w1'), s('b', 'w2'), s('c', 'w1')]
    expect(tabsOf(sessions, 'c').map((x) => x.id)).toEqual(['a', 'c'])
    expect(tabsOf(sessions, 'gone')).toEqual([])
    expect(tabsOf(sessions, null)).toEqual([])
  })
})

describe('stepTab', () => {
  const tabs = ['a', 'b', 'c']
  it('goes to the next or previous tab and wraps', () => {
    expect(stepTab(tabs, 'a', 1)).toBe('b')
    expect(stepTab(tabs, 'c', 1)).toBe('a')
    expect(stepTab(tabs, 'a', -1)).toBe('c')
    expect(stepTab(tabs, 'b', -1)).toBe('a')
  })
  it('passes over tabs another pane shows, and has nowhere to go with one tab', () => {
    expect(stepTab(tabs, 'a', 1, new Set(['b']))).toBe('c')
    expect(stepTab(tabs, 'a', -1, new Set(['c']))).toBe('b')
    expect(stepTab(tabs, 'a', 1, new Set(['b', 'c']))).toBeNull()
    expect(stepTab(['a'], 'a', 1)).toBeNull()
    expect(stepTab(tabs, 'gone', 1)).toBeNull()
  })
})

describe('insertionAt', () => {
  it('lands before the first tab whose middle is to the right of the pointer', () => {
    expect(insertionAt([50, 150, 250], 10)).toBe(0)
    expect(insertionAt([50, 150, 250], 100)).toBe(1)
    expect(insertionAt([50, 150, 250], 300)).toBe(3)
    expect(insertionAt([], 5)).toBe(0)
  })
})
