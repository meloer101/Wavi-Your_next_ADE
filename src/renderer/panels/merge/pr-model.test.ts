import { describe, expect, it } from 'vitest'
import type { PrDetails, PrStatus } from '@shared/pull-requests'
import { prChecksText } from '../../pull-requests/auto-fix-model'
import { prMergeView } from './pr-model'
import sheetSource from './PrMergeSheet.tsx?raw'

const head = 'a'.repeat(40)
const details = (over: Partial<PrDetails> = {}): PrDetails => ({
  id: 'PR_1',
  headOid: head,
  reviewDecision: null,
  mergeState: 'clean',
  inMergeQueue: false,
  autoMerge: null,
  required: { total: 3, failing: [], pending: 0 },
  threads: [],
  notes: [],
  repo: { autoMergeAllowed: false, deleteBranchOnMerge: false, methods: ['squash', 'merge'], defaultMethod: 'squash' },
  viewer: 'jacob',
  ...over
})
const status = (over: Partial<PrDetails> = {}, rest: Partial<PrStatus> = {}): PrStatus => ({
  worktree: '/w',
  branch: 'jacob/x',
  checkedAt: 0,
  local: { head, remoteAhead: false },
  pr: { number: 12, state: 'open', url: 'https://github.com/a/b/pull/12', title: 't', checks: { state: 'passing', total: 3, passed: 3, pending: 0, failing: [] }, details: details(over) },
  ...rest
})

describe('合并到 GitHub PR (Figma 22C / 22D)', () => {
  it('lists checks, the same code, and what only informs', () => {
    const view = prMergeView(status({ reviewDecision: 'review-required', threads: [{ id: 'T', path: 'a', line: 1, startLine: null, side: 'new', outdated: false, comments: [] }] }))!
    expect(view.lines).toEqual([
      { tone: 'ok', text: '检查通过 3/3' },
      { tone: 'ok', text: '本地和 PR 是同一份代码', meta: 'aaaaaaa' },
      { tone: 'warn', text: '需要审批 · 1 条评论没解决', meta: '只提示' }
    ])
    expect(view.blockers).toEqual([])
    expect(view.waitForChecks).toBe(false)
    expect(view.methods).toEqual(['squash', 'merge'])
  })

  it('waits for running checks and for local commits to be pushed', () => {
    const auto = { autoMergeAllowed: true, deleteBranchOnMerge: false, methods: ['squash', 'merge'] as PrDetails['repo']['methods'], defaultMethod: 'squash' as const }
    const running = status({ required: { total: 3, failing: [], pending: 2 }, repo: auto })
    running.pr = { ...running.pr!, checks: { state: 'pending', total: 3, passed: 1, pending: 2, failing: [] } }
    expect(prMergeView(running)).toMatchObject({ waitForChecks: true, lines: [{ tone: 'working', text: '检查 1/3 · 2 项在跑' }, expect.anything()] })
    expect(prMergeView(status({ repo: auto }, { local: { head: 'b'.repeat(40), remoteAhead: false } }))).toMatchObject({ waitForChecks: true, blockers: [] })
  })

  it('words running and passed checks as the PR row does, with no meta', () => {
    const checks = { state: 'pending' as const, total: 3, passed: 2, pending: 1, failing: [] }
    for (const total of [1, 0]) {
      const running = status({ required: { total, failing: [], pending: total } })
      running.pr = { ...running.pr!, checks }
      expect(prMergeView(running)!.lines[0]).toStrictEqual({ tone: 'working', text: prChecksText(checks) })
      expect(prChecksText(checks)).toBe('检查 2/3 · 1 项在跑')
    }
    expect(prMergeView(status({ required: { total: 0, failing: [], pending: 0 } }))!.lines[0]).toStrictEqual({ tone: 'ok', text: '检查通过 3/3' })
  })

  it('does not wait for, or tick, optional checks once the required ones passed', () => {
    const running = status()
    running.pr = { ...running.pr!, checks: { state: 'pending', total: 3, passed: 2, pending: 1, failing: [] } }
    expect(prMergeView(running)).toMatchObject({ waitForChecks: false, blockers: [], lines: [{ tone: 'working', text: '检查 2/3 · 1 项在跑' }, expect.anything()] })
    const failing = status()
    failing.pr = { ...failing.pr!, checks: { state: 'failing', total: 3, passed: 2, pending: 0, failing: [{ name: 'e2e' }] as never } }
    const view = prMergeView(failing)!
    expect(view.lines[0]).toStrictEqual({ tone: 'warn', text: '1 项检查失败：e2e' })
    expect(view.blockers).toEqual([])
    expect(view.waitForChecks).toBe(false)
  })

  it('says a failure and what still runs as the PR row does, and waits while a required check runs', () => {
    const auto = { autoMergeAllowed: true, deleteBranchOnMerge: false, methods: ['squash'] as PrDetails['repo']['methods'], defaultMethod: 'squash' as const }
    const checks = { state: 'failing' as const, total: 3, passed: 1, pending: 1, failing: [{ name: 'e2e', url: null }] }
    const running = status({ required: { total: 2, failing: [], pending: 1 }, repo: auto })
    running.pr = { ...running.pr!, checks: checks as never }
    const view = prMergeView(running)!
    expect(view.lines[0]).toStrictEqual({ tone: 'warn', text: prChecksText(running.pr.checks) })
    expect(view).toMatchObject({ waitForChecks: true, blockers: [] })
  })

  it('marks a failed required check as an error, in the PR row’s words, and blocks', () => {
    const failed = status({ required: { total: 3, failing: ['test'], pending: 0 } })
    failed.pr = { ...failed.pr!, checks: { state: 'failing', total: 3, passed: 2, pending: 0, failing: [{ name: 'test' }] as never } }
    const view = prMergeView(failed)!
    expect(view.lines[0]).toStrictEqual({ tone: 'error', text: prChecksText(failed.pr.checks) })
    expect(view.blockers).toEqual(['必需的检查没通过'])
  })

  it('blocks 检查通过后合并 when the repository has auto-merge off: Wavi does not wait itself', () => {
    const off = '仓库没开 auto-merge：在 GitHub 设置里打开后才能检查通过后合并'
    expect(prMergeView(status({ required: { total: 3, failing: [], pending: 2 } }))).toMatchObject({ waitForChecks: true, blockers: [off] })
    expect(prMergeView(status({}, { local: { head: 'b'.repeat(40), remoteAhead: false } }))).toMatchObject({ waitForChecks: true, blockers: [off] })
    expect(prMergeView(status())!.blockers).toEqual([])
  })

  it('blocks failing required checks, commits that are not local, conflicts, drafts and a queued PR', () => {
    expect(prMergeView(status({ required: { total: 3, failing: ['test'], pending: 0 } }))!.blockers).toEqual(['必需的检查没通过'])
    expect(prMergeView(status({}, { local: { head: 'b'.repeat(40), remoteAhead: true } }))!.blockers).toEqual(['PR 上有本地没有的提交'])
    expect(prMergeView(status({ mergeState: 'dirty' }))!.blockers).toEqual(['和基线冲突'])
    const draft = status()
    draft.pr = { ...draft.pr!, state: 'draft' }
    expect(prMergeView(draft)!.blockers[0]).toContain('草稿')
    expect(prMergeView(status({ inMergeQueue: true }))!.blockers).toEqual(['已经在合并队列里'])
  })

  it('needs the PR details', () => {
    const bare = status()
    bare.pr = { ...bare.pr!, details: undefined }
    expect(prMergeView(bare)).toBeNull()
  })
})

// 合并后自动归档 archives once the chain reaches 归档 (pull-requests/auto-archive.ts); the PR merge sheet has no archive
// switch or archive step of its own, and no 合并前审阅.
describe('the PR merge sheet', () => {
  it('neither archives nor starts a review of its own', () => {
    const source = sheetSource.replace(/^\s*\/\/.*$/gm, '')
    expect(source).toContain('合并后删除远程分支')
    expect(source).not.toMatch(/归档|archiveWorktree|afterMerge|beforeMerge|startBackgroundReview/)
  })
})
