// 批准 (PRD F26 / Figma 102B3): the report block's one primary takes an issue the session handled to the base —
// 合并到基线 (squash, its message ending with `Closes #n`) and then 推送 of the base, with the pre-push review (F13) when
// its switch is on. Both are the git button's own steps (git-actions/run.ts), so a step that stops (a conflict, a review
// at P0 / P1, a refused push, a busy base) is said under the button and goes on from there as any other; the record is
// 已合并 only when the push went through.
import type { IssueRecord } from '@shared/issue-watch'
import { defineMessages, pick } from '@shared/i18n'
import type { SessionId } from '@shared/types'
import { gitPlace, readGit } from '../git-actions/facts'
import { gitRunning, runGitStep } from '../git-actions/run'
import { setPrNotice } from '../pull-requests/store'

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
  const fail = (message: string): ApprovalResult => {
    // Said where the user clicked (Git · 变更's notice line); the button's own line says why.
    setPrNotice(worktreePath, { tone: 'error', text: message })
    return { ok: false, message }
  }
  const place = gitPlace(worktreePath)
  if (!place) return fail(pick(M).projectGone)
  const path = place.worktree.path
  if (gitRunning(path)) return fail(pick(M).busy)
  const before = await readGit(place)
  if (!before) return fail(pick(M).notGit)
  const preflight = before.preflight
  if (!preflight?.ok) return fail(preflight?.message ?? pick(M).checking)
  const commits = preflight.ahead
  const review = (await window.tr.settings.get()).review.beforePush
  const merged = await runGitStep(path, 'merge', { openIn: sessionId, closes: record.number })
  if (!merged?.ok) return fail(pick(M).mergeStopped)
  // The merge moves the branch to the squash commit: the base's new tip, which 推送 sends too.
  const after = await window.tr.ship.preflight({ root: place.project.rootPath, worktree: path }).catch(() => null)
  const tip = after?.ok ? after.head : null
  if (tip) await window.tr.issueWatch.report({ key: record.key, type: 'approved', merge: tip, commits, review }).catch(() => {})
  const pushed = await runGitStep(path, 'push-base', { openIn: sessionId })
  if (!pushed?.ok) return fail(pick(M).pushStopped)
  await window.tr.issueWatch.report({ key: record.key, type: 'merged' }).catch(() => {})
  // No notice: the three steps say what happened (Figma 102B4 keeps only them and 归档).
  return { ok: true }
}
