// Worktree view (PRD F17, Figma 13C / 85B″): the project's git worktrees joined with the workspace's sessions, grouped
// into the working list, 可清理 (bulk) and 没有会话 (one by one), plus the delete guard. Pure; WorktreeView renders it.
import type { GitWorktreeInfo, GitWorktreeListing } from '@shared/git-worktrees'
import { isActiveStatus } from '@shared/lifecycle'
import { compareByUrgency } from '@shared/session-status'
import type { AgentKind, Session, SessionStatus, Worktree, WorktreeId } from '@shared/types'
import { defineMessages, pick } from '@shared/i18n'
import { rangeBetween, togglePicked } from '@shared/batch-actions'
import { formatElapsed } from '../../sidebar/format-elapsed'

const M = defineMessages({
  zh: {
    noCommit: '无提交',
    merged: '已合并',
    main: '主目录',
    rebasing: '变基中',
    detachedUnreachable: (count: number) => `分离的 HEAD · ${count} 个提交不在分支上`,
    detached: '分离的 HEAD',
    locked: '已锁定',
    folderGone: '文件夹已不在',
    mainBlocked: '主目录不能删除',
    activeSession: '有会话正在运行或等你处理，先结束它',
    notDetailed: '还没读完它的状态，稍后再试',
    lockedBlocked: '已被 git worktree lock 锁定',
    rebasingBlocked: '正在变基，先完成或中止',
    dirtyUnknown: '无法确认有没有未提交的改动',
    dirty: (count: number) => `有 ${count} 个未提交的改动，先提交或丢弃`,
    unreachableUnknown: '无法确认它的提交是否都在分支上',
    unreachable: (count: number) => `有 ${count} 个提交不在任何分支上，先给它建一个分支`,
    hasSession: '有会话',
    branchKept: (branch: string) => `分支 ${branch} 保留`,
    commitsElsewhere: '它的提交都已在其他分支上',
    basedOn: (base: string) => `基于 ${base}`,
    mergedInto: (base: string) => `已合并到 ${base}`,
    commitsOffBranch: (count: number) => `${count} 个提交不在任何分支上`,
    uncommittedFiles: (count: number) => `未提交 ${count} 个文件`,
    filesLeft: (count: number) => `还有 ${count} 个`,
    cannotReadChanges: '无法读取未提交的改动'
  },
  en: {
    noCommit: 'no commits',
    merged: 'Merged',
    main: 'main folder',
    rebasing: 'rebasing',
    detachedUnreachable: (count: number) => `detached HEAD · ${count} ${count === 1 ? 'commit' : 'commits'} not on a branch`,
    detached: 'detached HEAD',
    locked: 'locked',
    folderGone: 'folder is gone',
    mainBlocked: "The main folder can't be deleted",
    activeSession: 'A session is running or needs you. End it first',
    notDetailed: "Its state hasn't been read yet. Try again in a moment",
    lockedBlocked: 'Locked with git worktree lock',
    rebasingBlocked: 'Rebasing. Finish or abort it first',
    dirtyUnknown: "Can't tell whether there are uncommitted changes",
    dirty: (count: number) => `${count} uncommitted ${count === 1 ? 'change' : 'changes'}. Commit or discard first`,
    unreachableUnknown: "Can't tell whether all its commits are on a branch",
    unreachable: (count: number) => `${count} ${count === 1 ? 'commit is' : 'commits are'} not on any branch. Create a branch for ${count === 1 ? 'it' : 'them'} first`,
    hasSession: 'Has a session',
    branchKept: (branch: string) => `Branch ${branch} is kept`,
    commitsElsewhere: 'Its commits are all on other branches',
    basedOn: (base: string) => `based on ${base}`,
    mergedInto: (base: string) => `merged into ${base}`,
    commitsOffBranch: (count: number) => `${count} ${count === 1 ? 'commit is' : 'commits are'} not on any branch`,
    uncommittedFiles: (count: number) => `${count} uncommitted ${count === 1 ? 'file' : 'files'}`,
    filesLeft: (count: number) => `${count} more`,
    cannotReadChanges: "Can't read the uncommitted changes"
  }
})

export interface WorktreeRow {
  /** Resolved path: stable identity across refreshes. */
  key: string
  info: GitWorktreeInfo
  /** Branch (the one being rebased, during a rebase), or the short commit when detached. */
  name: string
  /** Sessions in this worktree, most urgent first. */
  sessions: Session[]
  /** Status of the most urgent session; null when the worktree has none. */
  status: SessionStatus | null
  /** The workspace's records for this folder. */
  worktreeIds: WorktreeId[]
  /** Path new sessions should use: the workspace's spelling when known, else git's. */
  openPath: string
  /** What the row is called: the most urgent session's title, else the branch (Figma 85B″). */
  title: string
  /** Shown after the title, quieter: the branch and what is odd about the checkout; '' when the title already is it. */
  where: string
  /** Agent of the most urgent session, drawn before `where`; null without a session. */
  agent: AgentKind | null
  /** `+N −M` uncommitted, '' when clean, '?' when git could not tell. */
  diff: string
  /** `↑N` commits of its own, 已合并 once they are all in the base (not in 可清理, which says it), '' otherwise. */
  ahead: string
}

export interface WorktreeGroups {
  /** The main checkout and every worktree that has a session. */
  working: WorktreeRow[]
  /**
   * No session, merged into the base or the folder is gone, and deleting it is not refused: 清理 removes these in one
   * go, so the group's count is what 全部清理 will delete (v1.217).
   */
  cleanable: WorktreeRow[]
  /** No session, but either not merged or deleting it would be refused: deleted one by one from 更多, never in bulk. */
  idle: WorktreeRow[]
}

export function shortSha(sha: string | null): string {
  return sha ? sha.slice(0, 7) : pick(M).noCommit
}

/** `/Users/me/x` → `~/x`. */
export function tildePath(path: string, home: string): string {
  const h = home.replace(/\/+$/, '')
  if (!h) return path
  if (path === h) return '~'
  return path.startsWith(`${h}/`) ? `~${path.slice(h.length)}` : path
}

export function formatDiff(info: Pick<GitWorktreeInfo, 'added' | 'removed' | 'dirtyCount'>): string {
  if (info.dirtyCount === null) return '?'
  return info.dirtyCount > 0 || info.added > 0 || info.removed > 0 ? `+${info.added} −${info.removed}` : ''
}

/** Commits of its own: `↑N`; 已合并 once they are all in the base; nothing at 0 or without a base. Behind is left out. */
export function formatAhead(info: Pick<GitWorktreeInfo, 'ahead' | 'merged' | 'base'>): string {
  if (info.merged && info.base) return pick(M).merged
  return info.ahead ? `↑${info.ahead}` : ''
}

/** What is odd about the checkout, said after its branch: main, a rebase, a detached HEAD, a lock, a missing folder. */
function checkoutNotes(info: GitWorktreeInfo): string[] {
  const m = pick(M)
  const notes: string[] = []
  if (info.isMain) notes.push(m.main)
  if (info.rebasing) notes.push(m.rebasing)
  else if (info.branch === null) notes.push(info.unreachableCommits ? m.detachedUnreachable(info.unreachableCommits) : m.detached)
  if (info.locked) notes.push(m.locked)
  if (info.prunable !== null) notes.push(m.folderGone)
  return notes
}

/** Title and the quieter text after it (Figma 85B″): a session's title is followed by the branch; else the branch leads. */
export function rowLabels(name: string, sessions: readonly Session[], info: GitWorktreeInfo): { title: string; where: string } {
  const notes = checkoutNotes(info)
  const top = sessions[0]
  if (top) return { title: top.title, where: [name, ...notes].join(' · ') }
  return { title: name, where: notes.join(' · ') }
}

/**
 * Which group a worktree goes in. Any session keeps it in the working list. 可清理 only holds what deleting would
 * really remove: merged, the folder is gone, or (v1.218) Wavi's own snapshot, and not refused by the delete guard
 * (`blocked`).
 */
export function groupOf(
  info: Pick<GitWorktreeInfo, 'isMain' | 'merged' | 'prunable' | 'snapshot'>,
  sessionCount: number,
  blocked: boolean
): keyof WorktreeGroups {
  if (info.isMain || sessionCount > 0) return 'working'
  return (info.merged || info.prunable !== null || info.snapshot) && !blocked ? 'cleanable' : 'idle'
}

/**
 * A partial listing (`only`) leaves the other worktrees undetailed: carry their previous details over, by resolved
 * path, while their HEAD is unchanged. Anything never detailed stays so, and the delete guard refuses it.
 */
export function mergeListing(previous: GitWorktreeListing | null | undefined, next: GitWorktreeListing): GitWorktreeListing {
  if (!previous || next.worktrees.every((w) => w.detailed)) return next
  const before = new Map(previous.worktrees.filter((w) => w.detailed).map((w) => [w.realPath, w]))
  return {
    ...next,
    realPaths: { ...previous.realPaths, ...next.realPaths },
    worktrees: next.worktrees.map((w) => {
      const old = w.detailed ? undefined : before.get(w.realPath)
      return old && old.head === w.head && old.branch === w.branch ? { ...old, path: w.path, isMain: w.isMain, locked: w.locked } : w
    })
  }
}

/** The workspace worktree records that are git's `info` (by resolved path). */
function recordsOf(listing: GitWorktreeListing, info: GitWorktreeInfo, worktrees: readonly Worktree[]): Worktree[] {
  return worktrees.filter((w) => (listing.realPaths[w.path] ?? w.path) === info.realPath || w.path === info.path)
}

/**
 * The branch each workspace worktree record git lists is on now (or is rebasing) — what the sidebar, header and
 * overview show. A detached checkout is left out and its record keeps its last branch: the record's branch is a git
 * ref too (archive restore recreates the worktree on it), so a short commit must never land there.
 */
export function branchesOf(listing: GitWorktreeListing, worktrees: readonly Worktree[]): Map<WorktreeId, string> {
  const branches = new Map<WorktreeId, string>()
  for (const info of listing.worktrees) {
    const branch = info.branch ?? info.rebasing
    if (branch) for (const w of recordsOf(listing, info, worktrees)) branches.set(w.id, branch)
  }
  return branches
}

/** Joins git's worktrees with the project's workspace worktrees (by resolved path) and their sessions, then groups them. */
export function buildRows(listing: GitWorktreeListing, worktrees: readonly Worktree[], sessions: readonly Session[]): WorktreeGroups {
  const groups: WorktreeGroups = { working: [], cleanable: [], idle: [] }
  for (const info of listing.worktrees) {
    const matched = recordsOf(listing, info, worktrees)
    const ids = new Set(matched.map((w) => w.id))
    const inside = sessions.filter((s) => ids.has(s.worktreeId)).sort(compareByUrgency)
    const name = info.branch ?? info.rebasing ?? shortSha(info.head)
    const group = groupOf(info, inside.length, deleteBlocker({ info, sessions: inside }) !== null)
    groups[group].push({
      key: info.realPath,
      info,
      name,
      sessions: inside,
      status: inside[0]?.status ?? null,
      worktreeIds: matched.map((w) => w.id),
      openPath: matched[0]?.path ?? info.path,
      ...rowLabels(name, inside, info),
      agent: inside[0]?.kind ?? null,
      diff: formatDiff(info),
      // In 可清理 the group already says merged.
      ahead: group === 'cleanable' && info.merged ? '' : formatAhead(info)
    })
  }
  return groups
}

/**
 * Why this worktree must not be deleted, or null when it may be (after a confirmation). Anything git could not check
 * counts as a reason: unknown is never safe. Main checks the same again before removing.
 */
export function deleteBlocker(row: Pick<WorktreeRow, 'info' | 'sessions'>): string | null {
  const { info } = row
  const m = pick(M)
  if (info.isMain) return m.mainBlocked
  if (row.sessions.some((s) => isActiveStatus(s.status))) return m.activeSession
  if (!info.detailed) return m.notDetailed
  if (info.locked) return m.lockedBlocked
  if (info.rebasing) return m.rebasingBlocked
  if (info.dirtyCount === null) return m.dirtyUnknown
  if (info.dirtyCount > 0) return m.dirty(info.dirtyCount)
  if (info.branch === null && info.head) {
    if (info.unreachableCommits === null) return m.unreachableUnknown
    if (info.unreachableCommits > 0) return m.unreachable(info.unreachableCommits)
  }
  return null
}

/**
 * Whether 更多 › 删除 worktree… may offer 丢弃并删除 (v1.218): the only thing in the way is uncommitted work, which the
 * user can choose to lose. Every other refusal stands — an unknown dirty state, the main checkout, an active session, a
 * lock, a rebase, an undetailed row, a detached HEAD with commits of its own on no branch.
 */
export function discardable(row: Pick<WorktreeRow, 'info' | 'sessions'>): boolean {
  const { dirtyCount } = row.info
  if (dirtyCount === null || dirtyCount <= 0) return false
  return deleteBlocker({ sessions: row.sessions, info: { ...row.info, dirtyCount: 0 } }) === null
}

export interface CleanupPlan {
  remove: WorktreeRow[]
  skip: { row: WorktreeRow; reason: string }[]
}

/** Which 可清理 worktrees one click of 清理 removes, and which it leaves (with the reason). Never one with a session. */
export function cleanupPlan(rows: readonly WorktreeRow[]): CleanupPlan {
  const plan: CleanupPlan = { remove: [], skip: [] }
  for (const row of rows) {
    const reason = row.sessions.length > 0 ? pick(M).hasSession : deleteBlocker(row)
    if (reason) plan.skip.push({ row, reason })
    else plan.remove.push(row)
  }
  return plan
}

/**
 * The first of `lines` that fit in `budget` characters once joined (`gap` = the separator's length), and how many
 * were left out. Main refuses a confirmation whose text is too long, so a list of any length has to be cut to fit.
 */
export function fitLines(lines: readonly string[], budget: number, gap = 1): { shown: string[]; left: number } {
  const shown: string[] = []
  let used = 0
  for (const line of lines) {
    const next = used + line.length + (shown.length > 0 ? gap : 0)
    if (next > budget) break
    shown.push(line)
    used = next
  }
  return { shown, left: lines.length - shown.length }
}

/**
 * `items` joined by `separator` in at most `budget` characters. When all of them fit they stay exactly as they are
 * (no room is reserved for a suffix that is not needed); otherwise as many as fit plus `more(left)`. Main refuses a
 * confirmation whose text is too long, so a list of any length has to be cut to fit.
 */
export function listWithin(items: readonly string[], separator: string, budget: number, more: (left: number) => string): string {
  const full = items.join(separator)
  if (full.length <= budget) return full
  // Sized for every item left out; what is drawn names the ones that really did not fit.
  const roomiest = more(items.length).length
  const { shown, left } = fitLines(items, budget - roomiest - separator.length, separator.length)
  return [...shown, ...(left > 0 ? [more(left)] : [])].join(separator)
}

/** The longest path a list line draws in full; longer ones keep their last characters, where the file name is. */
export const MAX_LISTED_PATH = 100

/** One line of the uncommitted list: `· path`, a path over the limit cut to its last characters behind `…`. */
export function uncommittedLine(file: string): string {
  return `· ${file.length > MAX_LISTED_PATH ? `…${file.slice(-(MAX_LISTED_PATH - 1))}` : file}`
}

/**
 * The uncommitted paths a 丢弃并删除 confirmation lists: as many lines as fit `budget` characters, then — whenever fewer
 * are shown than `total` — `more(left)`. `dirtyFiles` holds at most 50 paths while `dirtyCount` counts them all, and an
 * untracked folder is one entry, so the count is entries and the suffix says how many did not fit. Never longer than
 * `budget`: a suffix that cannot fit at all leaves an empty list (the caller cuts the whole detail to its own limit).
 */
export function uncommittedList(files: readonly string[], total: number, budget: number, more: (left: number) => string): string {
  const items = Math.max(total, files.length)
  const lines = files.map(uncommittedLine)
  const shown: string[] = []
  let used = 0
  for (const line of lines) {
    const left = items - (shown.length + 1)
    const suffix = left > 0 ? `\n${more(left)}` : ''
    const next = line.length + (shown.length > 0 ? 1 : 0)
    if (used + next + suffix.length > budget) break
    shown.push(line)
    used += next
  }
  const left = items - shown.length
  if (left <= 0) return shown.join('\n')
  const suffix = more(left)
  if (shown.length === 0) return suffix.length <= budget ? suffix : ''
  // The last line was added only because room for this suffix was there (it is no longer than the one reserved).
  return `${shown.join('\n')}\n${suffix}`
}

/** What deleting keeps: the branch, or (detached) nothing, since its commits are all on other branches already. */
export function keptText(info: Pick<GitWorktreeInfo, 'branch'>): string {
  return info.branch ? pick(M).branchKept(info.branch) : pick(M).commitsElsewhere
}

/** `picked` value for "the user collapsed the open row": no row is expanded, and the active session is not followed. */
export const COLLAPSED = ''

/**
 * ⇧ / ⌘ click on a worktree row (PRD v1.216): ⇧ adds every row between the anchor and the clicked one in drawn order,
 * across groups; ⌘ toggles one. Unlike the sidebar, a row that is only expanded because it holds the active session is
 * not part of it: only rows clicked here count. `never` (the main checkout) counts for a range but is never in the
 * result. Returned in drawn order; keys no longer drawn drop out.
 */
export function pickRows(input: {
  ordered: readonly string[]
  picked: readonly string[]
  anchor: string | null
  id: string
  how: 'range' | 'toggle'
  /** Rows a range may start at or span, but that can never be picked themselves. */
  never: readonly string[]
}): string[] {
  const { ordered, anchor, id, how, never } = input
  const drawn = (x: string | null): x is string => x !== null && ordered.includes(x)
  const start = input.picked.filter(drawn)
  const next = how === 'range' ? [...start, ...rangeBetween(ordered, drawn(anchor) ? anchor : null, id)] : togglePicked(start, id)
  const skip = new Set(never)
  const set = new Set(next)
  return ordered.filter((key) => set.has(key) && !skip.has(key))
}

/** The row to show expanded: the user's pick while it still exists, else the active session's worktree (unless collapsed). */
export function selectedRow(rows: readonly WorktreeRow[], picked: string | null, activeWorktreeId: WorktreeId | null): WorktreeRow | null {
  return (
    rows.find((r) => r.key === picked) ??
    (picked === COLLAPSED ? undefined : activeWorktreeId ? rows.find((r) => r.worktreeIds.includes(activeWorktreeId)) : undefined) ??
    null
  )
}

/** The files a hover card lists before it says how many more there are. */
export const CARD_FILES = 5

export interface CardSession {
  id: string
  status: SessionStatus
  kind: AgentKind
  title: string
  /** What it is doing now, else its last reply; '' when it has neither. */
  said: string
  /** Time since its last activity (`<1m`, `4m`, `2h`, `1d`). */
  ago: string
}

export interface WorktreeCard {
  /** Branch, or the short commit when detached. */
  name: string
  /** After the name, quieter: 基于 base · 已合并到 base · 分离的 HEAD · 主目录 · 变基中; '' when none applies. */
  note: string
  /** `↑ahead ↓behind` against the base; null without a base. */
  counts: { ahead: number; behind: number } | null
  /** Under the header: 文件夹已不在, N 个提交不在任何分支上. */
  warnings: string[]
  /** Every session of the worktree, most urgent first. */
  sessions: CardSession[]
  /** Uncommitted work: null when clean (or not read yet), `unknown` when git could not tell. */
  uncommitted: { unknown: true; title: string } | { unknown: false; title: string; diff: string; files: string[]; left: string } | null
  /** `~`-abbreviated path; `gone` when the folder no longer exists (no copy button then). */
  path: { text: string; full: string; gone: boolean }
}

/** The words of a row's hover card (PRD F17 v1.295 ①②③⑥); the conflict lines and the PR come from their own stores. */
export function worktreeCard(row: WorktreeRow, home: string, now: number): WorktreeCard {
  const m = pick(M)
  const { info } = row
  let note = ''
  if (info.isMain) note = m.main
  else if (info.rebasing) note = m.rebasing
  else if (info.branch === null) note = m.detached
  else if (info.merged && info.base) note = m.mergedInto(info.base)
  else if (info.base) note = m.basedOn(info.base)
  const warnings: string[] = []
  if (info.prunable !== null) warnings.push(m.folderGone)
  if (info.branch === null && !info.rebasing && info.unreachableCommits) warnings.push(m.commitsOffBranch(info.unreachableCommits))
  let uncommitted: WorktreeCard['uncommitted'] = null
  if (info.detailed) {
    if (info.dirtyCount === null) uncommitted = { unknown: true, title: m.cannotReadChanges }
    else if (info.dirtyCount > 0) {
      const files = info.dirtyFiles.slice(0, CARD_FILES)
      const left = Math.max(info.dirtyCount, info.dirtyFiles.length) - files.length
      uncommitted = { unknown: false, title: m.uncommittedFiles(info.dirtyCount), diff: formatDiff(info), files, left: left > 0 ? m.filesLeft(left) : '' }
    }
  }
  return {
    name: row.name,
    note,
    counts: info.base && info.ahead !== null && info.behind !== null ? { ahead: info.ahead, behind: info.behind } : null,
    warnings,
    sessions: row.sessions.map((s) => ({
      id: s.id,
      status: s.status,
      kind: s.kind,
      title: s.title,
      said: s.currentAction || s.lastReply || '',
      ago: formatElapsed(now - s.lastActivityAt)
    })),
    uncommitted,
    path: { text: tildePath(row.openPath, home), full: row.openPath, gone: info.prunable !== null }
  }
}
