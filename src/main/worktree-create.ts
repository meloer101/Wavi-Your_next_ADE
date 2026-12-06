// The new-session sheet's git side (PRD F4, Figma 15): what the sheet needs to know about a project (branches, which
// worktree has each one out, the default base, the branch-name prefix, `.worktreeinclude`), and creating a worktree
// on a new branch: fetch → `git worktree add --no-track -b` → `branch.<name>.base` → copy the ignored files
// `.worktreeinclude` lists (APFS clones where possible). Only the workspace's own project roots are accepted and every
// payload is validated here; nothing from the renderer reaches git as an option.
import { constants } from 'node:fs'
import { cp, mkdir, mkdtemp, readdir, realpath, rm, stat } from 'node:fs/promises'
import { homedir, tmpdir, userInfo } from 'node:os'
import { basename, isAbsolute, join } from 'node:path'
import { ipcMain } from 'electron'
import { classifyGitFailure } from '@shared/git-failures'
import { IPC } from '@shared/ipc'
import { mainWorktreeIndex, parseWorktreePorcelain, pickMainBranch, SNAPSHOT_AUTHOR_EMAIL, SNAPSHOT_AUTHOR_NAME, SNAPSHOT_COMMITTER_EMAIL, SNAPSHOT_COMMITTER_NAME, SNAPSHOT_SUBJECT, WAVI_WORKTREES_DIR } from '@shared/git-worktrees'
import {
  branchPrefix,
  MAX_INCLUDE_LISTED,
  parseCreateRequest,
  type NewSessionBranch,
  type NewSessionInfo,
  type WorktreeCreateResult
} from '@shared/new-session'
import { gitAvailable } from './git-graph'
import { gitText, NO_OPTIONAL_LOCKS, pushEnv } from './git/run'
import { readRepoSettings } from './repo-scripts'
import { isProjectRoot } from './workspace-store'
import { isInside, normalizeRelative } from './worktree-files'
import { defineMessages, pick } from '@shared/i18n'

const M = defineMessages({
  zh: { baseNotSaved: (base: string, why: string) => `没能记下基线分支 ${base}：${why}`, configFailed: 'git config 失败' },
  en: { baseNotSaved: (base: string, why: string) => `Couldn't record the base branch ${base}: ${why}`, configFailed: 'git config failed' }
})

const MAX_PATH = 4096
const GIT_TIMEOUT_MS = 15_000
/** `worktree add` checks out the whole tree. */
const ADD_TIMEOUT_MS = 5 * 60_000
const FETCH_TIMEOUT_MS = 30_000
const MAX_BUFFER = 32 * 1024 * 1024
/** `.worktreeinclude` matches copied at most (a pattern that catches node_modules collapses to one folder entry). */
const MAX_INCLUDE = 1000

function git(cwd: string, args: string[], options: { timeout?: number; env?: Record<string, string>; input?: string } = {}): Promise<string> {
  return gitText(cwd, args, {
    timeout: options.timeout ?? GIT_TIMEOUT_MS,
    maxStdout: MAX_BUFFER,
    env: { ...NO_OPTIONAL_LOCKS, ...options.env },
    ...(options.input !== undefined ? { input: options.input } : {}),
    message: (ran) => ran.stderr.trim()
  })
}

const orEmpty = (promise: Promise<string>): Promise<string> => promise.catch(() => '')

const errorText = (error: unknown): string => (error instanceof Error ? error.message : String(error))

const exists = (path: string): Promise<boolean> => stat(path).then(() => true, () => false)

/** The repository's top level for a workspace project root; null when the folder is not in a git repository. */
async function repoTop(root: unknown): Promise<string | null> {
  if (typeof root !== 'string' || root.length > MAX_PATH || root.includes('\0') || !isAbsolute(root) || !isProjectRoot(root)) {
    throw new Error('not a project root')
  }
  const real = await realpath(root)
  if (!(await stat(real)).isDirectory()) throw new Error('project root is not a directory')
  if (!(await gitAvailable())) return null
  const top = (await orEmpty(git(real, ['rev-parse', '--show-toplevel']))).trim()
  return top ? realpath(top).catch(() => top) : null
}

/** Where new worktrees of a repository go: `~/.tr/worktrees/<repo folder name>` (PRD F4). */
export function worktreesDirFor(top: string, home = homedir()): string {
  return join(home, ...WAVI_WORKTREES_DIR, basename(top))
}

/** Lines of `for-each-ref --format=%(refname)`, without the given prefix. */
async function refNames(top: string, namespace: 'refs/heads/' | 'refs/remotes/'): Promise<string[]> {
  const out = await orEmpty(git(top, ['for-each-ref', '--format=%(refname)', namespace]))
  return out
    .split('\n')
    .filter((line) => line.startsWith(namespace))
    .map((line) => line.slice(namespace.length))
}

/**
 * Ignored files `.worktreeinclude` asks for, relative to the top level: the paths its patterns match (folders that
 * match as a whole come back as one `dir/` entry) that git also ignores. Tracked files are never copied — the new
 * worktree has them already.
 */
export async function includedFiles(top: string): Promise<string[]> {
  const includeFile = join(top, '.worktreeinclude')
  if (!(await exists(includeFile))) return []
  const listed = await orEmpty(git(top, ['ls-files', '-z', '--others', '--ignored', '--directory', `--exclude-from=${includeFile}`]))
  const candidates = listed
    .split('\0')
    .filter((path) => path !== '' && normalizeRelative(path.replace(/\/$/, '')) !== null)
    .slice(0, MAX_INCLUDE)
  if (candidates.length === 0) return []
  // check-ignore exits 1 when nothing is ignored; then nothing is copied.
  const ignored = await orEmpty(git(top, ['check-ignore', '-z', '--stdin'], { input: `${candidates.join('\0')}\0` }))
  const set = new Set(ignored.split('\0').filter(Boolean))
  return candidates.filter((path) => set.has(path))
}

export async function newSessionInfo(root: unknown): Promise<NewSessionInfo> {
  const top = await repoTop(root)
  const none: NewSessionInfo = {
    repo: false,
    currentBranch: null,
    defaultBranch: null,
    branches: [],
    prefix: '',
    worktreesDir: '',
    takenFolders: [],
    includeFiles: [],
    includeCount: 0,
    hasSetup: false
  }
  if (!top) return none
  let porcelain
  try {
    porcelain = parseWorktreePorcelain(await git(top, ['worktree', 'list', '--porcelain']))
  } catch {
    return none
  }
  const mainIndex = mainWorktreeIndex(porcelain)
  const mainCheckout = mainIndex === null ? null : porcelain[mainIndex]!
  const checkedOut = new Map<string, { path: string; main: boolean }>()
  for (const entry of porcelain) if (entry.branch && !entry.bare) checkedOut.set(entry.branch, { path: entry.path, main: entry === mainCheckout })

  const worktreesDir = worktreesDirFor(top)
  const [localNames, remoteNames, originHead, userName, taken, include, settings] = await Promise.all([
    refNames(top, 'refs/heads/'),
    refNames(top, 'refs/remotes/'),
    orEmpty(git(top, ['symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD'])),
    orEmpty(git(top, ['config', '--get', 'user.name'])),
    readdir(worktreesDir).catch(() => [] as string[]),
    includedFiles(top),
    readRepoSettings(top).catch(() => ({ scripts: {} as { setup?: string } }))
  ])
  let login = ''
  try {
    login = userInfo().username
  } catch {
    // no passwd entry
  }
  const branches: NewSessionBranch[] = [
    ...localNames.map((name) => {
      const at = checkedOut.get(name)
      return { name, remote: false, worktreePath: at?.path ?? null, inMainCheckout: at?.main ?? false }
    }),
    ...remoteNames.filter((name) => !name.endsWith('/HEAD')).map((name) => ({ name, remote: true, worktreePath: null, inMainCheckout: false }))
  ]
  const currentBranch = mainCheckout?.branch ?? null
  return {
    repo: true,
    currentBranch,
    defaultBranch: pickMainBranch(localNames, originHead.trim() || null, currentBranch),
    branches,
    prefix: branchPrefix(userName.trim(), login),
    worktreesDir,
    takenFolders: taken,
    includeFiles: include.slice(0, MAX_INCLUDE_LISTED),
    includeCount: include.length,
    hasSetup: settings.scripts.setup !== undefined
  }
}

/**
 * Brings remote branches up to date before branching off. No remote is fine; a fetch that fails (offline, a login git
 * cannot ask for) still lets the branch start from the local refs, and why it failed is returned, in words, so the
 * sheet can say the base may be behind. null when it went through or there is no remote.
 */
async function fetchRemotes(top: string, base: string): Promise<string | null> {
  if ((await orEmpty(git(top, ['remote']))).trim() === '') return null
  try {
    await git(top, ['fetch', '--all', '--prune', '--quiet'], { timeout: FETCH_TIMEOUT_MS, env: await pushEnv(top) })
    return null
  } catch (error) {
    const message = classifyGitFailure('fetch', errorText(error), { base }).message
    console.error(`[worktree-create] fetch before branching off ${base} failed; the branch starts from local refs:`, message)
    return message
  }
}

const refExists = (top: string, ref: string): Promise<boolean> =>
  git(top, ['show-ref', '--verify', '--quiet', ref]).then(() => true, () => false)

/**
 * The commit a new branch starts at for `base`: a local branch that is only behind its upstream (just fetched) starts
 * at the upstream, so the worktree is current; one with commits of its own starts at itself. Null when `base` is no branch.
 */
async function startPoint(top: string, base: string): Promise<string | null> {
  if (await refExists(top, `refs/heads/${base}`)) {
    const upstream = (await orEmpty(git(top, ['for-each-ref', '--format=%(upstream:short)', `refs/heads/${base}`]))).trim()
    if (upstream && (await refExists(top, `refs/remotes/${upstream}`))) {
      const behindOnly = await git(top, ['merge-base', '--is-ancestor', `refs/heads/${base}`, `refs/remotes/${upstream}`]).then(
        () => true,
        () => false
      )
      if (behindOnly) return `refs/remotes/${upstream}`
    }
    return `refs/heads/${base}`
  }
  return (await refExists(top, `refs/remotes/${base}`)) ? `refs/remotes/${base}` : null
}

/**
 * A branch started at `refs/remotes/<remote>/<head>` (a same-repository PR's head) tracks it — under its own name, or
 * another when that one was taken locally — so 推送 updates the PR and F16 finds the PR. Any other start (a fork's PR
 * head) gets no upstream. A failure is logged: the branch is still there, and 推送 asks before its first push as for
 * any branch without one.
 */
async function trackPrHead(top: string, branch: string, startAt: string): Promise<void> {
  if (!startAt.startsWith('refs/remotes/')) return
  const tracked = startAt.slice('refs/remotes/'.length)
  const remotes = (await orEmpty(git(top, ['remote']))).split('\n').map((r) => r.trim()).filter(Boolean)
  // The longest remote name that prefixes it (a remote may itself contain `/`).
  const remote = remotes.filter((r) => tracked.startsWith(`${r}/`)).sort((a, b) => b.length - a.length)[0]
  if (!remote) return
  await git(top, ['branch', `--set-upstream-to=${tracked}`, '--', branch]).catch((error: unknown) =>
    console.error(`[worktree-create] upstream of ${branch} not set to ${tracked}:`, errorText(error))
  )
}

/** Copies the `.worktreeinclude` files into the new worktree (copy-on-write clones on APFS). Returns how many failed. */
async function copyIncluded(top: string, target: string): Promise<number> {
  let failures = 0
  for (const entry of await includedFiles(top)) {
    const rel = entry.replace(/\/$/, '')
    const from = join(top, rel)
    const to = join(target, rel)
    if (!isInside(top, from) || !isInside(target, to)) continue
    try {
      if (await exists(to)) continue
      await mkdir(join(to, '..'), { recursive: true })
      await cp(from, to, { recursive: true, verbatimSymlinks: true, errorOnExist: false, force: false, mode: constants.COPYFILE_FICLONE })
    } catch {
      failures++
    }
  }
  return failures
}

/** The repository's shared git dir, as an absolute path (the same for every worktree of one repository). */
const commonDir = (cwd: string): Promise<string> => orEmpty(git(cwd, ['rev-parse', '--path-format=absolute', '--git-common-dir'])).then((s) => s.trim())

/**
 * A commit of `from`'s working tree as it is now — staged, unstaged and untracked files, not the ignored ones — on top
 * of its HEAD (PRD F21 `--base snapshot`, §6.14 v1.104). A throwaway index read from HEAD, so `from`'s own index and working tree are
 * untouched; `commit-tree` runs no hooks and needs no identity of the user's.
 */
async function snapshotCommit(from: string): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), 'wavi-snapshot-'))
  const index = { GIT_INDEX_FILE: join(dir, 'index') }
  try {
    const head = (await orEmpty(git(from, ['rev-parse', '--verify', '--quiet', 'HEAD']))).trim()
    // From HEAD's tree, so tracked files an ignore pattern matches (force-added) stay in the snapshot.
    if (head) await git(from, ['read-tree', head], { env: index, timeout: ADD_TIMEOUT_MS })
    await git(from, ['add', '-A'], { env: index, timeout: ADD_TIMEOUT_MS })
    const tree = (await git(from, ['write-tree'], { env: index })).trim()
    const ident = {
      GIT_AUTHOR_NAME: SNAPSHOT_AUTHOR_NAME,
      GIT_AUTHOR_EMAIL: SNAPSHOT_AUTHOR_EMAIL,
      GIT_COMMITTER_NAME: SNAPSHOT_COMMITTER_NAME,
      GIT_COMMITTER_EMAIL: SNAPSHOT_COMMITTER_EMAIL
    }
    return (await git(from, ['commit-tree', tree, ...(head ? ['-p', head] : []), '-m', SNAPSHOT_SUBJECT], { env: ident })).trim()
  } finally {
    await rm(dir, { recursive: true, force: true }).catch(() => {})
  }
}

async function createSnapshotWorktree(top: string, from: string, path: string, prepare: boolean): Promise<WorktreeCreateResult> {
  const real = await realpath(from).catch(() => null)
  // Only a checkout of this same repository.
  if (!real || !(await commonDir(real)) || (await commonDir(real)) !== (await commonDir(top))) return { ok: false, reason: 'invalid' }
  try {
    const commit = await snapshotCommit(real)
    await mkdir(join(path, '..'), { recursive: true })
    await git(top, ['worktree', 'add', '--detach', path, commit], { timeout: ADD_TIMEOUT_MS })
  } catch (error) {
    return { ok: false, reason: 'git', message: error instanceof Error ? error.message : String(error) }
  }
  const copyFailures = prepare ? await copyIncluded(top, path) : 0
  return { ok: true, path, copyFailures }
}

export async function createWorktree(raw: unknown): Promise<WorktreeCreateResult> {
  const request = parseCreateRequest(raw)
  if (!request) return { ok: false, reason: 'invalid' }
  const top = await repoTop(request.root)
  if (!top) return { ok: false, reason: 'not-a-repo' }
  if (request.snapshotOf !== undefined) {
    const path = join(worktreesDirFor(top), request.folder)
    if (await exists(path)) return { ok: false, reason: 'folder-exists' }
    return createSnapshotWorktree(top, request.snapshotOf, path, request.prepare)
  }
  if (await refExists(top, `refs/heads/${request.branch}`)) return { ok: false, reason: 'branch-exists' }
  const dir = worktreesDirFor(top)
  const path = join(dir, request.folder)
  if (await exists(path)) return { ok: false, reason: 'folder-exists' }

  const fetchFailed = await fetchRemotes(top, request.base)
  // 看板 · GitHub: a PR's head is where the branch starts; `base` stays what it merges into.
  const start = request.startAt ? ((await refExists(top, request.startAt)) ? request.startAt : null) : await startPoint(top, request.base)
  if (!start) return { ok: false, reason: 'base-missing' }
  await mkdir(dir, { recursive: true })
  try {
    await git(top, ['worktree', 'add', '--no-track', '-b', request.branch, path, start], { timeout: ADD_TIMEOUT_MS })
  } catch (error) {
    return { ok: false, reason: 'git', message: error instanceof Error ? error.message : String(error) }
  }
  if (request.startAt) await trackPrHead(top, request.branch, request.startAt)
  // The Worktree view and the merge compare against this (PRD F17 / F4); without it they fall back on the main branch.
  const baseNotSaved = await git(top, ['config', `branch.${request.branch}.base`, request.base]).then(
    () => null,
    (error: unknown) => pick(M).baseNotSaved(request.base, errorText(error) || pick(M).configFailed)
  )
  if (baseNotSaved) console.error(`[worktree-create] branch.${request.branch}.base not written:`, baseNotSaved)
  const copyFailures = request.prepare ? await copyIncluded(top, path) : 0
  return { ok: true, path, copyFailures, ...(fetchFailed ? { fetchFailed } : {}), ...(baseNotSaved ? { baseNotSaved } : {}) }
}

export function registerWorktreeCreateHandlers(): void {
  ipcMain.handle(IPC.gitWorktreesNewSessionInfo, (_event, root: unknown) => newSessionInfo(root))
  ipcMain.handle(IPC.gitWorktreesCreate, (_event, request: unknown) => createWorktree(request))
}
