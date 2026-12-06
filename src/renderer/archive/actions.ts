// Archiving and restoring a worktree (PRD F15, Figma 16D). Archive: stop the worktree's sessions (their screens are
// kept), run the repository's `archive` script after the usual approval, keep the worktree's state on a private ref,
// then fold it out of every list. Restore: main brings the folder back only if it is gone; the records come back and
// the agents resume their conversations on first view.
import { archiveBlocker, newArchiveId, sessionIdsToStop, shouldRunArchiveScript } from '@shared/archive'
import { defineMessages, pick } from '@shared/i18n'
import type { WorktreeId } from '@shared/types'
import { useWorkspace } from '../state/workspace'
import { disposeTerminal } from '../terminal/registry'
import { forgetLiveSessions } from '../terminal/live-sessions'
import { closeWorktreeTabs } from '../panels/terminal/actions'

const M = defineMessages({
  zh: {
    needsApproval: '这个仓库的 archive 脚本要先在 Mac 上批准一次',
    scriptDidNotRun: 'archive 脚本没能运行',
    scriptFailed: (code: number) => `archive 脚本没通过（退出码 ${code}）`,
    snapshotFailed: (message: string) => `没能记下工作区：${message}`,
    archiveGone: '这个归档已经不在了'
  },
  en: {
    needsApproval: "This repository's archive script must be approved once on the Mac first",
    scriptDidNotRun: 'The archive script could not run',
    scriptFailed: (code: number) => `The archive script failed (exit code ${code})`,
    snapshotFailed: (message: string) => `Couldn't save the worktree: ${message}`,
    archiveGone: 'This archive no longer exists'
  }
})

export interface ArchiveTarget {
  /** The project's root (main only accepts workspace project roots). */
  root: string
  worktreePath: string
  /** Workspace records at that path: their sessions stop and they fold away together. */
  worktreeIds: WorktreeId[]
  branch: string
  isMain: boolean
}

export type ArchiveOutcome =
  | { ok: true }
  | { ok: false; stage: 'blocked' | 'snapshot'; message: string }
  /** The archive script exited non-zero: the caller may archive anyway (`ignoreScriptFailure`). */
  | { ok: false; stage: 'script'; message: string; output: string }

export type ArchiveStep = 'stopping' | 'script' | 'snapshot'

/** The archive target for a workspace worktree record (every record at the same path goes with it). */
export function archiveTargetFor(worktreeId: WorktreeId): ArchiveTarget | null {
  const state = useWorkspace.getState()
  const worktree = state.worktrees.find((w) => w.id === worktreeId)
  const project = worktree && state.projects.find((p) => p.id === worktree.projectId)
  if (!worktree || !project) return null
  const ids = state.worktrees.filter((w) => w.projectId === worktree.projectId && w.path === worktree.path).map((w) => w.id)
  return { root: project.rootPath, worktreePath: worktree.path, worktreeIds: ids, branch: worktree.branch, isMain: worktree.isMain }
}

export function blockerFor(target: ArchiveTarget): string | null {
  const ids = new Set(target.worktreeIds)
  return archiveBlocker(
    useWorkspace.getState().sessions.filter((s) => ids.has(s.worktreeId)),
    target.isMain
  )
}

export async function archiveWorktree(
  target: ArchiveTarget,
  options: { ignoreScriptFailure?: boolean; onStep?: (step: ArchiveStep) => void; unattended?: boolean } = {}
): Promise<ArchiveOutcome> {
  const blocker = blockerFor(target)
  if (blocker) return { ok: false, stage: 'blocked', message: blocker }
  // Nobody at the Mac (the phone archives, PRD F22): an archive script that still needs its approval dialog stops here,
  // before anything is stopped.
  if (options.unattended) {
    const scripts = await window.tr.repoScripts.get(target.worktreePath).catch(() => null)
    if (scripts?.scripts.archive !== undefined && !scripts.approved) return { ok: false, stage: 'blocked', message: pick(M).needsApproval }
  }

  options.onStep?.('stopping')
  const sessionIds = sessionIdsToStop(useWorkspace.getState().sessions, target.worktreeIds)
  // Kept screens (no `forget`): restoring paints them before the agent resumes.
  for (const id of sessionIds) disposeTerminal(id, false)
  // A GUI session's agent process (PRD F23); restoring reopens its conversation by id.
  const gui = new Set(useWorkspace.getState().sessions.filter((s) => s.ui === 'gui').map((s) => s.id))
  await Promise.all(sessionIds.filter((id) => gui.has(id)).map((id) => window.tr.gui.stop(id).catch(() => {})))
  forgetLiveSessions(sessionIds)
  // The right panel's 终端 shells end before the archive script runs in their folder.
  await closeWorktreeTabs(target.worktreeIds)

  options.onStep?.('script')
  const info = await window.tr.repoScripts.get(target.worktreePath).catch(() => null)
  if (info?.scripts.archive !== undefined) {
    const approval = await window.tr.repoScripts.approve(target.worktreePath, 'archive')
    if (shouldRunArchiveScript(approval)) {
      const result = await window.tr.repoScripts.run(target.worktreePath, 'archive')
      if (result.code !== 0 && !options.ignoreScriptFailure) {
        return {
          ok: false,
          stage: 'script',
          message: result.code === null ? pick(M).scriptDidNotRun : pick(M).scriptFailed(result.code),
          output: result.output.trim()
        }
      }
    }
  }

  options.onStep?.('snapshot')
  const id = newArchiveId(Date.now(), Math.random())
  const saved = await window.tr.archive.capture(target.root, target.worktreePath, id)
  if (!saved.ok) return { ok: false, stage: 'snapshot', message: pick(M).snapshotFailed(saved.message) }
  useWorkspace.getState().archiveWorktrees(target.worktreeIds, { id, at: Date.now(), commit: saved.commit, dirty: saved.dirty })
  return { ok: true }
}

/** ⌘K 历史: brings an archived worktree back and selects its first session. Rejects with a user-facing message. */
export async function restoreArchivedWorktree(worktreeId: WorktreeId): Promise<void> {
  const state = useWorkspace.getState()
  const worktree = state.worktrees.find((w) => w.id === worktreeId)
  const project = worktree && state.projects.find((p) => p.id === worktree.projectId)
  if (!worktree?.archived || !project) throw new Error(pick(M).archiveGone)
  const result = await window.tr.archive.restore({ root: project.rootPath, worktree: worktree.path, branch: worktree.branch, id: worktree.archived.id })
  if (!result.ok) throw new Error(result.message)
  const ids = useWorkspace
    .getState()
    .worktrees.filter((w) => w.projectId === worktree.projectId && w.path === worktree.path && w.archived)
    .map((w) => w.id)
  forgetLiveSessions(sessionIdsToStop(useWorkspace.getState().sessions, ids))
  useWorkspace.getState().unarchiveWorktrees(ids)
}
