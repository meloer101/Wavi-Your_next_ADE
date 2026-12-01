import { describe, expect, it } from 'vitest'
import type { PrDetails, PullRequestInfo } from '@shared/pull-requests'
import { prChecksText, prHeadline, prLineParts } from './auto-fix-model'

const details = (over: Partial<PrDetails> = {}): PrDetails => ({
  id: 'PR_1',
  headOid: 'a'.repeat(40),
  reviewDecision: null,
  mergeState: 'clean',
  inMergeQueue: false,
  autoMerge: null,
  required: { total: 1, failing: [], pending: 0 },
  threads: [],
  notes: [],
  repo: { autoMergeAllowed: true, deleteBranchOnMerge: false, methods: ['squash'], defaultMethod: 'squash' },
  viewer: 'jacob',
  ...over
})

const pr = (over: Partial<PrDetails> = {}, checks: Partial<PullRequestInfo['checks']> = {}): PullRequestInfo => ({
  number: 7,
  state: 'open',
  url: 'https://github.com/a/b/pull/7',
  title: 't',
  checks: { state: 'passing', total: 1, passed: 1, pending: 0, failing: [], ...checks },
  details: details(over)
})

describe('the PR line (Figma 29I / 29R)', () => {
  it('writes its parts', () => {
    const running = pr({}, { state: 'pending', total: 3, passed: 2, pending: 1 })
    expect(prChecksText(running.checks)).toBe('检查 2/3 · 1 项在跑')
    expect(prLineParts(running, '已打开')).toEqual({ parts: ['PR #7', '已打开', '检查 2/3 · 1 项在跑'], checks: 2 })
    expect(prLineParts(pr({ reviewDecision: 'review-required', mergeState: 'dirty' }), '已打开').parts).toEqual(['PR #7', '已打开', '检查通过 1/1', '需要审批', '和基线冲突'])
    expect(prLineParts({ ...pr(), state: 'merged' }, '已合并')).toEqual({ parts: ['PR #7', '已合并'], checks: -1 })
  })

  it('splits into the headline (checks) and the facts', () => {
    const failing = pr({ reviewDecision: 'changes-requested' }, { state: 'failing', total: 1, passed: 0, failing: [{ name: 'check', runId: null, jobId: null }] })
    expect(prHeadline(failing, '已打开')).toEqual({ headline: '1 项检查失败：check', facts: ['要求修改'] })
    expect(prHeadline({ ...pr(), state: 'merged' }, '已合并')).toEqual({ headline: '已合并', facts: [] })
    expect(prHeadline({ ...failing, state: 'draft' }, '草稿').facts).toEqual(['草稿', '要求修改'])
  })
})
