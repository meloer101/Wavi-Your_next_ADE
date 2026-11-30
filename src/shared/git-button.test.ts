import { describe, expect, it } from 'vitest'
import { gitButton, gitStepOf, type GitButtonInput, type GitButtonState, type GitStepId } from './git-button'
import { setLang } from './i18n'
import type { ShipPreflight } from './ship'
import { CHAIN_TEXT } from './ship-chain'

type Ok = Extract<ShipPreflight, { ok: true }>

function ok(patch: Partial<Ok> = {}): Ok {
  return {
    ok: true,
    branch: 'feat/x',
    base: 'main',
    remote: 'origin',
    baseProtected: false,
    suggested: 'pr',
    uncommitted: 0,
    ahead: 2,
    merged: false,
    baseAheadOfUpstream: 0,
    baseBehindUpstream: 0,
    baseUnpushed: 0,
    baseRemote: 'origin',
    openPr: null,
    mergeMethods: null,
    head: 'c0ffee',
    gh: 'ready',
    remoteOnGitHub: true,
    operation: null,
    behindBase: 0,
    baseConflicts: null,
    pushed: false,
    upstream: null,
    ...patch
  }
}

const local = (uncommitted = 0, patch: Partial<GitButtonInput['local']> = {}): GitButtonInput['local'] => ({
  branch: 'feat/x',
  base: 'main',
  ahead: 2,
  uncommitted,
  trackedUncommitted: uncommitted,
  ...patch
})

function input(patch: Partial<GitButtonInput> = {}): GitButtonInput {
  return {
    preflight: ok(),
    remembered: null,
    local: local(),
    pr: null,
    prMerged: false,
    isMain: false,
    projectRoot: '/r',
    gh: null,
    agent: 'Claude',
    sessions: [],
    radarConflicts: null,
    ...patch
  }
}

const pr = (patch: Partial<NonNullable<GitButtonInput['pr']>> = {}): NonNullable<GitButtonInput['pr']> => ({
  number: 12,
  draft: false,
  unpushed: false,
  remoteAhead: false,
  details: true,
  conflicting: false,
  autoMerge: false,
  ...patch
})

const pushed = (ahead: number, behind: number, patch: Partial<Ok> = {}): Ok => ok({ pushed: true, upstream: { ahead, behind }, pullFrom: 'origin/feat/x', ...patch })

/** The button as `label` or `label ↑N`; null: no button. */
const shown = (state: GitButtonState): string | null => {
  const p = state.primary
  if (!p) return null
  return p.count ? `${p.label} ${p.count.way === 'up' ? '↑' : '↓'}${p.count.n}` : p.label
}
const blockerOf = (state: GitButtonState, id: GitStepId): string | null => gitStepOf(state, id)!.blocker
const rebase = (unresolved: string[]): Ok => ok({ operation: { kind: 'rebase', unresolved } })

describe('gitButton · primary, first match (B1–B12)', () => {
  it('B1: uncommitted changes → 提交, without a number', () => {
    const state = gitButton(input({ local: local(3), preflight: pushed(2, 1, { uncommitted: 3 }) }))
    expect(shown(state)).toBe('提交')
    expect(state.primary!.hint).toBe('提交 3 个文件')
  })

  it('B1: nothing ticked leaves the next step', () => {
    expect(shown(gitButton(input({ local: local(3), ticked: 0 })))).toBe('创建 PR')
  })

  it('B2: the remote branch has commits → 拉取 ↓N', () => {
    expect(shown(gitButton(input({ preflight: pushed(0, 2) })))).toBe('拉取 ↓2')
    // After a rejected push the branch is ahead too: still 拉取 until a pull finds it diverged.
    expect(shown(gitButton(input({ preflight: pushed(1, 2) })))).toBe('拉取 ↓2')
  })

  it('B3: unpushed commits on a pushed branch → 推送 ↑N', () => {
    const state = gitButton(input({ preflight: pushed(3, 0) }))
    expect(shown(state)).toBe('推送 ↑3')
    expect(state.primary!.hint).toBe('推送 3 个提交到 origin/feat/x')
  })

  it('B4 / B5: the repository’s last exit, else the preflight’s suggestion', () => {
    expect(shown(gitButton(input()))).toBe('创建 PR')
    expect(shown(gitButton(input({ remembered: 'main' })))).toBe('合并到 main')
    expect(shown(gitButton(input({ preflight: ok({ suggested: 'main' }) })))).toBe('合并到 main')
    expect(shown(gitButton(input({ preflight: ok({ remote: null }), remembered: 'pr' })))).toBe('合并到 main')
    expect(shown(gitButton(input({ preflight: ok({ remoteOnGitHub: false }), remembered: 'pr' })))).toBe('合并到 main')
  })

  it('B6: an open PR in step with the branch → 合并 PR #N, unless GitHub merges it by itself', () => {
    const preflight = pushed(0, 0, { openPr: 12 })
    expect(shown(gitButton(input({ preflight, pr: pr() })))).toBe('合并 PR #12')
    expect(shown(gitButton(input({ preflight, pr: pr({ autoMerge: true }) })))).toBe('打开 PR #12')
  })

  it('B7: a local merge → 推送 <base> ↑N, then 拉取 <base> ↓N when the upstream moved', () => {
    const landed = ok({ merged: true, ahead: 2, baseUnpushed: 1 })
    const state = gitButton(input({ preflight: landed }))
    expect(shown(state)).toBe('推送 main ↑1')
    // The 推送 row of the menu is the base's while that is the next step.
    expect(state.menu[0]!.map((s) => s.id)).toEqual(['commit', 'pull-base', 'push-base'])
    expect(blockerOf(state, 'archive')).toBe(CHAIN_TEXT.pushBaseFirst('main'))
    expect(shown(gitButton(input({ preflight: ok({ merged: true, baseUnpushed: 1, baseBehindUpstream: 2 }) })))).toBe('拉取 main ↓2')
  })

  it('B8: all merged → 归档, not while a session runs', () => {
    expect(shown(gitButton(input({ preflight: ok({ merged: true }) })))).toBe('归档')
    expect(shown(gitButton(input({ preflight: pushed(0, 0), prMerged: true })))).toBe('归档')
    expect(shown(gitButton(input({ preflight: ok({ merged: true }), sessions: [{ status: 'running' }] })))).toBeNull()
  })

  it('B9: a stopped rebase → 让 <agent> 解决冲突, with the alert lead and the group on top of the menu', () => {
    const state = gitButton(input({ preflight: rebase(['a.ts', 'b.ts']), local: local(2) }))
    expect(shown(state)).toBe('让 Claude 解决冲突')
    expect(state.primary!.alert).toBe(true)
    expect(state.primary!.hint).toBe('rebase 停在 2 个文件的冲突上，把解决的说明放进 Claude 的输入行')
    expect(state.menu[0]!.map((s) => s.label)).toEqual(['让 Claude 解决冲突', '继续', '中止 rebase'])
    expect(state.menu.slice(1).flat().every((s) => s.blocker !== null)).toBe(true)
  })

  it('B9: a pull that found the branch diverged → 让 <agent> 合并远程改动, until the branch moves', () => {
    const preflight = pushed(1, 2)
    const state = gitButton(input({ preflight, divergedAt: 'c0ffee' }))
    expect(shown(state)).toBe('让 Claude 合并远程改动')
    expect(state.primary!.alert).toBe(true)
    expect(blockerOf(state, 'pull')).toBe(CHAIN_TEXT.diverged)
    expect(shown(gitButton(input({ preflight, divergedAt: 'beef' })))).toBe('拉取 ↓2')
  })

  it('B10: every conflict resolved → 继续', () => {
    expect(shown(gitButton(input({ preflight: rebase([]) })))).toBe('继续')
  })

  it('B12: nothing of its own and no PR → no button', () => {
    expect(shown(gitButton(input({ preflight: ok({ ahead: 0 }), local: local(0, { ahead: 0 }) })))).toBeNull()
  })

  it('the main checkout on its base uses the same table without the exits and 归档', () => {
    const at = (uncommitted: number, patch: Partial<Ok>): GitButtonState =>
      gitButton(input({ isMain: true, local: local(uncommitted, { branch: 'main' }), preflight: ok({ onBase: true, ahead: 0, ...patch }) }))
    expect(shown(at(1, {}))).toBe('提交')
    expect(shown(at(0, { baseUnpushed: 2 }))).toBe('推送 main ↑2')
    expect(shown(at(0, { baseBehindUpstream: 3 }))).toBe('拉取 main ↓3')
    expect(shown(at(0, {}))).toBeNull()
  })

  it('says both B9 labels in English too', () => {
    setLang('en')
    try {
      expect(shown(gitButton(input({ preflight: rebase(['a']) })))).toBe('Have Claude resolve')
      expect(shown(gitButton(input({ preflight: pushed(1, 2), divergedAt: 'c0ffee' })))).toBe('Have Claude merge remote')
    } finally {
      setLang('zh')
    }
  })
})

describe('gitButton · menu blockers', () => {
  it('lists the eight items in the fixed order', () => {
    expect(gitButton(input()).menu.map((g) => g.map((s) => s.id))).toEqual([['commit', 'pull', 'push'], ['update', 'merge', 'pr', 'merge-pr'], ['archive']])
    expect(gitButton(input({ preflight: pushed(0, 0), pr: pr() })).menu[1]!.map((s) => s.id)).toEqual(['update', 'merge', 'open-pr', 'merge-pr'])
  })

  it.each<[GitStepId, Partial<GitButtonInput>, string]>([
    ['commit', {}, CHAIN_TEXT.nothingToCommit],
    ['commit', { local: local(2), ticked: 0 }, CHAIN_TEXT.noTicked],
    ['pull', {}, CHAIN_TEXT.neverPushed],
    ['pull', { preflight: pushed(1, 0) }, CHAIN_TEXT.remoteHasNothing],
    ['push', { preflight: ok({ remote: null }) }, CHAIN_TEXT.noRemotePush],
    ['push', { preflight: pushed(0, 0) }, CHAIN_TEXT.nothingToPush],
    ['push', { preflight: pushed(1, 2) }, CHAIN_TEXT.remoteAhead],
    ['update', {}, CHAIN_TEXT.baseHasNothing('main')],
    ['update', { local: local(1), preflight: ok({ behindBase: 4 }) }, CHAIN_TEXT.commitFirst],
    ['merge', { preflight: ok({ ahead: 0 }) }, CHAIN_TEXT.nothingToMerge],
    ['merge', { preflight: ok({ baseConflicts: ['a'] }) }, CHAIN_TEXT.baseConflicts('main', 1)],
    ['pr', { preflight: ok({ gh: 'signed-out' }) }, CHAIN_TEXT.ghSignedOut],
    ['pr', { preflight: ok({ ahead: 0 }) }, CHAIN_TEXT.nothingNewer('main')],
    ['merge-pr', {}, CHAIN_TEXT.noPr],
    ['merge-pr', { pr: pr({ draft: true }) }, CHAIN_TEXT.draftPr],
    ['merge-pr', { pr: pr({ remoteAhead: true }) }, CHAIN_TEXT.prRemoteAhead],
    ['archive', {}, '还没有合并'],
    ['merge', { preflight: null }, CHAIN_TEXT.checking]
  ])('%s says why it cannot run', (id, patch, reason) => {
    expect(blockerOf(gitButton(input(patch)), id)).toBe(reason)
  })

  it('counts on the rows that can run', () => {
    const state = gitButton(input({ preflight: ok({ behindBase: 4, ahead: 2 }), local: local(1, {}), ticked: 1 }))
    expect(gitStepOf(state, 'push')!.count).toEqual({ way: 'up', n: 2 })
    expect(gitStepOf(gitButton(input({ preflight: ok({ behindBase: 4 }) })), 'update')!.count).toEqual({ way: 'down', n: 4 })
    expect(gitStepOf(state, 'pull')!.count).toBeNull()
  })

  it('holds 继续 while files are unresolved, and 让 … 解决冲突 without an agent', () => {
    const state = gitButton(input({ preflight: rebase(['a']), agent: null }))
    expect(blockerOf(state, 'continue')).toBe(CHAIN_TEXT.operationConflicts('rebase', 1))
    expect(blockerOf(state, 'resolve')).toBe(CHAIN_TEXT.noAgent)
    expect(blockerOf(state, 'abort')).toBeNull()
  })
})
