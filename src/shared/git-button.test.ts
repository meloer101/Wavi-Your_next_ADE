import { describe, expect, it } from 'vitest'
import { CLI_AGENTS } from './agents'
import { GIT_TEXT, gitButton, gitInputFrom, gitStepOf, reviewText, withApproval, withoutUndonePr, type GitButtonInput, type GitButtonState, type GitStepId } from './git-button'
import { setLang } from './i18n'
import type { PrStatus, PullRequestInfo } from './pull-requests'
import type { ShipPreflight } from './ship'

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

/** The button as `label` or `label ↑N`; `idle`: nothing to take up (a greyed 提交). */
const shown = (state: GitButtonState): string => {
  const p = state.primary
  if (p.id === 'commit' && p.blocker === GIT_TEXT.nothingToCommit) return 'idle'
  return p.count ? `${p.label} ${p.count.way === 'up' ? '↑' : '↓'}${p.count.n}` : p.label
}
const blockerOf = (state: GitButtonState, id: GitStepId): string | null => gitStepOf(state, id)!.blocker
const rebase = (unresolved: string[]): Ok => ok({ operation: { kind: 'rebase', unresolved } })

describe('gitButton · primary, first match (B1–B12)', () => {
  it('B1: uncommitted changes → 提交, without a number', () => {
    const state = gitButton(input({ local: local(3), preflight: pushed(2, 1, { uncommitted: 3 }) }))
    expect(shown(state)).toBe('提交')
    expect(state.primary.hint).toBe('提交 3 个文件')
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
    expect(state.primary.hint).toBe('推送 3 个提交到 origin/feat/x')
  })

  it('B4 / B5: the repository’s last exit, else the preflight’s suggestion', () => {
    expect(shown(gitButton(input()))).toBe('创建 PR')
    expect(shown(gitButton(input({ remembered: 'main' })))).toBe('合并到 main')
    expect(shown(gitButton(input({ preflight: ok({ suggested: 'main' }) })))).toBe('合并到 main')
    expect(shown(gitButton(input({ preflight: ok({ remote: null }), remembered: 'pr' })))).toBe('合并到 main')
    expect(shown(gitButton(input({ preflight: ok({ remoteOnGitHub: false }), remembered: 'pr' })))).toBe('合并到 main')
  })

  it('B6: an open PR in step with the branch → 合并 PR #N', () => {
    expect(shown(gitButton(input({ preflight: pushed(0, 0, { openPr: 12 }), pr: pr() })))).toBe('合并 PR #12')
  })

  it('is a greyed 提交 while GitHub merges the PR by itself; 打开 PR #N stays in the menu', () => {
    const state = gitButton(input({ preflight: pushed(0, 0, { openPr: 12 }), pr: pr({ autoMerge: true }) }))
    expect(state.primary).toMatchObject({ id: 'commit', label: '提交', blocker: GIT_TEXT.nothingToCommit })
    expect(gitStepOf(state, 'open-pr')).toMatchObject({ label: '打开 PR #12', blocker: null })
  })

  it('B4 / B5: takes the other exit while the preferred one cannot run', () => {
    for (const gh of ['missing', 'signed-out'] as const) {
      expect(shown(gitButton(input({ preflight: ok({ gh }), remembered: 'pr' })))).toBe('合并到 main')
    }
    // 合并 would conflict: 创建 PR instead.
    expect(shown(gitButton(input({ preflight: ok({ baseConflicts: ['a'] }), remembered: 'main' })))).toBe('创建 PR')
    // Neither can run: the preferred one, greyed.
    const neither = gitButton(input({ preflight: ok({ gh: 'signed-out', baseConflicts: ['a'] }), remembered: 'pr' }))
    expect(neither.primary).toMatchObject({ id: 'pr', blocker: GIT_TEXT.ghSignedOut })
  })

  it('offers 提交 on a worktree whose preflight failed: committing does not depend on it', () => {
    const failed = { ok: false as const, message: '读不到远程', operation: null }
    const state = gitButton(input({ preflight: failed, local: local(2) }))
    expect(state.primary).toMatchObject({ id: 'commit', blocker: null })
    expect(blockerOf(state, 'commit')).toBeNull()
    expect(blockerOf(state, 'push')).toBe('读不到远程')
    expect(shown(gitButton(input({ preflight: failed })))).toBe('idle')
  })

  it('B7: a local merge → 推送 <base> ↑N, then 拉取 <base> ↓N when the upstream moved', () => {
    const landed = ok({ merged: true, ahead: 2, baseUnpushed: 1 })
    const state = gitButton(input({ preflight: landed }))
    expect(shown(state)).toBe('推送 main ↑1')
    // The 推送 row of the menu is the base's while that is the next step.
    expect(state.menu[0]!.map((s) => s.id)).toEqual(['commit', 'pull-base', 'push-base', 'review'])
    expect(blockerOf(state, 'archive')).toBe(GIT_TEXT.pushBaseFirst('main'))
    expect(shown(gitButton(input({ preflight: ok({ merged: true, baseUnpushed: 1, baseBehindUpstream: 2 }) })))).toBe('拉取 main ↓2')
  })

  it('B8: all merged → 归档, not while a session runs', () => {
    expect(shown(gitButton(input({ preflight: ok({ merged: true }) })))).toBe('归档')
    expect(shown(gitButton(input({ preflight: pushed(0, 0), prMerged: true })))).toBe('归档')
    expect(shown(gitButton(input({ preflight: ok({ merged: true }), sessions: [{ status: 'running' }] })))).toBe('idle')
  })

  it('B9: a stopped rebase → 让 <agent> 解决冲突, with the alert lead and the group on top of the menu', () => {
    const state = gitButton(input({ preflight: rebase(['a.ts', 'b.ts']), local: local(2) }))
    expect(shown(state)).toBe('让 Claude 解决冲突')
    expect(state.primary.alert).toBe(true)
    expect(state.primary.hint).toBe('rebase 停在 2 个文件的冲突上，把解决的说明放进 Claude 的输入行')
    expect(state.menu[0]!.map((s) => s.label)).toEqual(['让 Claude 解决冲突', '继续', '中止 rebase'])
    expect(state.menu.slice(1).flat().filter((s) => s.id !== 'review').every((s) => s.blocker !== null)).toBe(true)
    // 审阅 only reads: a stopped operation does not hold it.
    expect(blockerOf(state, 'review')).toBeNull()
  })

  it('B9: a pull that found the branch diverged → 让 <agent> 合并远程改动, until the branch moves', () => {
    const preflight = pushed(1, 2)
    const state = gitButton(input({ preflight, divergedAt: 'c0ffee' }))
    expect(shown(state)).toBe('让 Claude 合并远程改动')
    expect(state.primary.alert).toBe(true)
    expect(blockerOf(state, 'pull')).toBe(GIT_TEXT.diverged)
    expect(shown(gitButton(input({ preflight, divergedAt: 'beef' })))).toBe('拉取 ↓2')
  })

  it('B10: every conflict resolved → 继续', () => {
    expect(shown(gitButton(input({ preflight: rebase([]) })))).toBe('继续')
  })

  it('B12: nothing of its own and no PR → 提交, blocked, so the button stays', () => {
    const state = gitButton(input({ preflight: ok({ ahead: 0 }), local: local(0, { ahead: 0 }) }))
    expect(state.primary).toMatchObject({ id: 'commit', label: '提交', count: null, blocker: GIT_TEXT.nothingToCommit })
    // While the preflight runs, too.
    expect(shown(gitButton(input({ preflight: null, local: local(0) })))).toBe('idle')
  })

  it('the main checkout on its base uses the same table without the exits and 归档', () => {
    const at = (uncommitted: number, patch: Partial<Ok>): GitButtonState =>
      gitButton(input({ isMain: true, local: local(uncommitted, { branch: 'main' }), preflight: ok({ onBase: true, ahead: 0, ...patch }) }))
    expect(shown(at(1, {}))).toBe('提交')
    expect(shown(at(0, { baseUnpushed: 2 }))).toBe('推送 main ↑2')
    expect(shown(at(0, { baseBehindUpstream: 3 }))).toBe('拉取 main ↓3')
    expect(shown(at(0, {}))).toBe('idle')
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
  it('lists the items in the fixed order', () => {
    expect(gitButton(input()).menu.map((g) => g.map((s) => s.id))).toEqual([['commit', 'pull', 'push', 'review'], ['update', 'merge', 'pr', 'merge-pr'], ['archive']])
    expect(gitButton(input({ preflight: pushed(0, 0), pr: pr() })).menu[1]!.map((s) => s.id)).toEqual(['update', 'merge', 'open-pr', 'merge-pr'])
  })

  it.each<[GitStepId, Partial<GitButtonInput>, string]>([
    ['commit', {}, GIT_TEXT.nothingToCommit],
    ['commit', { local: local(2), ticked: 0 }, GIT_TEXT.noTicked],
    ['pull', {}, GIT_TEXT.neverPushed],
    ['pull', { preflight: pushed(1, 0) }, GIT_TEXT.remoteHasNothing],
    ['push', { preflight: ok({ remote: null }) }, GIT_TEXT.noRemotePush],
    ['push', { preflight: pushed(0, 0) }, GIT_TEXT.nothingToPush],
    ['push', { preflight: pushed(1, 2) }, GIT_TEXT.remoteAhead],
    ['update', {}, GIT_TEXT.baseHasNothing('main')],
    ['update', { local: local(1), preflight: ok({ behindBase: 4 }) }, GIT_TEXT.commitFirst],
    ['merge', { preflight: ok({ ahead: 0 }) }, GIT_TEXT.nothingToMerge],
    ['merge', { preflight: ok({ baseConflicts: ['a'] }) }, GIT_TEXT.baseConflicts('main', 1)],
    ['pr', { preflight: ok({ gh: 'signed-out' }) }, GIT_TEXT.ghSignedOut],
    ['pr', { preflight: ok({ ahead: 0 }) }, GIT_TEXT.nothingNewer('main')],
    ['merge-pr', {}, GIT_TEXT.noPr],
    ['merge-pr', { pr: pr({ draft: true }) }, GIT_TEXT.draftPr],
    ['merge-pr', { pr: pr({ remoteAhead: true }) }, GIT_TEXT.prRemoteAhead],
    ['archive', {}, '还没有合并'],
    ['merge', { preflight: null }, GIT_TEXT.checking]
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
    expect(blockerOf(state, 'continue')).toBe(GIT_TEXT.operationConflicts('rebase', 1))
    expect(blockerOf(state, 'resolve')).toBe(GIT_TEXT.noAgent)
    expect(blockerOf(state, 'abort')).toBeNull()
  })
})

describe('gitInputFrom', () => {
  const live: PullRequestInfo = {
    number: 7,
    state: 'open',
    url: 'https://github.com/o/r/pull/7',
    title: 't',
    checks: { state: 'none', total: 0, passed: 0, pending: 0, failing: [] },
    details: { headOid: 'aaa' } as never
  }
  const status = (patch: Partial<PrStatus>): PrStatus => ({ worktree: '/w', branch: 'feat/x', pr: live, checkedAt: 0, ...patch })
  const changes = {
    branch: 'feat/x',
    base: 'main',
    ahead: 2,
    uncommitted: [
      { path: 'a.ts', status: 'M' as const, added: 1, removed: 0 },
      { path: 'new.ts', status: 'A' as const, added: 3, removed: 0, untracked: true }
    ],
    untrackedOmitted: 4
  }
  const from = (patch: Partial<Parameters<typeof gitInputFrom>[0]> = {}) =>
    gitInputFrom({ preflight: ok(), remembered: null, prStatus: null, changes, isMain: false, projectRoot: '/r', ...patch })

  // U5: while the preflight runs, the change list compares against origin/main (the local base is behind it): the
  // labels still name the base branch, never the remote-tracking ref.
  it('names the base branch in the labels while checking, not the change list\'s remote-tracking compare ref', () => {
    const named = (over: object) => gitButton(gitInputFrom({ preflight: null, remembered: null, prStatus: null, changes: { ...changes, ...over }, isMain: false, projectRoot: '/r' }))
    expect(named({ base: 'origin/main', baseRef: 'refs/remotes/origin/main' }).base).toBe('main')
    expect(named({ base: 'origin/main', baseRef: 'refs/remotes/origin/main' }).menu[1]![0]!.label).toBe('从 main 更新')
    // A remote called otherwise, a branch name with a slash; a local base stays as it is.
    expect(named({ base: 'upstream/release/1.0', baseRef: 'refs/remotes/upstream/release/1.0' }).base).toBe('release/1.0')
    expect(named({ baseRef: 'refs/heads/main' }).base).toBe('main')
  })

  it('counts every uncommitted file, and the tracked ones apart', () => {
    expect(from().local).toEqual({ branch: 'feat/x', base: 'main', ahead: 2, uncommitted: 6, trackedUncommitted: 1 })
  })

  it('reads the open PR from the poll: unpushed, remote ahead, draft', () => {
    const read = { details: true, conflicting: false, autoMerge: false }
    expect(from({ prStatus: status({ local: { head: 'bbb', remoteAhead: false } }) }).pr).toEqual({ number: 7, draft: false, unpushed: true, remoteAhead: false, ...read })
    expect(from({ prStatus: status({ local: { head: 'aaa', remoteAhead: true } }) }).pr).toEqual({ number: 7, draft: false, unpushed: false, remoteAhead: true, ...read })
    expect(from({ prStatus: status({ pr: { ...live, state: 'draft' } }) }).pr?.draft).toBe(true)
  })

  it('falls back on the preflight’s PR number', () => {
    expect(from({ preflight: ok({ openPr: 9 }) }).pr).toEqual({ number: 9, draft: false, unpushed: false, remoteAhead: false, details: false, conflicting: false, autoMerge: false })
  })

  it('knows whether the PR\'s details were read and whether GitHub says it conflicts', () => {
    expect(from({ prStatus: status({ pr: { ...live, details: undefined } }) }).pr).toMatchObject({ details: false, conflicting: false })
    expect(from({ prStatus: status({ pr: { ...live, details: { headOid: 'aaa', mergeState: 'dirty' } as never } }) }).pr).toMatchObject({ details: true, conflicting: true })
  })

  it('reads auto-merge and the merge queue as armed', () => {
    const armed = (over: object) => from({ prStatus: status({ pr: { ...live, details: { headOid: 'aaa', mergeState: 'clean', autoMerge: null, inMergeQueue: false, ...over } as never } }) }).pr?.autoMerge
    expect(armed({})).toBe(false)
    expect(armed({ autoMerge: 'squash' })).toBe(true)
    expect(armed({ inMergeQueue: true })).toBe(true)
  })

  it('passes the number of ticked files on', () => {
    expect(from({ ticked: 1 }).ticked).toBe(1)
    expect(from().ticked).toBeUndefined()
  })

  it('sees a merged PR, and a closed one as closed (no open PR, not merged)', () => {
    const merged: PullRequestInfo = { ...live, state: 'merged', headOid: 'c0ffee' }
    expect(from({ prStatus: status({ pr: merged }) })).toMatchObject({ pr: null, prMerged: true })
    expect(from({ prStatus: status({ pr: merged }) }).prClosed).toBeUndefined()
    expect(from({ preflight: ok({ head: 'c0ffee' }), prStatus: status({ pr: { ...live, state: 'closed', headOid: 'c0ffee' } }) })).toMatchObject({ pr: null, prMerged: false, prClosed: 7 })
  })

  it('counts a closed PR only while the branch is still at its head (a reused branch is new work)', () => {
    const closed: PullRequestInfo = { ...live, state: 'closed', headOid: 'aaa111' }
    expect(from({ preflight: ok({ head: 'aaa111' }), prStatus: status({ pr: closed }) }).prClosed).toBe(7)
    expect(from({ preflight: ok({ head: 'bbb222' }), prStatus: status({ pr: closed }) }).prClosed).toBeUndefined()
    expect(from({ preflight: null, prStatus: status({ pr: closed, local: { head: 'aaa111', remoteAhead: false } }) }).prClosed).toBe(7)
    expect(from({ preflight: null, prStatus: status({ pr: closed, local: { head: 'bbb222', remoteAhead: false } }) }).prClosed).toBeUndefined()
    // gh did not say the head: not this branch's.
    expect(from({ preflight: ok({ head: 'aaa111' }), prStatus: status({ pr: { ...live, state: 'closed' } }) }).prClosed).toBeUndefined()
    const reused = from({ preflight: ok({ head: 'bbb222' }), prStatus: status({ pr: closed }), changes: { ...changes, uncommitted: [], untrackedOmitted: 0 } })
    expect(gitButton(reused).primary?.id).not.toBe('archive')
  })

  it('counts a merged PR as merged only while the branch is at its head or its work is in the base', () => {
    const merged: PullRequestInfo = { ...live, state: 'merged', headOid: 'aaa111' }
    // New commits after the merge: the branch is new work, not merged.
    expect(from({ preflight: ok({ head: 'bbb222' }), prStatus: status({ pr: merged }) }).prMerged).toBe(false)
    expect(from({ preflight: ok({ head: 'aaa111' }), prStatus: status({ pr: merged }) }).prMerged).toBe(true)
    // The preflight found the branch's work in the base (a squash merge, the base caught up).
    expect(from({ preflight: ok({ head: 'bbb222', merged: true }), prStatus: status({ pr: merged }) }).prMerged).toBe(true)
    // gh did not say the head: only the preflight can tell.
    expect(from({ preflight: ok({ head: 'aaa111' }), prStatus: status({ pr: { ...live, state: 'merged' } }) }).prMerged).toBe(false)
    // While the preflight runs, the poll's local head stands in.
    expect(from({ preflight: null, prStatus: status({ pr: merged, local: { head: 'aaa111', remoteAhead: false } }) }).prMerged).toBe(true)
    expect(from({ preflight: null, prStatus: status({ pr: merged, local: { head: 'bbb222', remoteAhead: false } }) }).prMerged).toBe(false)
    // And the button then offers an exit for the new work instead of 归档.
    const fresh = from({ preflight: ok({ head: 'bbb222' }), prStatus: status({ pr: merged }), changes: { ...changes, uncommitted: [], untrackedOmitted: 0 } })
    expect(['merge', 'pr']).toContain(gitButton(fresh).primary?.id)
  })

  it('defaults what the caller does not know', () => {
    expect(from()).toMatchObject({ gh: null, agent: null, sessions: [], radarConflicts: null })
  })
})

describe('审阅 (PRD v1.261)', () => {
  it('runs on uncommitted work or commits of the branch’s own', () => {
    expect(gitStepOf(gitButton(input()), 'review')).toMatchObject({ label: '审阅', blocker: null })
    const uncommittedOnly = gitButton(input({ preflight: ok({ ahead: 0, uncommitted: 1 }), local: local(1, { ahead: 0 }) }))
    expect(blockerOf(uncommittedOnly, 'review')).toBeNull()
  })

  it('says why it cannot run: no agent, or nothing to read', () => {
    expect(blockerOf(gitButton(input({ agent: null })), 'review')).toBe(GIT_TEXT.noAgent)
    const clean = ok({ ahead: 0 })
    expect(blockerOf(gitButton(input({ preflight: clean, local: local(0, { ahead: 0 }) })), 'review')).toBe(GIT_TEXT.nothingToReview)
    expect(blockerOf(gitButton(input({ preflight: ok({ merged: true }) })), 'review')).toBe(GIT_TEXT.nothingToReview)
  })

  it('sends the agent’s own command, else a prompt that asks for a report only', () => {
    expect(reviewText({ kind: 'claude' }, 'main')).toBe('/code-review')
    expect(reviewText({ kind: 'codex' }, 'main')).toBe('/review')
    expect(reviewText({ kind: 'opencode' }, 'main')).toBe('/review')
    expect(reviewText({ kind: 'grok' }, 'main')).toBe('/code-review')
    const prompt = '审阅这个分支相对 main 的全部改动（包括未提交的），只报告问题，不要改文件。'
    for (const kind of CLI_AGENTS.filter((k) => !['claude', 'codex', 'opencode', 'grok'].includes(k))) expect(reviewText({ kind }, 'main')).toBe(prompt)
    setLang('en')
    try {
      expect(reviewText({ kind: 'gemini' }, 'dev')).toBe('Review all changes on this branch against dev (uncommitted included). Report problems only; do not edit files.')
    } finally {
      setLang('zh')
    }
  })
})

describe('审阅 in a GUI session', () => {
  const prompt = '审阅这个分支相对 main 的全部改动（包括未提交的），只报告问题，不要改文件。'

  it('keeps Claude’s command', () => {
    expect(reviewText({ kind: 'claude', ui: 'gui' }, 'main')).toBe('/code-review')
  })

  it('sends every other agent the prompt: their GUI takes a command as a plain message', () => {
    for (const kind of CLI_AGENTS.filter((k) => k !== 'claude')) expect(reviewText({ kind, ui: 'gui' }, 'main')).toBe(prompt)
  })
})

describe('idle (B12)', () => {
  it('is true only when no step is there to take', () => {
    expect(gitButton(input({ preflight: ok({ ahead: 0 }), local: local(0, { ahead: 0 }) })).idle).toBe(true)
    expect(gitButton(input({ preflight: pushed(0, 0, { openPr: 12 }), pr: pr({ autoMerge: true }) })).idle).toBe(true)
    expect(gitButton(input()).idle).toBe(false)
    expect(gitButton(input({ local: local(1) })).idle).toBe(false)
    // A step that is there but cannot run is not idle.
    expect(gitButton(input({ preflight: ok({ gh: 'signed-out', baseConflicts: ['a'] }), remembered: 'pr' })).idle).toBe(false)
    expect(withApproval(gitButton(input({ preflight: ok({ ahead: 0 }), local: local(0, { ahead: 0 }) })), 3).idle).toBe(false)
  })
})

describe('批准 #N (PRD F26, v1.261)', () => {
  it('takes the primary’s place while an issue waits; a stopped rebase comes first', () => {
    const state = withApproval(gitButton(input()), 42)
    expect(state.primary).toMatchObject({ id: 'approve', label: '批准 #42', blocker: null })
    expect(gitStepOf(state, 'approve')).toBe(state.primary)
    expect(withApproval(gitButton(input()), null).primary.id).toBe('pr')
    expect(withApproval(gitButton(input({ preflight: rebase(['a']) })), 42).primary.id).toBe('resolve')
  })
})

describe('撤销 of 创建 PR (v1.272)', () => {
  const closed = input({ preflight: pushed(0, 0, { suggested: 'pr' }), remembered: 'pr', prClosed: 5 })
  const status = (state: PullRequestInfo['state'], patch: Partial<PrStatus> = {}): PrStatus => ({
    worktree: '/w',
    branch: 'feat/x',
    pr: { number: 5, state, url: 'u', title: 't', checks: { state: 'none', total: 0, passed: 0, pending: 0, failing: [] } },
    checkedAt: 0,
    ...patch
  })

  it('a PR closed on GitHub still counts as closed', () => {
    expect(gitButton(withoutUndonePr(closed, null, status('closed')).facts).primary.id).toBe('archive')
    expect(gitButton(withoutUndonePr(closed, 4, status('closed')).facts).primary.id).toBe('archive')
  })

  it('the PR 撤销 closed does not: the button is 创建 PR again, not 归档', () => {
    const { facts, stale } = withoutUndonePr(closed, 5, status('closed'))
    expect(stale).toBe(false)
    expect(facts.prClosed).toBeUndefined()
    expect(shown(gitButton(facts))).toBe('创建 PR')
  })

  it('open again, the marker is stale and masks nothing; not on a failed poll’s old answer', () => {
    const open = input({ pr: pr({ number: 5 }) })
    expect(withoutUndonePr(open, 5, status('open'))).toEqual({ facts: open, stale: true })
    expect(withoutUndonePr(open, 5, status('draft')).stale).toBe(true)
    expect(withoutUndonePr(open, 4, status('open')).stale).toBe(false)
    expect(withoutUndonePr(open, 5, status('open', { error: { message: 'x', since: 0 } })).stale).toBe(false)
  })
})
