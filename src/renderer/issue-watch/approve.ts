// 批准 (PRD F26): the git button's primary while a claimed issue waits takes an issue the session handled to the base —
// 合并到基线 (squash, its message ending with `Closes #n`) and then 推送 of the base. Both are the git button's own steps (git-actions/run.ts), so a step that stops (a conflict, a
// refused push, a busy base) says why under the button and goes on from there as any other; the record is
// 已合并 only when the push went through.
import type { IssueRecord } from '@shared/issue-watch'
import { defineMessages, pick } from '@shared/i18n'
import type { SessionId } from '@shared/types'
import { gitPlace, readGit, type GitPlace } from '../git-actions/facts'
import { runGitStep } from '../git-actions/run'
import { endApproval, noteApproved, showToast, startApproval } from '../git-actions/runs'

const M = defineMessages({
  zh: {
    projectGone: '这个 worktree 不在工作区里',
    busy: '正在合并或推送',
    notGit: '读不到改动',
    checking: '还在检查这个 worktree',
    mergeStopped: '合并没有完成',
    pushStopped: '合并好了，推送没有完成'
  },
  en: {
    projectGone: 'This worktree is not in the workspace',
    busy: 'A merge or push is already running',
    notGit: "Couldn't read the changes",
    checking: 'Still checking this worktree',
    mergeStopped: "The merge didn't finish",
    pushStopped: "Merged, but the push didn't finish"
  }
})

export type ApprovalResult = { ok: true } | { ok: false; message: string }

/** 批准: 合并 (closing the issue) then 推送 of the base. Resolves 完成 only when both went through. */
export async function approveIssue(record: IssueRecord, worktreePath: string, sessionId: SessionId): Promise<ApprovalResult> {
  // What stops 批准 before any step runs is said under the button; a step that stops has said why there itself.
  const fail = (message: string): ApprovalResult => {
    showToast(worktreePath, { ok: false, text: message, detail: null })
    return { ok: false, message }
  }
  const place = gitPlace(worktreePath)
  if (!place) return fail(pick(M).projectGone)
  const path = place.worktree.path
  // One chain at a time: a second click while it runs says so and starts nothing.
  if (!startApproval(path, record.number)) return fail(pick(M).busy)
  try {
    return await mergeAndPush(record, place, sessionId, fail)
  } finally {
    endApproval(path)
  }
}

async function mergeAndPush(record: IssueRecord, place: GitPlace, sessionId: SessionId, fail: (message: string) => ApprovalResult): Promise<ApprovalResult> {
  const path = place.worktree.path
  const before = await readGit(place)
  if (!before) return fail(pick(M).notGit)
  const preflight = before.preflight
  if (!preflight?.ok) return fail(preflight?.message ?? pick(M).checking)
  const commits = preflight.ahead
  const merged = await runGitStep(path, 'merge', { openIn: sessionId, closes: record.number })
  if (!merged?.ok) return { ok: false, message: pick(M).mergeStopped }
  noteApproved(record.key)
  // The merge moves the branch to the squash commit: the base's new tip, which 推送 sends too.
  const after = await window.tr.ship.preflight({ root: place.project.rootPath, worktree: path }).catch(() => null)
  const tip = after?.ok ? after.head : null
  if (tip) await window.tr.issueWatch.report({ key: record.key, type: 'approved', merge: tip, commits }).catch(() => {})
  const pushed = await runGitStep(path, 'push-base', { openIn: sessionId })
  if (!pushed?.ok) return { ok: false, message: pick(M).pushStopped }
  await window.tr.issueWatch.report({ key: record.key, type: 'merged' }).catch(() => {})
  return { ok: true }
}
