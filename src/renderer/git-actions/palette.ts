// ⌘K's Git group (PRD F16 v1.257): the same operations as the git button's ⌄ menu, those that can run now, plus
// 审阅全部改动 when the built-in review can read the branch.
import type { GitButtonState, GitStepId } from '@shared/git-button'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: { files: (n: number) => `${n} 个文件`, reviewAll: '审阅全部改动' },
  en: { files: (n: number) => (n === 1 ? '1 file' : `${n} files`), reviewAll: 'Review all changes' }
})

export type PaletteGitCommand = GitStepId | 'review'

export interface PaletteGitAction {
  command: PaletteGitCommand
  label: string
  /** The row's second line: what it acts on. */
  detail: string
  /** The button's next step, which ⇧⌘M runs: the row shows ⇧⌘M. */
  primary: boolean
}

export interface PaletteGitFacts {
  /** Ticked 未提交 files. */
  ticked: number
  branch: string
  remote: string | null
  /** Files 审阅全部改动 would read; null: the review is not offered. */
  reviewFiles: number | null
}

export function paletteGitActions(state: GitButtonState, facts: PaletteGitFacts): PaletteGitAction[] {
  const m = pick(M)
  const primary = state.primary
  // The diverged branch's step is not a menu row: it leads the group.
  const steps = [...(primary?.id === 'merge-remote' ? [primary] : []), ...state.menu.flat()]
  const out: PaletteGitAction[] = steps
    .filter((s) => s.blocker === null)
    .map((s) => {
      const count = s.count ? `${s.count.way === 'up' ? '↑' : '↓'}${s.count.n}` : ''
      const detail =
        s.id === 'commit'
          ? m.files(facts.ticked)
          : s.id === 'push'
            ? facts.remote ? `${facts.branch} → ${facts.remote}` : facts.branch
            : count
      return { command: s.id, label: s.label, detail, primary: primary?.id === s.id }
    })
  if (facts.reviewFiles !== null && facts.reviewFiles > 0) out.push({ command: 'review', label: m.reviewAll, detail: m.files(facts.reviewFiles), primary: false })
  return out
}
