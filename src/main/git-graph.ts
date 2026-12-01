// The right panel's Git view (PRD F6 / F17 Git · 图谱 + 变更): commit graph pages, refs and worktrees, fetch, and the
// worktree's uncommitted / committed changes with per-file diffs. Every payload from the renderer is validated here:
// paths stay inside the worktree (symlinks resolved), refs are full `refs/heads|remotes/…` names, pathspecs are
// literal, and git never gets an argument that could be read as an option.
import { createHash } from 'node:crypto'
import { access, constants, open, realpath, stat } from 'node:fs/promises'
import { delimiter, isAbsolute, join } from 'node:path'
import { ipcMain } from 'electron'
import { IPC } from '@shared/ipc'
import {
  byPath,
  GRAPH_MAX_RELOAD,
  isBaseRef,
  isValidRefName,
  LOG_FORMAT,
  parseLeftRight,
  parseLog,
  parseRawNumstat,
  parseRefs,
  parseWorktreeList,
  pickTrunk,
  REF_FORMAT,
  type GitChanges,
  type GitFileChange,
  type GitLogPage,
  type GitLogScope,
  type GitRef
} from '@shared/git-graph/log'
import { stampDiffGroup, untrackedFileDiff } from '@shared/background-review'
import { parseCommitRange } from '@shared/ship-requests'
import { looksBinary, MAX_PREVIEW_BYTES } from '@shared/worktree-files'
import { appPath, gitEnv, NO_OPTIONAL_LOCKS, pushEnv, runProcess } from './git/run'
import { isInside, normalizeRelative, workspaceFolder } from './worktree-files'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({ zh: { notRepo: '不是 git 仓库' }, en: { notRepo: 'Not a git repository' } })

const GIT_TIMEOUT_MS = 15_000
const FETCH_TIMEOUT_MS = 60_000
const GIT_MAX_BUFFER = 64 * 1024 * 1024
const MAX_PATH = 4096
const MAX_KNOWN_PATHS = 1000
const MAX_SKIP = 1_000_000
/** Untracked files listed in 未提交 at most (the rest is counted). */
export const MAX_UNTRACKED = 1000
/** Untracked files read at once to count their lines. */
const COUNT_CONCURRENCY = 16
/** git's empty tree: what an unborn branch is compared against. */
const EMPTY_TREE = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
/** Finder launches apps with a minimal PATH. */
const searchPath = (): string[] => appPath().split(delimiter)

/** stdout of `command` (git, or a probe next to it); rejects with what it printed when the exit code is not in okCodes. */
async function run(command: string, cwd: string, args: string[], options: { timeout?: number; okCodes?: number[]; env?: Record<string, string> } = {}): Promise<string> {
  // Never take the index lock (agents run git in the same worktree); paths are paths, never globs.
  const env = gitEnv({ ...NO_OPTIONAL_LOCKS, GIT_LITERAL_PATHSPECS: '1', ...options.env })
  const ran = await runProcess(command, args, { cwd, env, timeout: options.timeout ?? GIT_TIMEOUT_MS, maxStdout: GIT_MAX_BUFFER })
  if ((options.okCodes ?? [0]).includes(ran.code)) return ran.stdout
  throw new Error(ran.stderr.trim() || `git exited with ${ran.code}`)
}

const git = (cwd: string, args: string[], options?: Parameters<typeof run>[3]) => run('git', cwd, args, options)
const gitOrEmpty = (cwd: string, args: string[]) => git(cwd, args).catch(() => '')

// --- is there a git at all ----------------------------------------------------------------------------------------

let probe: Promise<boolean> | null = null

/**
 * Whether a working git is installed. Checked once: on a Mac without the Command Line Tools, /usr/bin/git is a stub
 * that pops the install dialog on every call, so it is never run until xcode-select says the tools are there.
 */
export function gitAvailable(): Promise<boolean> {
  probe ??= (async () => {
    let found: string | null = null
    for (const dir of searchPath()) {
      const candidate = join(dir, 'git')
      if (await access(candidate, constants.X_OK).then(() => true, () => false)) {
        found = candidate
        break
      }
    }
    if (!found) return false
    if (process.platform === 'darwin' && found === '/usr/bin/git') {
      const tools = await run('/usr/bin/xcode-select', '/', ['-p']).then(() => true, () => false)
      if (!tools) return false
    }
    return run(found, '/', ['--version']).then(() => true, () => false)
  })()
  return probe
}

async function requireGit(): Promise<void> {
  if (!(await gitAvailable())) throw new Error('git not found')
}

function isPathLike(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && value.length <= MAX_PATH && !value.includes('\0') && isAbsolute(value)
}

/** The worktree's top level (real path), or null when `root` is not inside a git work tree. Throws on bad input. */
async function topLevel(root: unknown): Promise<string | null> {
  if (!isPathLike(root)) throw new Error('invalid worktree root')
  await requireGit()
  const real = await realpath(root)
  if (!(await stat(real)).isDirectory()) throw new Error('worktree root is not a directory')
  try {
    const top = (await git(real, ['rev-parse', '--show-toplevel'])).trim()
    return top ? await realOrSame(top) : null
  } catch {
    return null
  }
}

async function realOrSame(path: string): Promise<string> {
  return realpath(path).catch(() => path)
}

// --- graph ------------------------------------------------------------------------------------------------------

interface RepoRefs {
  refs: GitRef[]
  worktrees: ReturnType<typeof parseWorktreeList>
  originHead: string | null
  signature: string
}

async function readRefs(cwd: string): Promise<RepoRefs> {
  const [refsOut, worktreesOut, originHead] = await Promise.all([
    git(cwd, ['for-each-ref', `--format=${REF_FORMAT}`, 'refs/heads', 'refs/remotes', 'refs/tags']),
    gitOrEmpty(cwd, ['worktree', 'list', '--porcelain', '-z']),
    gitOrEmpty(cwd, ['symbolic-ref', '--quiet', 'refs/remotes/origin/HEAD'])
  ])
  const signature = createHash('sha1').update(refsOut).update('\0\0').update(worktreesOut).digest('hex')
  return { refs: parseRefs(refsOut), worktrees: parseWorktreeList(worktreesOut), originHead: originHead.trim() || null, signature }
}

interface LogRequest {
  root: string
  skip: number
  limit: number
  scope: GitLogScope
  remotes: boolean
  known: string[]
}

function parseLogRequest(request: unknown): LogRequest {
  if (typeof request !== 'object' || request === null) throw new Error('invalid request')
  const { root, skip, limit, scope, remotes, known } = request as Record<string, unknown>
  if (!isPathLike(root)) throw new Error('invalid worktree root')
  if (!Number.isInteger(skip) || (skip as number) < 0 || (skip as number) > MAX_SKIP) throw new Error('invalid skip')
  if (!Number.isInteger(limit) || (limit as number) < 1 || (limit as number) > GRAPH_MAX_RELOAD) throw new Error('invalid limit')
  if (scope !== 'all' && scope !== 'worktrees') throw new Error('invalid scope')
  if (typeof remotes !== 'boolean') throw new Error('invalid remotes')
  if (!Array.isArray(known) || known.length > MAX_KNOWN_PATHS || !known.every(isPathLike)) throw new Error('invalid known paths')
  return { root, skip: skip as number, limit: limit as number, scope, remotes, known: known as string[] }
}

export async function logPage(request: unknown): Promise<GitLogPage | null> {
  const { root, skip, limit, scope, remotes, known } = parseLogRequest(request)
  const cwd = await topLevel(root)
  if (!cwd) return null
  const [{ refs: allRefs, worktrees: listed, originHead, signature }, head] = await Promise.all([
    readRefs(cwd),
    gitOrEmpty(cwd, ['rev-parse', '--verify', '--quiet', 'HEAD'])
  ])
  const refs = remotes || scope === 'worktrees' ? allRefs : allRefs.filter((r) => r.kind !== 'remote')
  const worktrees = await Promise.all(listed.map(async (w) => ({ ...w, path: await realOrSame(w.path) })))
  const realPaths: Record<string, string> = {}
  for (const path of new Set(known)) realPaths[path] = await realOrSame(path)

  // Worktree HEADs count as tips too (a detached HEAD is not on any branch).
  const heads = [...new Set(worktrees.map((w) => w.head).filter((h): h is string => h !== null))]
  let trunk = pickTrunk(allRefs, originHead)
  let revs: string[]
  if (scope === 'all') {
    revs = ['--branches', '--tags', ...(remotes ? ['--remotes'] : []), ...heads]
    // A remote trunk is not in the log when remotes are hidden; reserving column 0 for it would leave a gap.
    if (trunk && !refs.some((r) => r.hash === trunk!.hash) && !heads.includes(trunk.hash)) trunk = null
  } else {
    revs = heads
    // Only what the worktrees reach: the main checkout's HEAD is the trunk there.
    const main = worktrees[0]
    trunk = main?.head ? { name: main.branch ?? 'HEAD', hash: main.head } : null
  }
  let commits =
    revs.length === 0
      ? []
      : parseLog(
          await git(cwd, [
            'log',
            '--no-show-signature',
            '--topo-order',
            `--format=${LOG_FORMAT}`,
            `--skip=${skip}`,
            `--max-count=${limit + 1}`,
            ...revs,
            '--'
          ])
        )
  const hasMore = commits.length > limit
  if (hasMore) commits = commits.slice(0, limit)
  return { commits, hasMore, refs, worktrees, head: head.trim() || null, trunk, realPaths, signature }
}

async function signature(root: unknown): Promise<string> {
  const cwd = await topLevel(root)
  return cwd ? (await readRefs(cwd)).signature : ''
}

async function fetchAll(root: unknown): Promise<string> {
  const cwd = await topLevel(root)
  if (!cwd) return pick(M).notRepo
  try {
    await git(cwd, ['fetch', '--all', '--prune', '--quiet'], { timeout: FETCH_TIMEOUT_MS, env: await pushEnv(cwd) })
    return ''
  } catch (error) {
    return error instanceof Error && error.message ? error.message : String(error)
  }
}

// --- changes ----------------------------------------------------------------------------------------------------

/** Line count of an untracked file; `large` past the preview cap, null when binary or unreadable. */
async function countLines(abs: string): Promise<number | null | 'large'> {
  try {
    const info = await stat(abs)
    if (!info.isFile()) return null
    if (info.size > MAX_PREVIEW_BYTES) return 'large'
    const handle = await open(abs, 'r')
    try {
      const buffer = Buffer.alloc(info.size)
      const { bytesRead } = await handle.read(buffer, 0, info.size, 0)
      const data = buffer.subarray(0, bytesRead)
      if (looksBinary(data)) return null
      if (data.length === 0) return 0
      let lines = 0
      for (const byte of data) if (byte === 10) lines++
      return data[data.length - 1] === 10 ? lines : lines + 1
    } finally {
      await handle.close()
    }
  } catch {
    return null
  }
}

async function untrackedChange(cwd: string, entry: string): Promise<GitFileChange> {
  // `ls-files --others` lists a folder that is a repo of its own as `dir/`, not its files.
  if (entry.endsWith('/')) return { path: entry.slice(0, -1), status: 'A', added: null, removed: null, untracked: true, nested: true }
  const lines = await countLines(join(cwd, entry))
  if (lines === 'large') return { path: entry, status: 'A', added: null, removed: null, untracked: true, tooLarge: true }
  return { path: entry, status: 'A', added: lines, removed: lines === null ? null : 0, untracked: true }
}

async function mapLimited<T, R>(items: readonly T[], limit: number, fn: (item: T) => Promise<R>): Promise<R[]> {
  const results: R[] = new Array(items.length)
  let next = 0
  const worker = async () => {
    while (next < items.length) {
      const index = next++
      results[index] = await fn(items[index]!)
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker))
  return results
}

const listUntracked = async (cwd: string, path?: string) =>
  (await git(cwd, ['ls-files', '--others', '--exclude-standard', '-z', '--', ...(path ? [path] : [])])).split('\0').filter(Boolean)

/** The full ref of a branch name (local first), or null. */
function refFor(name: string, refs: readonly GitRef[]): string | null {
  if (refs.some((r) => r.kind === 'local' && r.name === name)) return `refs/heads/${name}`
  if (refs.some((r) => r.kind === 'remote' && r.name === name)) return `refs/remotes/${name}`
  return null
}

const shortName = (ref: string) => ref.replace(/^refs\/(heads|remotes)\//, '')

/** `refs/remotes/origin/<name>` when the local branch `name` (at `local`) differs from it (at `origin`) only by being behind. */
async function originAhead(cwd: string, name: string, branch: string | null, local: string | null, origin: string | null): Promise<string | null> {
  if (!local || !origin || local === origin || `origin/${name}` === branch) return null
  const remote = `refs/remotes/origin/${name}`
  return (await git(cwd, ['merge-base', '--is-ancestor', `refs/heads/${name}`, remote]).then(() => true, () => false)) ? remote : null
}

/**
 * What 已提交 compares a local base branch against: `refs/heads/<base>`, or `refs/remotes/origin/<base>` when the local
 * one is only behind it (a new worktree starts from there). The ship preflight counts against the same ref.
 */
export async function baseCompareRef(cwd: string, base: string, branch: string | null): Promise<string> {
  const [local, origin] = await Promise.all(
    [`refs/heads/${base}`, `refs/remotes/origin/${base}`].map((ref) => gitOrEmpty(cwd, ['rev-parse', '--verify', '--quiet', `${ref}^{commit}`]).then((out) => out.trim() || null))
  )
  return (await originAhead(cwd, base, branch, local ?? null, origin ?? null)) ?? `refs/heads/${base}`
}

/**
 * The base to compare 已提交 against: the session's base branch, else the default branch, else (on that branch
 * itself) its upstream. A local base that is behind its origin counterpart is replaced by the remote one. Bases
 * that do not exist, are this branch, or share no history with HEAD are skipped.
 */
async function pickBase(cwd: string, branch: string | null, candidates: (string | null)[], refs: readonly GitRef[]): Promise<string | null> {
  for (const name of candidates) {
    if (!name || name === branch || !isValidRefName(name)) continue
    let ref = refFor(name, refs)
    if (!ref) continue
    const local = refs.find((r) => r.kind === 'local' && r.name === name)
    const upstream = refs.find((r) => r.kind === 'remote' && r.name === `origin/${name}`)
    if (local) ref = (await originAhead(cwd, name, branch, local.hash, upstream?.hash ?? null)) ?? ref
    if (await git(cwd, ['merge-base', ref, 'HEAD']).then(() => true, () => false)) return ref
  }
  return null
}

export async function changes(root: unknown, base: unknown): Promise<GitChanges | null> {
  const cwd = await topLevel(root)
  if (!cwd) return null
  const [branchOut, headOut, refsOut, originHead, upstream] = await Promise.all([
    gitOrEmpty(cwd, ['symbolic-ref', '--quiet', '--short', 'HEAD']),
    gitOrEmpty(cwd, ['rev-parse', '--verify', '--quiet', 'HEAD']),
    gitOrEmpty(cwd, ['for-each-ref', `--format=${REF_FORMAT}`, 'refs/heads', 'refs/remotes']),
    gitOrEmpty(cwd, ['symbolic-ref', '--quiet', 'refs/remotes/origin/HEAD']),
    gitOrEmpty(cwd, ['rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}'])
  ])
  const branch = branchOut.trim() || null
  const hasHead = headOut.trim() !== ''
  const refs = parseRefs(refsOut)

  // 未提交: one diff of index + working tree vs HEAD, then the untracked files. A submodule counts only when its commit
  // moved (edits inside it are its own repository's), as in the status commit, 同步 and the preflight read.
  const [diffOut, untracked] = await Promise.all([
    git(cwd, ['diff', '--no-color', '--no-ext-diff', '--ignore-submodules=dirty', '-M', '--raw', '--numstat', '-z', hasHead ? 'HEAD' : EMPTY_TREE, '--']),
    listUntracked(cwd)
  ])
  const listed = [
    ...parseRawNumstat(diffOut),
    ...(await mapLimited(untracked.slice(0, MAX_UNTRACKED), COUNT_CONCURRENCY, (entry) => untrackedChange(cwd, entry)))
  ]
  const uncommitted = listed.sort(byPath)
  const untrackedOmitted = Math.max(0, untracked.length - MAX_UNTRACKED)

  const candidates = [isValidRefName(base) ? base : null, pickTrunk(refs, originHead.trim() || null)?.name ?? null, upstream.trim() || null]
  const baseRef = hasHead ? await pickBase(cwd, branch, candidates, refs) : null
  const head = headOut.trim() || null
  if (!baseRef) return { branch, base: null, baseRef: null, ahead: 0, behind: 0, uncommitted, untrackedOmitted, committed: [], head }
  const [counts, committedOut] = await Promise.all([
    git(cwd, ['rev-list', '--left-right', '--count', `${baseRef}...HEAD`, '--']),
    git(cwd, ['diff', '--no-color', '--no-ext-diff', '-M', '--raw', '--numstat', '-z', `${baseRef}...HEAD`, '--'])
  ])
  return {
    branch,
    base: shortName(baseRef),
    baseRef,
    ...parseLeftRight(counts),
    uncommitted,
    untrackedOmitted,
    committed: parseRawNumstat(committedOut),
    head
  }
}

export async function fileDiff(request: unknown): Promise<string> {
  if (typeof request !== 'object' || request === null) throw new Error('invalid request')
  const { root, path, oldPath, scope, baseRef, untracked } = request as Record<string, unknown>
  const rel = normalizeRelative(path)
  if (!rel) throw new Error('invalid path')
  const old = oldPath === undefined ? null : normalizeRelative(oldPath)
  if (old === '') throw new Error('invalid path')
  if (scope !== 'uncommitted' && scope !== 'committed') throw new Error('invalid scope')
  if (scope === 'committed' && !isBaseRef(baseRef)) throw new Error('invalid base')
  const cwd = await topLevel(root)
  if (!cwd) return ''
  const paths = old && old !== rel ? [old, rel] : [rel]
  const flags = ['diff', '--no-color', '--no-ext-diff', '-M']
  if (scope === 'committed') return git(cwd, [...flags, `${baseRef as string}...HEAD`, '--', ...paths])
  if (untracked === true) {
    // --no-index reads any path it is given: only an untracked file git lists, really inside the worktree.
    if (!(await listUntracked(cwd, rel)).includes(rel)) throw new Error('not an untracked file')
    const abs = await realpath(join(cwd, rel))
    if (!isInside(cwd, abs) || !(await stat(abs)).isFile()) throw new Error('path outside the worktree')
    // Exits 1 when the files differ, which is the point.
    return git(cwd, ['diff', '--no-color', '--no-ext-diff', '--no-index', '--', '/dev/null', rel], { okCodes: [0, 1] })
  }
  const hasHead = (await gitOrEmpty(cwd, ['rev-parse', '--verify', '--quiet', 'HEAD'])).trim() !== ''
  return git(cwd, [...flags, hasHead ? 'HEAD' : EMPTY_TREE, '--', ...paths])
}

// --- background review (PRD F13) --------------------------------------------------------------------------------

export interface ReviewDiff {
  /** The worktree's top level. */
  cwd: string
  /** Every file, each marked `# wavi-group: uncommitted|committed` (see stampDiffGroup). '' when nothing changed. */
  text: string
  /** Untracked files left out: binary, too large, nested repositories, past MAX_UNTRACKED. */
  skipped: number
}

/** An untracked text file as a diff, read only when git lists it and it really is inside the worktree. */
async function untrackedDiff(cwd: string, entry: string): Promise<string | null> {
  if (entry.endsWith('/')) return null
  try {
    const abs = await realpath(join(cwd, entry))
    if (!isInside(cwd, abs)) return null
    const info = await stat(abs)
    if (!info.isFile() || info.size > MAX_PREVIEW_BYTES) return null
    const handle = await open(abs, 'r')
    try {
      const buffer = Buffer.alloc(info.size)
      const { bytesRead } = await handle.read(buffer, 0, info.size, 0)
      const data = buffer.subarray(0, bytesRead)
      if (looksBinary(data)) return null
      return untrackedFileDiff(entry, data.toString('utf8'))
    } finally {
      await handle.close()
    }
  } catch {
    return null
  }
}

/**
 * The text a background review reads: 未提交 (index + working tree vs HEAD, then untracked text files) and 已提交
 * (`base...HEAD`), the same two groups and line numbers as Git · 变更, so its findings land as F5 comments there. With
 * `range` (two full commit ids) only `from...to`, as 已提交.
 */
export async function reviewDiff(root: unknown, base: unknown, range?: unknown): Promise<ReviewDiff | null> {
  const cwd = await topLevel(root)
  if (!cwd) return null
  // Paths as they are (not octal-quoted), like the untracked files' headers, so the review can name every file.
  const flags = ['-c', 'core.quotePath=false', 'diff', '--no-color', '--no-ext-diff', '-M']
  if (range !== undefined) {
    // The push node's review: only the commits the push sends (`from...to`), nothing uncommitted or untracked.
    const commits = parseCommitRange(range)
    if (!commits) return null
    return { cwd, text: stampDiffGroup(await git(cwd, [...flags, `${commits.from}...${commits.to}`, '--']), 'committed'), skipped: 0 }
  }
  const listing = await changes(cwd, base)
  if (!listing) return null
  const hasHead = (await gitOrEmpty(cwd, ['rev-parse', '--verify', '--quiet', 'HEAD'])).trim() !== ''
  const [tracked, untracked, committed] = await Promise.all([
    git(cwd, [...flags, hasHead ? 'HEAD' : EMPTY_TREE, '--']),
    listUntracked(cwd),
    listing.baseRef ? git(cwd, [...flags, `${listing.baseRef}...HEAD`, '--']) : Promise.resolve('')
  ])
  const fresh = await mapLimited(untracked.slice(0, MAX_UNTRACKED), COUNT_CONCURRENCY, (entry) => untrackedDiff(cwd, entry))
  const added = fresh.filter((d): d is string => d !== null)
  const skipped = untracked.length - added.length
  const text = stampDiffGroup(tracked + added.join(''), 'uncommitted') + stampDiffGroup(committed, 'committed')
  return { cwd, text, skipped }
}

/** HEAD's commit, or '' (not a repository, unborn branch). Used to tell whether a turn committed. */
export async function headCommit(root: string): Promise<string> {
  try {
    const cwd = await topLevel(root)
    return cwd ? (await gitOrEmpty(cwd, ['rev-parse', '--verify', '--quiet', 'HEAD'])).trim() : ''
  } catch {
    return ''
  }
}

/** A request whose `root` is a workspace folder (throws otherwise), as every other folder IPC requires. */
function workspaceRequest(request: unknown): unknown {
  workspaceFolder(typeof request === 'object' && request !== null ? (request as { root?: unknown }).root : undefined)
  return request
}

export function registerGitGraphHandlers(): void {
  ipcMain.handle(IPC.gitAvailable, () => gitAvailable())
  ipcMain.handle(IPC.gitLog, (_event, request: unknown) => logPage(workspaceRequest(request)))
  ipcMain.handle(IPC.gitSignature, async (_event, root: unknown) => {
    try {
      return await signature(workspaceFolder(root))
    } catch {
      return ''
    }
  })
  ipcMain.handle(IPC.gitFetch, (_event, root: unknown) => fetchAll(workspaceFolder(root)))
  ipcMain.handle(IPC.gitChanges, (_event, root: unknown, base: unknown) => changes(workspaceFolder(root), base))
  ipcMain.handle(IPC.gitFileDiff, (_event, request: unknown) => fileDiff(workspaceRequest(request)))
}
