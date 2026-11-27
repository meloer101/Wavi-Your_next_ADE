// Sending and discarding a worktree's review comments (PRD F5). Sending puts one prompt into the agent's input line
// and leaves Enter to the user (PRD §2: Wavi never spends tokens on its own); the comments are cleared once it is there.
import { commentPicked, reviewPrompt } from '@shared/review-comments'
import type { Session, Worktree } from '@shared/types'
import { defineMessages, pick } from '@shared/i18n'
import { ensureAgentUp } from '../../lifecycle/agent-up'
import { insertIntoTerminal } from '../../session-io'
import { commentsOf, removeComments } from '../../state/review-comments'
import { useWorkspace, showSessionKeepingPanel } from '../../state/workspace'
import { agentSessionFor } from '../merge/model'

const M = defineMessages({
  zh: {
    discard: (count: number) => `放弃 ${count} 条评论？`,
    detail: '还没发给 agent 的评论会被删除。',
    confirm: '放弃'
  },
  en: {
    discard: (count: number) => `Discard ${count} ${count === 1 ? 'comment' : 'comments'}?`,
    detail: "Comments not yet sent to the agent will be deleted.",
    confirm: 'Discard'
  }
})

/** The agent session comments go to: the active one when it is in the worktree, else its first agent session. */
export function commentTarget(worktree: Pick<Worktree, 'projectId' | 'path'>, sessions: readonly Session[], worktrees: readonly Worktree[], activeId: string | null): Session | null {
  const ids = new Set(worktrees.filter((w) => w.projectId === worktree.projectId && w.path === worktree.path).map((w) => w.id))
  return agentSessionFor(
    sessions.filter((s) => ids.has(s.worktreeId)),
    activeId
  )
}

/** The user's own comments: review findings live in the review block and are sent from there (PRD F13 v1.78). */
export const userComments = (root: string) => commentsOf(root).filter((c) => c.origin !== 'review')

/** The comments the footer's 发给 … sends: the user's own (always picked). */
export const pickedComments = (root: string) => userComments(root).filter(commentPicked)

/** One prompt into the agent's input line: the worktree's ticked comments. Sent comments go. */
export async function sendComments(root: string, target: Session): Promise<void> {
  const comments = pickedComments(root)
  if (comments.length === 0) return
  showSessionKeepingPanel(target.id)
  await ensureAgentUp(target.id)
  await insertIntoTerminal(target.id, reviewPrompt(comments))
  // Review comments that were not ticked stay for later.
  removeComments(root, new Set(comments.map((c) => c.id)))
  useWorkspace.getState().requestTerminalFocus()
}

export async function discardComments(root: string): Promise<void> {
  const mine = userComments(root)
  const count = mine.length
  if (count === 0) return
  const m = pick(M)
  const confirmed = await window.tr.ui.confirm({
    message: m.discard(count),
    detail: m.detail,
    confirmLabel: m.confirm,
    destructive: true
  })
  if (confirmed) removeComments(root, new Set(mine.map((c) => c.id)))
}
