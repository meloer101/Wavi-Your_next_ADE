// The right panel's Worktree view (PRD F17): lists a project's git worktrees with their uncommitted stats and
// ahead / behind, removes one, and tells the window when the list changed. Git never runs in the renderer; every
// payload is checked here, and only the workspace's own project roots are accepted.
//
// Removal never trusts a failed check: when git cannot say whether a worktree has uncommitted work or orphaned
// commits, it is not removed. `--force` is only for git's submodule refusal (as VS Code's git extension does).
import { watch, type FSWatcher, type Stats } from 'node:fs'
import { lstat, readFile, readlink, realpath, stat, symlink, unlink } from 'node:fs/promises'
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path'
import { ipcMain, type WebContents } from 'electron'
import { IPC } from '@shared/ipc'
import {
  affectsWorktreeList,
  classifyRemoveError,
  hadOwnCommits,
  isMergedInto,
  mainWorktreeIndex,
  MAX_DIRTY_FILES,
  parseAheadBehind,
  parseBaseConfig,
  parseForEachRefAheadBehind,
  parseNumstat,
  parseRebaseHeadName,
  parseUnreachableLog,
  parseWorktreePorcelain,
  pickMainBranch,
  type GitWorktreeInfo,
  type GitWorktreeListing,
  type PorcelainWorktree,
  type WorktreeDiscard,
  type WorktreeRemoveResult
} from '@shared/git-worktrees'
import { parseGitStatus } from '@shared/worktree-files'
import { addWorkspaceDirSource, isProjectRoot } from './workspace-store'
import { git as runGit, resolveRoot } from './worktree-files'

const MAX_PATH = 4096
const MAX_KNOWN_PATHS = 1000
/** Git processes one listing may run at once (crystal uses 3). */
const MAX_PARALLEL_GIT = 4
const WATCH_DEBOUNCE_MS = 500

const isPath = (value: unknown): value is string =>
  typeof value === 'string' && value.length > 0 && value.length <= MAX_PATH && !value.includes('\0') && isAbsolute(value)

// --- a small limit on concurrent git processes ----------------------------------------------------------------

let running = 0
const waiting: (() => void)[] = []

async function git(cwd: string, args: string[]): Promise<string> {
  if (running >= MAX_PARALLEL_GIT) await new Promise<void>((go) => waiting.push(go))
  running++
  try {
    return await runGit(cwd, args)
  } finally {
    running--
    waiting.shift()?.()
  }
}

/** For lookups where "nothing" is a fine answer (no origin, no config, no reflog). Never for safety checks. */
const orEmpty = (promise: Promise<string>): Promise<string> => promise.catch(() => '')

async function realOrSelf(path: string): Promise<string> {
  try {
    return await realpath(path)
  } catch {
    return path
  }
}

async function isDirectory(path: string): Promise<boolean> {
  try {
    return (await stat(path)).isDirectory()
  } catch {
    return false
  }
}

/** The project root as a resolved directory; refuses anything that is not one of the workspace's projects. */
async function projectRoot(root: unknown): Promise<string> {
  if (!isPath(root) || !isProjectRoot(root)) throw new Error('not a project root')
  return resolveRoot(root)
}

async function readPorcelain(realRoot: string): Promise<PorcelainWorktree[] | null> {
  try {
    return parseWorktreePorcelain(await git(realRoot, ['worktree', 'list', '--porcelain']))
  } catch {
    return null // not a git repository
  }
}

/** Short branch name → commit, for every local branch. */
async function localBranches(cwd: string): Promise<Record<string, string>> {
  const out = await orEmpty(git(cwd, ['for-each-ref', '--format=%(refname:short)%00%(objectname)', 'refs/heads']))
  const heads: Record<string, string> = {}
  for (const line of out.split('\n')) {
    const [name, sha] = line.split('\0')
    if (name && sha) heads[name] = sha
  }
  return heads
}

async function resolveCommit(cwd: string, ref: string): Promise<string | null> {
  const out = (await orEmpty(git(cwd, ['rev-parse', '--verify', '--quiet', '--end-of-options', `${ref}^{commit}`]))).trim()
  return out || null
}

type Dirty = Pick<GitWorktreeInfo, 'added' | 'removed' | 'dirtyFiles' | 'dirtyCount'>

/** Main's own view of the dirty state: the payload's four fields plus the untracked links they leave out (v1.217). */
interface DirtyState extends Dirty {
  /** Untracked symbolic links, relative to the worktree: a link holds no content, so removing the worktree drops it. */
  untrackedLinks: string[]
}

/** True only for a symbolic link; a failed `lstat` says no, which keeps the path counted as dirty (unknown is never clean). */
async function isSymlink(path: string): Promise<boolean> {
  try {
    return (await lstat(path)).isSymbolicLink()
  } catch {
    return false
  }
}

/**
 * Uncommitted state of one worktree. Throws when git cannot tell (timeout, dubious ownership, …).
 * An untracked symbolic link is not uncommitted work: git reports it like an untracked file (a `.gitignore` entry
 * `node_modules/` only matches folders), but the link itself holds nothing. It is returned apart, never counted.
 * An untracked folder still counts whatever is inside it, links included.
 */
async function dirtyState(path: string): Promise<DirtyState> {
  const changes = parseGitStatus(await git(path, ['status', '--porcelain=v2', '-z', '--untracked-files=normal'])).changes
  const files: string[] = []
  const untrackedLinks: string[] = []
  for (const file of Object.keys(changes).sort()) {
    // Untracked folders come as `dir/`: only a plain path can be a link, and only an untracked one. A tracked
    // symlink that changed is letter 'M' and stays dirty.
    if (changes[file] === 'U' && !file.endsWith('/') && (await isSymlink(join(path, file)))) untrackedLinks.push(file)
    else files.push(file)
  }
  // Untracked files ('U') have no lines in `diff HEAD`: skip the second process when nothing tracked changed.
  const tracked = files.some((file) => changes[file] !== 'U')
  const lines = tracked ? parseNumstat(await orEmpty(git(path, ['diff', '--no-ext-diff', '--numstat', 'HEAD']))) : { added: 0, removed: 0 }
  return { ...lines, dirtyFiles: files.slice(0, MAX_DIRTY_FILES), dirtyCount: files.length, untrackedLinks }
}

const UNKNOWN_DIRTY: DirtyState = { added: 0, removed: 0, dirtyFiles: [], dirtyCount: null, untrackedLinks: [] }

/**
 * Commits of `head` that no branch, tag or remote has, Wavi's snapshot commits aside, and whether HEAD is a snapshot.
 * `log.showSignature=false` keeps a user's gpg lines out of the shape this parses. Throws when git cannot tell, or
 * printed something this does not understand.
 */
async function unreachableCommits(realRoot: string, head: string): Promise<{ commits: number; headIsSnapshot: boolean }> {
  const out = await git(realRoot, [
    '-c',
    'log.showSignature=false',
    'log',
    '--format=%an%x00%ae%x00%cn%x00%ce%x00%s',
    head,
    '--not',
    '--branches',
    '--tags',
    '--remotes'
  ])
  return parseUnreachableLog(out)
}

/** The branch a rebase in this worktree works on (porcelain shows such a worktree as detached), else null. */
async function rebasingBranch(path: string): Promise<string | null> {
  const gitDir = (await orEmpty(git(path, ['rev-parse', '--absolute-git-dir']))).trim()
  if (!gitDir) return null
  for (const dir of ['rebase-merge', 'rebase-apply']) {
    try {
      return parseRebaseHeadName(await readFile(join(gitDir, dir, 'head-name'), 'utf8')) ?? 'HEAD'
    } catch {
      // not this kind of rebase
    }
  }
  return null
}

interface BaseInfo {
  heads: Record<string, string>
  bases: Record<string, string>
  mainBranch: string | null
  /** Per base: every branch's ahead / behind it in one `for-each-ref` (null when this git cannot). */
  aheadBehind: Map<string, Promise<Record<string, { ahead: number; behind: number }> | null>>
  baseHeads: Map<string, Promise<string | null>>
}

async function readBaseInfo(realRoot: string, mainCheckoutBranch: string | null): Promise<BaseInfo> {
  const [heads, originHead, baseConfig] = await Promise.all([
    localBranches(realRoot),
    orEmpty(git(realRoot, ['symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD'])),
    orEmpty(git(realRoot, ['config', '--get-regexp', '^branch\\..*\\.base$']))
  ])
  return {
    heads,
    bases: parseBaseConfig(baseConfig),
    mainBranch: pickMainBranch(Object.keys(heads), originHead.trim() || null, mainCheckoutBranch),
    aheadBehind: new Map(),
    baseHeads: new Map()
  }
}

function baseHeadOf(info: BaseInfo, realRoot: string, base: string): Promise<string | null> {
  let head = info.baseHeads.get(base)
  if (!head) {
    head = info.heads[base] ? Promise.resolve(info.heads[base]) : resolveCommit(realRoot, base)
    info.baseHeads.set(base, head)
  }
  return head
}

function aheadBehindOf(info: BaseInfo, realRoot: string, baseSha: string) {
  let counts = info.aheadBehind.get(baseSha)
  if (!counts) {
    // `%(ahead-behind:…)` needs git ≥ 2.41; older git fails or prints something else, and rev-list takes over.
    counts = git(realRoot, ['for-each-ref', `--format=%(refname:short)%00%(ahead-behind:${baseSha})`, 'refs/heads'])
      .then(parseForEachRefAheadBehind)
      .catch(() => null)
    info.aheadBehind.set(baseSha, counts)
  }
  return counts
}

/**
 * A local branch's base and its ahead / behind, found as the Worktree view finds them (`branch.<name>.base`, else the
 * default branch); the Git graph's branch card reads it. `base` is null when the branch is the base or none resolves.
 */
export async function branchBase(cwd: string, branch: string): Promise<{ base: string | null; ahead: number | null; behind: number | null }> {
  const all = await readPorcelain(cwd)
  const mainIndex = all ? mainWorktreeIndex(all) : null
  const info = await readBaseInfo(cwd, all && mainIndex !== null ? all[mainIndex]!.branch : null)
  const wanted = info.bases[branch] ?? info.mainBranch
  const base = wanted && wanted !== branch ? wanted : null
  const baseSha = base ? await baseHeadOf(info, cwd, base) : null
  const head = info.heads[branch]
  if (!base || !baseSha || !head) return { base: null, ahead: null, behind: null }
  const counts =
    (await aheadBehindOf(info, cwd, baseSha))?.[branch] ??
    parseAheadBehind(await orEmpty(git(cwd, ['rev-list', '--left-right', '--count', `${baseSha}...${head}`])))
  return { base, ahead: counts?.ahead ?? null, behind: counts?.behind ?? null }
}

async function details(realRoot: string, entry: PorcelainWorktree, info: BaseInfo): Promise<Omit<GitWorktreeInfo, 'path' | 'realPath' | 'isMain'>> {
  const exists = entry.prunable === null && (await isDirectory(entry.path))
  const wanted = entry.branch ? (info.bases[entry.branch] ?? info.mainBranch) : info.mainBranch
  const base = wanted && wanted !== entry.branch ? wanted : null
  const baseSha = base ? await baseHeadOf(info, realRoot, base) : null

  let counts: { ahead: number; behind: number } | null = null
  if (baseSha && entry.head) {
    const all = entry.branch ? await aheadBehindOf(info, realRoot, baseSha) : null
    counts =
      (entry.branch ? all?.[entry.branch] : undefined) ??
      parseAheadBehind(await orEmpty(git(realRoot, ['rev-list', '--left-right', '--count', `${baseSha}...${entry.head}`])))
  }
  const ownCommits =
    counts?.ahead === 0 && entry.branch !== null
      ? hadOwnCommits(await orEmpty(git(realRoot, ['reflog', 'show', '--format=%gs', `refs/heads/${entry.branch}`, '--'])))
      : false

  const [dirty, rebasing, unreachable] = await Promise.all([
    exists ? dirtyState(entry.path).catch(() => UNKNOWN_DIRTY) : Promise.resolve({ ...UNKNOWN_DIRTY, dirtyCount: 0 }),
    exists && entry.branch === null ? rebasingBranch(entry.path) : Promise.resolve(null),
    entry.branch === null && entry.head ? unreachableCommits(realRoot, entry.head).catch(() => null) : Promise.resolve({ commits: 0, headIsSnapshot: false })
  ])
  return {
    head: entry.head,
    branch: entry.branch,
    locked: entry.locked,
    prunable: exists ? null : (entry.prunable ?? 'folder is missing'),
    rebasing,
    unreachableCommits: unreachable?.commits ?? null,
    snapshot: unreachable?.headIsSnapshot === true,
    base: baseSha ? base : null,
    ahead: counts?.ahead ?? null,
    behind: counts?.behind ?? null,
    merged: isMergedInto(counts?.ahead ?? null, ownCommits),
    added: dirty.added,
    removed: dirty.removed,
    dirtyFiles: dirty.dirtyFiles,
    dirtyCount: dirty.dirtyCount,
    detailed: true
  }
}

/**
 * Every worktree of the project's repository. With `only` (resolved paths), only those get their details read again;
 * the rest come back with `detailed: false` and the renderer keeps what it had.
 */
/** Project root → the worktree paths git listed for it last (the Worktree view shows them, records or not). */
const listed = new Map<string, readonly string[]>()

export function listedWorktreePaths(): string[] {
  return [...listed.values()].flat()
}

export async function listWorktrees(root: unknown, knownPaths: unknown, only?: unknown): Promise<GitWorktreeListing | null> {
  const realRoot = await projectRoot(root)
  const all = await readPorcelain(realRoot)
  if (!all) return null
  const mainIndex = mainWorktreeIndex(all)
  const entries = all.map((entry, index) => ({ entry, isMain: index === mainIndex })).filter(({ entry }) => !entry.bare)
  if (entries.length === 0) return null
  const wanted = Array.isArray(only) ? new Set(only.filter(isPath).slice(0, MAX_KNOWN_PATHS)) : null
  const info = await readBaseInfo(realRoot, mainIndex === null ? null : all[mainIndex]!.branch)

  const worktrees = await Promise.all(
    entries.map(async ({ entry, isMain }): Promise<GitWorktreeInfo> => {
      const realPath = await realOrSelf(entry.path)
      if (wanted && !wanted.has(realPath)) {
        return {
          path: entry.path,
          realPath,
          isMain,
          head: entry.head,
          branch: entry.branch,
          locked: entry.locked,
          prunable: entry.prunable,
          rebasing: null,
          unreachableCommits: null,
          snapshot: false,
          base: null,
          ahead: null,
          behind: null,
          merged: false,
          added: 0,
          removed: 0,
          dirtyFiles: [],
          dirtyCount: null,
          detailed: false
        }
      }
      return { path: entry.path, realPath, isMain, ...(await details(realRoot, entry, info)) }
    })
  )

  const realPaths: Record<string, string> = {}
  if (Array.isArray(knownPaths)) {
    for (const known of knownPaths.slice(0, MAX_KNOWN_PATHS)) {
      if (!isPath(known)) continue
      try {
        realPaths[known] = await realpath(known)
      } catch {
        // gone: it matches nothing
      }
    }
  }
  listed.set(realRoot, worktrees.map((w) => w.path))
  return { worktrees, realPaths }
}

/** git's own words (worktree-files' git rejects with what git printed). */
const gitMessage = (error: unknown): string => (error instanceof Error ? error.message : String(error)).trim().split('\n').slice(-2).join(' ').slice(0, 500)

/** `child` is `parent` itself or sits under it. Both are absolute, resolved paths. */
function isInside(parent: string, child: string): boolean {
  const rel = relative(parent, child)
  return rel === '' || (rel !== '..' && !rel.startsWith(`..${sep}`) && !isAbsolute(rel))
}

/**
 * Whether the folder a link sits in really is inside the worktree (v1.217). A path string inside the worktree can still
 * lead out through a symlinked folder in the middle, so the parent's real path is compared with the worktree's real
 * path. A parent that cannot be resolved is not inside.
 */
export async function parentInsideWorktree(realWorktree: string, target: string): Promise<boolean> {
  try {
    return isInside(realWorktree, await realpath(dirname(target)))
  } catch {
    return false
  }
}

/** A link that went, and where it pointed (as `readlink` printed it, so a relative link goes back relative). */
interface RemovedLink {
  path: string
  target: string
}

/**
 * Removes the untracked symbolic links `dirtyState` left out, before git takes the folder (v1.217). Each one is read
 * again and only unlinked while it still is a link inside the worktree; a link's target is never touched. Returns the
 * links that went (to put back if the worktree stays) and the reason it stopped, or null.
 */
async function unlinkUntrackedLinks(path: string, links: readonly string[]): Promise<{ removed: RemovedLink[]; error: string | null }> {
  const removed: RemovedLink[] = []
  const root = resolve(path)
  let realRoot: string
  try {
    realRoot = await realpath(root)
  } catch (error) {
    return { removed, error: gitMessage(error) }
  }
  for (const link of links) {
    const target = resolve(root, link)
    if (!isInside(root, target) || !(await parentInsideWorktree(realRoot, target))) {
      return { removed, error: `refusing to remove ${link}: outside the worktree` }
    }
    let stats: Stats
    try {
      stats = await lstat(target)
    } catch (error) {
      // Gone already: nothing to remove, and git finds nothing to refuse.
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') continue
      return { removed, error: gitMessage(error) }
    }
    if (!stats.isSymbolicLink()) continue
    let pointsAt: string
    try {
      pointsAt = await readlink(target)
    } catch (error) {
      return { removed, error: gitMessage(error) }
    }
    try {
      await unlink(target)
    } catch (error) {
      return { removed, error: gitMessage(error) }
    }
    removed.push({ path: target, target: pointsAt })
  }
  return { removed, error: null }
}

/** Puts the links that went back as they were, newest first. A link that cannot be put back does not change the result. */
async function restoreLinks(removed: readonly RemovedLink[]): Promise<void> {
  for (const link of [...removed].reverse()) {
    try {
      await symlink(link.target, link.path)
    } catch {
      // Best effort: a worktree that stays without one of its links is still better than its content going.
    }
  }
}

async function hasSubmodules(path: string): Promise<boolean> {
  try {
    return (await stat(join(path, '.gitmodules'))).isFile()
  } catch {
    return false
  }
}

/**
 * The discard payload the renderer sent (what its dialog showed), or null when it asked for none. Anything else — not an
 * object, a count that is not an integer of at least 1, files that are not at most MAX_DIRTY_FILES paths — is an
 * invalid payload and throws, as an invalid path does: a discard is never made to mean "whatever is there".
 */
function parseDiscard(value: unknown): WorktreeDiscard | null {
  if (value === undefined) return null
  if (typeof value !== 'object' || value === null) throw new Error('invalid discard')
  const { count, files } = value as { count?: unknown; files?: unknown }
  if (typeof count !== 'number' || !Number.isInteger(count) || count < 1) throw new Error('invalid discard')
  if (!Array.isArray(files) || files.length > MAX_DIRTY_FILES) throw new Error('invalid discard')
  if (!files.every((file): file is string => typeof file === 'string' && file.length > 0 && file.length <= MAX_PATH && !file.includes('\0'))) {
    throw new Error('invalid discard')
  }
  return { count, files: [...files] }
}

const sameList = (a: readonly string[], b: readonly string[]): boolean => a.length === b.length && a.every((item, index) => item === b[index])

/**
 * `git worktree remove` for one linked worktree of a project's repository. Refuses the main checkout and the project
 * folder; a worktree with uncommitted changes, a rebase in progress or a lock; a detached HEAD whose commits no branch,
 * tag or remote has (Wavi's own snapshot commits aside); and anything git could not check. Untracked symbolic links are
 * not uncommitted changes: they are unlinked first, and only when nothing else is uncommitted, and put back whenever the
 * worktree stays. `force` only gets past git's submodule refusal; `discard` (one worktree, `--force`) also gets past
 * uncommitted changes — exactly the ones its dialog named — and skips the untracked-link step since git takes them.
 * A worktree whose folder is already gone is removed by path (not a repository-wide prune).
 */
export async function removeWorktree(root: unknown, path: unknown, force: unknown, discard?: unknown): Promise<WorktreeRemoveResult> {
  const realRoot = await projectRoot(root)
  if (!isPath(path)) throw new Error('invalid worktree path')
  const wanted = parseDiscard(discard)
  const entries = await readPorcelain(realRoot)
  if (!entries) return { ok: false, reason: 'unknown' }
  const target = await realOrSelf(path)
  const reals = await Promise.all(entries.map((e) => realOrSelf(e.path)))
  const index = reals.findIndex((real, i) => real === target || entries[i]!.path === path)
  const entry = entries[index]
  if (!entry || entry.bare) return { ok: false, reason: 'unknown' }
  if (index === mainWorktreeIndex(entries) || reals[index] === realRoot) return { ok: false, reason: 'main' }
  if (entry.locked) return { ok: false, reason: 'locked' }

  // Orphaned commits are checked from the repository, so a missing folder is covered too.
  if (entry.branch === null && entry.head) {
    let unreachable: number
    try {
      unreachable = (await unreachableCommits(realRoot, entry.head)).commits
    } catch (error) {
      return { ok: false, reason: 'unverified', message: gitMessage(error) }
    }
    if (unreachable > 0) return { ok: false, reason: 'unreachable-commits', message: String(unreachable) }
  }

  const exists = entry.prunable === null && (await isDirectory(entry.path))
  let untrackedLinks: readonly string[] = []
  if (exists) {
    if (entry.branch === null && (await rebasingBranch(entry.path))) return { ok: false, reason: 'busy' }
    // A discard removal passes --force, which takes submodule folders too: it still needs the submodule confirmation.
    if (wanted && force !== true && (await hasSubmodules(entry.path))) return { ok: false, reason: 'submodules' }
    try {
      const dirty = await dirtyState(entry.path)
      // 丢弃并删除: the uncommitted work the dialog named is what the user chose to lose; an unreadable state stays
      // `unverified`, and a state that changed since the dialog is not silently dropped.
      if (!wanted) {
        if (dirty.dirtyCount !== 0) return { ok: false, reason: 'dirty' }
        untrackedLinks = dirty.untrackedLinks
      } else if (dirty.dirtyCount !== wanted.count || !sameList(dirty.dirtyFiles, wanted.files)) {
        return { ok: false, reason: 'changed' }
      }
    } catch (error) {
      return { ok: false, reason: 'unverified', message: gitMessage(error) }
    }
  }
  const forced = force === true && exists && (await hasSubmodules(entry.path))
  if (force === true && !forced) return { ok: false, reason: 'git', message: 'force is only used for worktrees with submodules' }
  // Only links are left: drop them, so git's own check does not see them as untracked work. The links go, never what
  // they point at; a path that is no longer a link is left for git to refuse. Whenever the worktree stays — a link that
  // cannot be unlinked, or git refusing — the links that went are put back where they pointed.
  const unlinked = untrackedLinks.length > 0 ? await unlinkUntrackedLinks(entry.path, untrackedLinks) : { removed: [] as RemovedLink[], error: null }
  if (unlinked.error) {
    await restoreLinks(unlinked.removed)
    return { ok: false, reason: 'git', message: unlinked.error }
  }
  try {
    await git(realRoot, ['worktree', 'remove', ...(forced || wanted ? ['--force'] : []), '--', entry.path])
    return { ok: true }
  } catch (error) {
    await restoreLinks(unlinked.removed)
    const message = gitMessage(error)
    return { ok: false, reason: classifyRemoveError(message), message }
  }
}

// --- watching ---------------------------------------------------------------------------------------------------

interface Watch {
  watcher: FSWatcher
  timer: NodeJS.Timeout | null
}

const watches = new Map<WebContents, Map<string, Watch>>()

function stopWatch(sender: WebContents, root: string): void {
  const entry = watches.get(sender)?.get(root)
  if (!entry) return
  entry.watcher.close()
  if (entry.timer) clearTimeout(entry.timer)
  watches.get(sender)!.delete(root)
}

/** Watches the repository's common dir for worktrees, branch refs and HEADs moving; tells the window, debounced. */
async function startWatch(sender: WebContents, root: unknown): Promise<void> {
  const realRoot = await projectRoot(root)
  const key = root as string
  let forSender = watches.get(sender)
  if (!forSender) {
    forSender = new Map()
    watches.set(sender, forSender)
    sender.once('destroyed', () => {
      for (const watched of [...(watches.get(sender)?.keys() ?? [])]) stopWatch(sender, watched)
      watches.delete(sender)
    })
  }
  if (forSender.has(key)) return
  const commonDir = resolve(realRoot, (await git(realRoot, ['rev-parse', '--git-common-dir'])).trim())
  if (forSender.has(key)) return
  const watcher = watch(commonDir, { recursive: true })
  const entry: Watch = { watcher, timer: null }
  watcher.on('error', (error) => {
    // The list stops following git; nobody waits on it, so it is logged.
    console.error(`[git-worktrees] stopped watching ${commonDir}:`, error)
    stopWatch(sender, key)
  })
  watcher.on('change', (_type, filename) => {
    if (typeof filename !== 'string' || !affectsWorktreeList(relative(commonDir, join(commonDir, filename)))) return
    entry.timer ??= setTimeout(() => {
      entry.timer = null
      if (!sender.isDestroyed()) sender.send(IPC.gitWorktreesChanged, key)
    }, WATCH_DEBOUNCE_MS)
  })
  forSender.set(key, entry)
}

export function registerGitWorktreeHandlers(): void {
  addWorkspaceDirSource(listedWorktreePaths)
  ipcMain.handle(IPC.gitWorktreesList, (_event, root: unknown, knownPaths: unknown, only: unknown) => listWorktrees(root, knownPaths, only))
  ipcMain.handle(IPC.gitWorktreesRemove, (_event, root: unknown, path: unknown, force: unknown, discard: unknown) => removeWorktree(root, path, force, discard))
  ipcMain.on(IPC.gitWorktreesWatch, (event, root: unknown) =>
    void startWatch(event.sender, root).catch((error: unknown) => console.error('[git-worktrees] could not watch the worktree list:', error))
  )
  ipcMain.on(IPC.gitWorktreesUnwatch, (event, root: unknown) => {
    if (typeof root === 'string') stopWatch(event.sender, root)
  })
}
