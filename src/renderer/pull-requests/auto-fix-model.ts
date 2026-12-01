// The words of a PR's line (Figma 29I / 29R), pure: its checks, its state and the facts after them.
import { defineMessages, pick } from '@shared/i18n'
import { checksLabel, type ChecksSummary, type PullRequestInfo } from '@shared/pull-requests'

const M = defineMessages({
  zh: {
    conflict: '和基线冲突',
    checksRunning: (passed: number, total: number, pending: number) => `检查 ${passed}/${total} · ${pending} 项在跑`,
    reviewRequired: '需要审批',
    changesRequested: '要求修改'
  },
  en: {
    conflict: 'Conflicts with base',
    checksRunning: (passed: number, total: number, pending: number) => `Checks ${passed}/${total} · ${pending} running`,
    reviewRequired: 'Review required',
    changesRequested: 'Changes requested'
  }
})

/** "检查 2/3 · 1 项在跑", "检查通过 3/3", "2 项检查失败：test、lint", "没有检查" (Figma 29I). */
export function prChecksText(checks: ChecksSummary): string {
  return checks.state === 'pending' ? pick(M).checksRunning(checks.passed, checks.total, checks.pending) : checksLabel(checks)
}

/**
 * The PR line's parts (Figma 29I / 29J): `PR #12`, its state, the checks (`checks` is that part's index; the checks
 * mark goes before it), then review and merge state.
 */
export function prLineParts(pr: PullRequestInfo, stateLabel: string): { parts: string[]; checks: number } {
  const m = pick(M)
  const live = pr.state === 'open' || pr.state === 'draft'
  const parts = [`PR #${pr.number}`, stateLabel]
  if (!live) return { parts, checks: -1 }
  parts.push(prChecksText(pr.checks))
  const details = pr.details
  if (details) {
    if (details.reviewDecision === 'review-required') parts.push(m.reviewRequired)
    else if (details.reviewDecision === 'changes-requested') parts.push(m.changesRequested)
    if (details.mergeState === 'dirty') parts.push(m.conflict)
  }
  return { parts, checks: 2 }
}

/**
 * The ship zone's two lines for a PR (Figma 29R): the headline is what the checks say — or, with no checks or a PR that
 * is no longer open, its state; the facts are the rest (草稿, review, conflicts). `PR #12` itself is the link at the end
 * of the headline, so it is in neither.
 */
export function prHeadline(pr: PullRequestInfo, stateLabel: string): { headline: string; facts: string[] } {
  const { parts, checks } = prLineParts(pr, stateLabel)
  if (checks < 0 || pr.checks.state === 'none') return { headline: stateLabel, facts: parts.slice(checks < 0 ? 2 : 3) }
  return { headline: parts[checks]!, facts: [...(pr.state === 'draft' ? [stateLabel] : []), ...parts.slice(checks + 1)] }
}
