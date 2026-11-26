import { describe, expect, it } from 'vitest'
import type { ShipPreflight } from '@shared/ship'
import { CHAIN_TEXT, shipChain, type ChainInput } from '@shared/ship-chain'
import type { PrStatus, PullRequestInfo } from '@shared/pull-requests'
import type { ShipOperationRequest, ShipOperationResult } from '@shared/ship'
import { abortConfirmation, mergePrBlocker, prRunKind, paletteGitActions, runOperation, shortReason, zoneFiles, zoneHeadline, zoneMenu, zonePrFacts, zoneShortcut, zoneShortcutShown } from './chain-zone'
import { prHeadline } from './auto-fix-model'

type Ok = Extract<ShipPreflight, { ok: true }>

const preflight = (patch: Partial<Ok> = {}): Ok => ({
  ok: true,
  branch: 'jacoy/tidy-owl',
  base: 'main',
  remote: 'origin',
  baseProtected: false,
  suggested: 'main',
  uncommitted: 2,
  ahead: 2,
  merged: false,
  baseAheadOfUpstream: 0,
  baseBehindUpstream: 0,
  openPr: null,
  mergeMethods: null,
  head: 'c0ffee',
  gh: 'ready',
  remoteOnGitHub: true,
  operation: null,
  behindBase: 0,
  baseConflicts: [],
  pushed: false,
  upstream: null,
  ...patch
})

const input = (patch: Partial<ChainInput> = {}, pf: ShipPreflight | null = preflight()): ChainInput => ({
  preflight: pf,
  remembered: null,
  local: { branch: 'jacoy/tidy-owl', base: 'main', ahead: 2, uncommitted: 2, trackedUncommitted: 2 },
  pr: null,
  prMerged: false,
  isMain: false,
  projectRoot: '/repo',
  gh: null,
  agent: 'Claude',
  sessions: [{ status: 'idle' }],
  radarConflicts: null,
  ...patch
})

describe('zoneHeadline', () => {
  it('is the reason the other exit is blocked when the chain has no headline (73C1), split at its colon', () => {
    // The uncommitted files are left unticked: the exits are the moves.
    const chain = shipChain(input({ gh: 'signed-out', ticked: 0 }))
    expect(chain.next?.id).toBe('main')
    expect(zoneHeadline(chain)).toEqual({ tone: 'blocked', strong: 'gh 还没有登录', rest: '在终端运行 gh auth login 后可以创建 PR' })
  })

  it('says nothing when both exits can run', () => {
    expect(zoneHeadline(shipChain(input()))).toBeNull()
  })

  it('a detached HEAD is the preflight’s sentence (73C2)', () => {
    expect(zoneHeadline(shipChain(input({}, { ok: false, message: '分离 HEAD' })))).toEqual({ tone: 'blocked', strong: '分离 HEAD', rest: null })
  })

  it('conflicts with the base (73C3) and an operation in progress (73D3 / 73D4)', () => {
    const conflicts = shipChain(input({ local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ uncommitted: 0, baseConflicts: ['a.ts', 'b.ts'], behindBase: 5 })))
    expect(zoneHeadline(conflicts)).toMatchObject({ strong: '和 main 会冲突 · 2 个文件' })
    const stopped = preflight({ operation: { kind: 'rebase', unresolved: ['a.ts'] } })
    expect(zoneHeadline(shipChain(input({}, stopped)))).toMatchObject({ tone: 'blocked', strong: 'rebase 进行中 · 1 个文件有冲突' })
    const resolved = preflight({ operation: { kind: 'rebase', unresolved: [] } })
    expect(zoneHeadline(shipChain(input({}, resolved)))).toEqual({ tone: 'ok', strong: 'rebase 进行中 · 冲突都解决了', rest: null })
  })
})

// U4: GitHub's conflict with the base is said once: by the state line while the chain stands at it.
describe('zonePrFacts', () => {
  const dirtyPr = {
    number: 5,
    state: 'open',
    url: 'https://github.com/o/r/pull/5',
    checks: { state: 'none', total: 0, passed: 0, pending: 0, failing: [] },
    details: { reviewDecision: 'review-required', mergeState: 'dirty' }
  } as unknown as PullRequestInfo
  const { facts } = prHeadline(dirtyPr, '已打开', 0)

  it('drops the PR line\'s conflict while the state line says it', () => {
    expect(facts).toEqual(['需要审批', '和基线冲突'])
    const chain = shipChain(input({ pr: { number: 5, draft: false, unpushed: false, remoteAhead: false, details: true, conflicting: true, autoMerge: false }, local: { branch: 'jacoy/tidy-owl', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }))
    expect(chain.stage).toBe('conflicts')
    const line = zoneHeadline(chain)
    expect(line?.strong).toBe('和 main 冲突')
    expect(zonePrFacts(facts, chain, line)).toEqual(['需要审批'])
  })

  it('keeps it when the state line does not show or says something else', () => {
    const chain = shipChain(input({ pr: { number: 5, draft: false, unpushed: true, remoteAhead: false, details: true, conflicting: true, autoMerge: false } }))
    expect(chain.stage).toBe('pr')
    expect(zonePrFacts(facts, chain, zoneHeadline(chain))).toEqual(facts)
    const conflicts = shipChain(input({ pr: { number: 5, draft: false, unpushed: false, remoteAhead: false, details: true, conflicting: true, autoMerge: false }, local: { branch: 'jacoy/tidy-owl', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }))
    // A run holds the zone: no state line, the PR line keeps the fact.
    expect(zonePrFacts(facts, conflicts, null)).toEqual(facts)
    expect(zonePrFacts(facts, null, null)).toEqual(facts)
  })
})

describe('zoneFiles', () => {
  it('lists what would conflict, else the radar’s files, and an operation’s unresolved files', () => {
    const pf = preflight({ uncommitted: 0, baseConflicts: ['a.ts'] })
    const local = { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 }
    expect(zoneFiles(shipChain(input({ local }, pf)), pf, null)).toEqual(['a.ts'])
    const unknown = preflight({ uncommitted: 0, baseConflicts: null })
    expect(zoneFiles(shipChain(input({ local, radarConflicts: ['r.ts'] }, unknown)), unknown, ['r.ts'])).toEqual(['r.ts'])
    const op = preflight({ operation: { kind: 'merge', unresolved: ['x.ts', 'y.ts'] } })
    expect(zoneFiles(shipChain(input({}, op)), op, null)).toEqual(['x.ts', 'y.ts'])
    expect(zoneFiles(shipChain(input()), preflight(), null)).toEqual([])
  })
})

describe('zoneMenu (73B)', () => {
  it('lists the fixed order, 合并到 <base>… opening the merge sheet, a blocked item with its short reason', () => {
    const chain = shipChain(input({ sessions: [{ status: 'running' }] }, preflight({ behindBase: 0 })))
    const menu = zoneMenu(chain)
    // 同步 and 拉取 cannot run here (tracked files uncommitted, never pushed): recovery moves are left out until they can.
    expect(menu.map((m) => m.label)).toEqual(['提交', '推送', '创建 PR', '合并到 main…', '推送 main', '归档…'])
    expect(menu.find((m) => m.id === 'main')).toMatchObject({ command: 'merge-sheet', blocker: null })
    // 推送 of the base waits for a local 合并 to leave the base ahead.
    expect(menu.find((m) => m.id === 'push-base')).toMatchObject({ command: 'push-base', blocker: CHAIN_TEXT.nothingToPush })
    expect(menu.find((m) => m.id === 'archive')!.blocker).not.toBeNull()
    const behind = zoneMenu(shipChain(input({ ticked: 0, local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ behindBase: 3, uncommitted: 0 }))))
    expect(behind.find((m) => m.id === 'sync')).toMatchObject({ label: '同步 main', blocker: null })
  })

  it('offers 继续 and 中止 of a stopped operation first, in the menu and in ⌘K', () => {
    const local = { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 }
    const resolved = shipChain(input({ local }, preflight({ uncommitted: 0, operation: { kind: 'rebase', unresolved: [] } })))
    expect(zoneMenu(resolved).slice(0, 2).map((m) => [m.command, m.label, m.blocker])).toEqual([
      ['continue', '继续', null],
      ['abort', '中止', null]
    ])
    const facts = { ticked: 0, behind: null, branch: 'b', remote: 'origin', reviewFiles: null, pr: null }
    expect(paletteGitActions(resolved, facts).map((r) => [r.command, r.primary])).toEqual([
      ['continue', true],
      ['abort', false]
    ])
    // Conflicts left: the hand-off is the primary; 中止 still offered, 继续 not.
    const stuck = shipChain(input({ local }, preflight({ uncommitted: 0, operation: { kind: 'rebase', unresolved: ['a.ts'] } })))
    expect(zoneMenu(stuck).map((m) => m.command)).toContain('abort')
    expect(zoneMenu(stuck).map((m) => m.command)).not.toContain('continue')
    expect(zoneMenu(shipChain(input())).map((m) => m.command)).not.toContain('abort')
  })

  it('while a PR is open: 推送到 PR #N and 合并 PR #N…, no 合并到 <base>…', () => {
    const pf = preflight({ openPr: 12, upstream: { ahead: 1, behind: 0 }, pushed: true })
    const chain = shipChain(input({ pr: { number: 12, draft: false, unpushed: true, remoteAhead: false, details: true, conflicting: false, autoMerge: false } }, pf))
    const labels = zoneMenu(chain).map((m) => m.label)
    expect(labels).toContain('推送到 PR #12')
    expect(labels).toContain('合并 PR #12…')
    expect(labels).not.toContain('合并到 main…')
  })

  it('shortens a reason to the part before its colon', () => {
    expect(shortReason(CHAIN_TEXT.ghSignedOut)).toBe('gh 还没有登录')
    expect(shortReason(CHAIN_TEXT.neverPushed)).toBe(CHAIN_TEXT.neverPushed)
  })
})

describe('ticks (the chain\'s `ticked` input)', () => {
  it('blocks 提交… with 没有勾选文件 in the menu when files are uncommitted but none is ticked', () => {
    expect(zoneMenu(shipChain(input({ ticked: 0 }))).find((m) => m.id === 'commit')!.blocker).toBe(CHAIN_TEXT.noTicked)
    expect(zoneMenu(shipChain(input({ ticked: 1 }))).find((m) => m.id === 'commit')!.blocker).toBeNull()
    // The chain's own reason wins.
    const clean = shipChain(input({ ticked: 0, local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ uncommitted: 0 })))
    expect(zoneMenu(clean).find((m) => m.id === 'commit')!.blocker).toBe(CHAIN_TEXT.nothingToCommit)
  })
})

describe('paletteGitActions (73H)', () => {
  it('lists only what can run, with what it acts on, the primary marked, then review and the PR', () => {
    const pf = preflight({ behindBase: 4, baseConflicts: [], uncommitted: 0 })
    const chain = shipChain(input({ remembered: 'pr', local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 3, trackedUncommitted: 0 } }, pf))
    const rows = paletteGitActions(chain, { ticked: 3, behind: 4, branch: 'session-cookie', remote: 'origin', reviewFiles: 12, pr: null })
    // Ticked files: 提交 is the chain's primary move now.
    expect(rows.map((r) => [r.label, r.detail, r.primary])).toEqual([
      ['提交', '3 个文件', true],
      ['同步 main', '落后 4', false],
      ['推送', 'session-cookie → origin', false],
      ['创建 PR', '', false],
      ['合并到 main', '', false],
      ['审阅全部改动', '12 个文件', false]
    ])
    expect(paletteGitActions(chain, { ticked: 3, behind: 4, branch: 'b', remote: 'origin', reviewFiles: null, pr: 7 }).at(-1)).toMatchObject({ command: 'open-pr', label: '打开 PR #7' })
  })

  // ⇧⌘M runs the chain's primary from anywhere (mergeShortcut): the palette marks that row and no other.
  it('marks the chain\'s primary with ⇧⌘M, whichever move it is', () => {
    const facts = { ticked: 3, behind: 4, branch: 'b', remote: 'origin', reviewFiles: null, pr: null }
    const chain = shipChain(input({ remembered: 'pr', ticked: 0 }, preflight({ uncommitted: 0, behindBase: 4 })))
    expect(chain.next?.id).toBe('pr')
    expect(paletteGitActions(chain, facts).filter((r) => r.primary).map((r) => r.command)).toEqual(['pr'])
    const archive = shipChain(input({ local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ merged: true, uncommitted: 0 })))
    expect(paletteGitActions(archive, facts).filter((r) => r.primary).map((r) => r.command)).toEqual(['archive'])
    const pr = { number: 5, draft: false, unpushed: false, remoteAhead: false, details: true, conflicting: false, autoMerge: false }
    const merge = shipChain(input({ pr, local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ uncommitted: 0, openPr: 5 })))
    expect(merge.next?.id).toBe('merge-pr')
    expect(paletteGitActions(merge, facts).find((r) => r.command === 'merge-pr')?.primary).toBe(true)
  })

  // R25 / R71: 拉取 names what it fetches, the upstream's own branch name.
  it('names the branch 拉取 fetches', () => {
    const pf = preflight({ uncommitted: 0, pushed: true, upstream: { ahead: 0, behind: 2 }, pullFrom: 'origin/jacoy/feat' })
    const chain = shipChain(input({ local: { branch: 'feat', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, pf))
    const facts = { ticked: 0, behind: null, branch: 'feat', remote: 'origin', reviewFiles: null, pr: null }
    expect(paletteGitActions(chain, { ...facts, pullFrom: 'origin/jacoy/feat' }).find((r) => r.command === 'pull')?.detail).toBe('origin/jacoy/feat')
    expect(paletteGitActions(chain, facts).find((r) => r.command === 'pull')?.detail).toBe('origin/feat')
  })

  // 合并 is local only: after it, ⌘K offers 推送 of the base (where it goes), not 归档….
  it('offers 推送 <base> after a local 合并, and 归档… only once nothing is left unpushed', () => {
    const facts = { ticked: 0, behind: null, branch: 'b', remote: 'origin', reviewFiles: null, pr: null, baseRemote: 'upstream' }
    const landed = shipChain(input({ local: { branch: 'b', base: 'main', ahead: 0, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ ahead: 0, merged: true, uncommitted: 0, baseUnpushed: 2 })))
    const rows = paletteGitActions(landed, facts)
    expect(rows.find((r) => r.command === 'push-base')).toMatchObject({ label: '推送 main', detail: 'main → upstream', primary: true })
    expect(rows.map((r) => r.command)).not.toContain('archive')
    expect(zoneMenu(landed).find((m) => m.id === 'archive')!.blocker).toBe('先推送 main')
  })

  it('offers 归档… only once the branch is merged', () => {
    const facts = { ticked: 0, behind: null, branch: 'b', remote: 'origin', reviewFiles: null, pr: null }
    const merged = shipChain(input({ local: { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 } }, preflight({ merged: true, uncommitted: 0 })))
    expect(merged.stage).toBe('merged')
    expect(paletteGitActions(merged, facts).map((r) => r.label)).toContain('归档…')
    const open = shipChain(input())
    expect(open.actions.find((a) => a.id === 'archive')?.blocker).toBeNull()
    expect(paletteGitActions(open, facts).map((r) => r.label)).not.toContain('归档…')
  })
})

// L7 / R13 / R61: ⇧⌘M in Git · 变更 goes through the chain for 合并 PR #N… too (its reason, never the local merge sheet),
// and its hint shows only on a primary that can run.
describe('zoneShortcut', () => {
  const pr = (patch: Partial<NonNullable<ChainInput['pr']>> = {}) => ({ number: 5, draft: false, unpushed: false, remoteAhead: false, details: false, conflicting: false, autoMerge: false, ...patch })
  const clean = { branch: 'b', base: 'main', ahead: 2, uncommitted: 0, trackedUncommitted: 0 }
  it('runs 合并 PR #N… through the chain even while it waits for the PR\'s details', () => {
    const waiting = shipChain(input({ pr: pr(), local: clean }, preflight({ uncommitted: 0, openPr: 5 })))
    expect(waiting.next).toMatchObject({ id: 'merge-pr', blocker: CHAIN_TEXT.checking })
    expect(zoneShortcut(waiting, true)).toBe('merge-pr')
    expect(zoneShortcutShown(waiting)).toBe(false)
    const ready = shipChain(input({ pr: pr({ details: true }), local: clean }, preflight({ uncommitted: 0, openPr: 5 })))
    expect(zoneShortcutShown(ready)).toBe(true)
  })

  it('runs the primary that can run, does nothing for a blocked one or while busy, and leaves the rest to the merge sheet', () => {
    const exits = shipChain(input({ ticked: 0 }))
    expect(zoneShortcut(exits, true)).toBe('main')
    expect(zoneShortcutShown(exits)).toBe(true)
    expect(zoneShortcut(exits, false)).toBe('nothing')
    const nothing = shipChain(input({ local: { ...clean, ahead: 2, uncommitted: 2, trackedUncommitted: 2 }, ticked: 0 }, preflight({ ahead: 0 })))
    expect(nothing.next?.blocker).not.toBeNull()
    expect(zoneShortcut(nothing, true)).toBe('nothing')
    expect(zoneShortcutShown(nothing)).toBe(false)
    expect(zoneShortcut(null, true)).toBeNull()
  })

  // ⇧⌘M is the chain's primary, every move of it: 提交, 推送 of the base, 归档….
  it('runs 提交, 推送 of the base and 归档… when they are the primary', () => {
    const commit = shipChain(input({ ticked: 2 }))
    expect([zoneShortcut(commit, true), zoneShortcutShown(commit)]).toEqual(['commit', true])
    const landed = shipChain(input({ local: { ...clean, ahead: 0 } }, preflight({ ahead: 0, merged: true, uncommitted: 0, baseUnpushed: 2 })))
    expect([zoneShortcut(landed, true), zoneShortcutShown(landed)]).toEqual(['push-base', true])
    const merged = shipChain(input({ local: clean }, preflight({ merged: true, uncommitted: 0 })))
    expect([zoneShortcut(merged, true), zoneShortcutShown(merged)]).toEqual(['archive', true])
    // 归档… waits for a running session: no primary, the merge sheet.
    const busy = shipChain(input({ local: clean, sessions: [{ status: 'running' }] }, preflight({ merged: true, uncommitted: 0 })))
    expect([zoneShortcut(busy, true), zoneShortcutShown(busy)]).toEqual([null, false])
  })
})

// R19: with gh signed out the renderer has no PR status, the preflight still names the open PR: 推送到 PR #N pushes to
// it, never starts 创建 PR beside it.
describe('prRunKind', () => {
  it('pushes to the chain’s open PR, also one only the preflight knows', () => {
    const chain = shipChain(input({ gh: 'signed-out', pr: { number: 5, draft: false, unpushed: false, remoteAhead: false, details: false, conflicting: false, autoMerge: false } }, preflight({ openPr: 5 })))
    expect(chain.actions.find((a) => a.id === 'pr')?.label).toBe('推送到 PR #5')
    expect(prRunKind(chain)).toBe('push-pr')
    expect(prRunKind(shipChain(input()))).toBe('pr')
  })
})

// Review finding 8: 合并 PR #N… opens the PR merge sheet only, never the local one in its place.
describe('mergePrBlocker', () => {
  const pr = { number: 3, state: 'open', url: 'u', title: 't', checks: { state: 'none', total: 0, passed: 0, pending: 0, failing: [] } } as PullRequestInfo
  const status = (patch: Partial<PullRequestInfo>): PrStatus => ({ worktree: '/w', branch: 'b', pr: { ...pr, ...patch }, checkedAt: 0 })
  it('waits for the PR\'s details', () => {
    expect(mergePrBlocker(status({}))).toBe(CHAIN_TEXT.checking)
    expect(mergePrBlocker(status({ details: { headOid: 'a' } as never }))).toBeNull()
    expect(mergePrBlocker(status({ state: 'merged', details: { headOid: 'a' } as never }))).toBe(CHAIN_TEXT.noPr)
    expect(mergePrBlocker(null)).toBe(CHAIN_TEXT.checking)
  })
})

// Review finding 2: 中止 that would lose resolved or edited files asks first.
describe('runOperation', () => {
  const target = { root: '/r', worktree: '/w' }
  const sent: ShipOperationRequest[] = []
  const fake = (answers: ShipOperationResult[]) => (request: ShipOperationRequest) => {
    sent.push(request)
    return Promise.resolve(answers.shift()!)
  }

  it('names what is lost, with 中止 / 取消', () => {
    expect(abortConfirmation('rebase', ['a.ts', 'b.ts'])).toEqual({
      message: '中止 rebase 会丢掉 2 个文件里已解决或改过的内容',
      detail: 'a.ts\nb.ts',
      confirmLabel: '中止',
      cancelLabel: '取消',
      destructive: true
    })
    const many = abortConfirmation('cherry-pick', Array.from({ length: 12 }, (_, i) => `f${i}.ts`))
    expect(many.detail?.split('\n')).toHaveLength(9)
    expect(many.detail?.endsWith('等 12 个文件')).toBe(true)
  })

  // R34: main refuses a confirm detail over 500 characters; names from git are one line each.
  it('keeps the detail within what main accepts, one line per name', () => {
    const long = Array.from({ length: 9 }, (_, i) => `packages/desktop/src/renderer/settings/AppearanceSection${i}.test.tsx`)
    const detail = abortConfirmation('rebase', long).detail!
    expect(detail.length).toBeLessThanOrEqual(500)
    expect(detail.endsWith('等 9 个文件')).toBe(true)
    const odd = abortConfirmation('rebase', ['a\nb.ts', 'x'.repeat(600)]).detail!
    expect(odd.length).toBeLessThanOrEqual(500)
    expect(odd.split('\n')[0]).toBe('a b.ts')
    expect(odd.split('\n')).toHaveLength(2)
  })

  it('resends 中止 with force only when the user says 中止', async () => {
    sent.length = 0
    const asked: string[] = []
    const yes = await runOperation({ ...target, action: 'abort' }, 'rebase', fake([{ ok: false, reason: 'confirm', files: ['a.ts'] }, { ok: true }]), async (o) => (asked.push(o.message), true))
    expect(yes).toEqual({ ok: true })
    expect(asked).toEqual(['中止 rebase 会丢掉 1 个文件里已解决或改过的内容'])
    // R29: the files the user was shown go with the forced 中止, so main can ask again about any other.
    expect(sent).toEqual([{ ...target, action: 'abort' }, { ...target, action: 'abort', force: true, confirmed: ['a.ts'] }])

    sent.length = 0
    const no = await runOperation({ ...target, action: 'abort' }, 'rebase', fake([{ ok: false, reason: 'confirm', files: ['a.ts'] }]), async () => false)
    expect(no).toBeNull()
    expect(sent).toEqual([{ ...target, action: 'abort' }])
  })

  it('passes every other answer through', async () => {
    sent.length = 0
    const result = await runOperation({ ...target, action: 'continue' }, 'merge', fake([{ ok: false, reason: 'conflicts', files: ['x'] }]), async () => true)
    expect(result).toEqual({ ok: false, reason: 'conflicts', files: ['x'] })
    expect(sent).toHaveLength(1)
  })
})
