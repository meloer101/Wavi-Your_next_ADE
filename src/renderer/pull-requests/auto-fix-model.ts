// The words for a PR's checks (the PR merge sheet's checklist), pure.
import { defineMessages, pick } from '@shared/i18n'
import { checksLabel, type ChecksSummary } from '@shared/pull-requests'

const M = defineMessages({
  zh: { checksRunning: (passed: number, total: number, pending: number) => `检查 ${passed}/${total} · ${pending} 项在跑` },
  en: { checksRunning: (passed: number, total: number, pending: number) => `Checks ${passed}/${total} · ${pending} running` }
})

/** "检查 2/3 · 1 项在跑", "检查通过 3/3", "2 项检查失败：test、lint", "没有检查" (Figma 29I). */
export function prChecksText(checks: ChecksSummary): string {
  return checks.state === 'pending' ? pick(M).checksRunning(checks.passed, checks.total, checks.pending) : checksLabel(checks)
}
