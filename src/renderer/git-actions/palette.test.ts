import { describe, expect, it } from 'vitest'
import type { GitButtonState, GitStep } from '@shared/git-button'
import { paletteGitActions } from './palette'

const step = (id: GitStep['id'], blocker: string | null = null, count: GitStep['count'] = null): GitStep => ({ id, label: id, blocker, count })

describe('paletteGitActions', () => {
  const state: GitButtonState = {
    primary: { ...step('push', null, { way: 'up', n: 2 }), hint: '', alert: false },
    menu: [[step('commit', 'nothing'), step('push', null, { way: 'up', n: 2 }), step('review')], [step('update', null, { way: 'down', n: 4 })]],
    idle: false,
    baseSteps: [],
    checking: false,
    base: 'main',
    openPr: null,
    done: false
  }

  it('lists the menu items that can run, the next step marked', () => {
    const rows = paletteGitActions(state, { ticked: 0, branch: 'feat/x', remote: 'origin', changed: 3 })
    expect(rows.map((r) => [r.command, r.detail, r.primary])).toEqual([
      ['push', 'feat/x → origin', true],
      ['review', '3 个文件', false],
      ['update', '↓4', false]
    ])
  })

  it('leads with the diverged step, which is not a menu row', () => {
    const diverged: GitButtonState = { ...state, primary: { ...step('merge-remote'), hint: '', alert: true } }
    expect(paletteGitActions(diverged, { ticked: 0, branch: 'b', remote: null, changed: 0 })[0]).toMatchObject({ command: 'merge-remote', primary: true })
  })
})
