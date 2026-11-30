// Which worktrees the conflict radar watches, and what 让 agent rebase puts into the agent's input line (not sent; the
// user reads it and presses Enter, PRD §2 / §6.9): the base moved, how far behind the branch is, which files will
// conflict, and how to rebase without an editor.
import type { RadarMark, RadarTarget, RadarWorktree } from '@shared/conflict-radar'
import type { MergeConflict } from '@shared/git-merge'
import { defineMessages, pick } from '@shared/i18n'
import type { Project, Session, Worktree } from '@shared/types'
import { conflictReason, rebaseInstruction } from '@shared/git-button'

const M = defineMessages({
  zh: {
    listSeparator: '、',
    fileReason: (path: string, reason: string) => `${path}（${reason}）`,
    conflictWith: (name: string) => `和 ${name} 冲突`,
    willConflictWith: (name: string, reasons: string) => `和 ${name} 会冲突：\n${reasons}`,
    mergeWillConflict: (base: string, reasons: string) => `合并到 ${base} 会冲突：\n${reasons}`,
    baseMoved: (base: string, behind: number) => `${base} 已前进，落后 ${behind} 个提交`,
    uncommitted: '含未提交的改动',
    uncommittedTitle: '冲突检查包括还没提交的改动'
  },
  en: {
    listSeparator: ', ',
    fileReason: (path: string, reason: string) => `${path} (${reason})`,
    conflictWith: (name: string) => `Conflicts with ${name}`,
    willConflictWith: (name: string, reasons: string) => `Will conflict with ${name}:\n${reasons}`,
    mergeWillConflict: (base: string, reasons: string) => `Merging into ${base} will conflict:\n${reasons}`,
    baseMoved: (base: string, behind: number) => `${base} moved on, ${behind} ${behind === 1 ? 'commit' : 'commits'} behind`,
    uncommitted: 'Includes uncommitted changes',
    uncommittedTitle: 'The conflict check includes changes not yet committed'
  }
})

/** 让 agent rebase: the shared instruction (src/shared/ship-chain.ts), which the merge chain's 同步 hand-off builds on. */
export function rebasePrompt(self: Pick<RadarWorktree, 'base' | 'branch' | 'behind' | 'baseConflicts' | 'uncommitted'>): string {
  return rebaseInstruction({ base: self.base, branch: self.branch, behind: self.behind, conflicts: self.baseConflicts, uncommitted: self.uncommitted })
}

/**
 * The active worktrees: not archived, with at least one session (pure). `stamp` is the latest turn end of their
 * sessions, so main looks at uncommitted files again when an agent finishes a turn.
 */
export function radarTargets(state: { projects: readonly Project[]; worktrees: readonly Worktree[]; sessions: readonly Session[] }): RadarTarget[] {
  const roots = new Map(state.projects.map((p) => [p.id, p.rootPath]))
  const stamps = new Map<string, number>()
  for (const session of state.sessions) stamps.set(session.worktreeId, Math.max(stamps.get(session.worktreeId) ?? 0, session.finishedAt ?? 0))
  const targets: RadarTarget[] = []
  for (const worktree of state.worktrees) {
    const root = roots.get(worktree.projectId)
    const stamp = stamps.get(worktree.id)
    if (root && stamp !== undefined && !worktree.archived) targets.push({ root, worktree: worktree.path, stamp })
  }
  return targets
}

/** One detail line of a mark in the Worktree view (Figma 85B″): the text, then the files in the mono face. */
export interface RadarDetailLine {
  text: string
  files: string
  /** Hover: each file with why it conflicts. */
  title: string
}

/** The Worktree view's detail lines for a mark: one per conflicting worktree, one for the base, one for a moved base. */
export function radarDetailLines(mark: RadarMark): RadarDetailLine[] {
  const m = pick(M)
  const files = (conflicts: readonly MergeConflict[]): string => conflicts.map((c) => c.path).join(m.listSeparator)
  const reasons = (conflicts: readonly MergeConflict[]): string => conflicts.map((c) => m.fileReason(c.path, conflictReason(c))).join('\n')
  const lines: RadarDetailLine[] = mark.pairs.map((pair) => ({
    text: m.conflictWith(pair.name),
    files: files(pair.conflicts),
    title: m.willConflictWith(pair.name, reasons(pair.conflicts))
  }))
  const { self } = mark
  if (self.baseConflicts.length > 0) {
    lines.push({ text: m.conflictWith(self.base), files: files(self.baseConflicts), title: m.mergeWillConflict(self.base, reasons(self.baseConflicts)) })
  }
  if (self.behind > 0 && (self.baseMoved || self.baseConflicts.length > 0)) {
    const text = m.baseMoved(self.base, self.behind)
    lines.push({ text, files: '', title: text })
  }
  if (lines.length > 0 && self.uncommitted) lines.push({ text: m.uncommitted, files: '', title: m.uncommittedTitle })
  return lines
}
