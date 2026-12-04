// PR / CI status and 创建 PR (PRD F16) with the user's own `gh` login: Wavi stores no token, and gh runs only here.
// gh is found on the login shell's PATH (as the agents are) and checked with `gh auth status`, again whenever it was
// not ready. A watched worktree whose branch has an upstream gets `gh pr list --head <branch>` now and then — sooner
// while checks run, rarely otherwise, backing off after errors and pausing every call on a rate limit. Branches
// without an upstream cost one local git call and never reach gh.
// 创建 PR pushes the branch (asking in a native sheet first when it was never pushed) and runs `gh pr create`.
// v1.68 puts 提交 before it (the ticked uncommitted files, the user's message, the repository's hooks) and 推送 for a
// branch whose PR is open already.
// 让 agent 修复 reads the failing jobs' `gh run view --log-failed`. Everything from the renderer is validated: project
// roots must be the workspace's, worktrees theirs, and no value reaches git or gh where it could be read as an option.
// v1.63 adds the write (PRD F16 · L2): merging the PR (pinned to the head Wavi checked; GitHub auto-merge when the
// repository allows it, else 检查通过后合并 is refused). It runs only on a button the user clicked.
import { readFile, realpath } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { app, BrowserWindow, ipcMain } from 'electron'
import { hostWindowFor } from './app-windows'
import { classifyGitFailure, type GitFailure, type GitFailureContext, type GitStep } from '@shared/git-failures'
import { mainWorktreeIndex, parseAheadBehind, parseBaseConfig, parseWorktreePorcelain, pickMainBranch } from '@shared/git-worktrees'
import { GIT_TEXT } from '@shared/git-button'
import {
  ghResolvedRemote,
  isRateLimited,
  isSignedOut,
  nextPollDelay,
  commitSubject,
  MAX_SHIP_FILES,
  stripControl,
  parseCreatedUrl,
  parsePrCloseRequest,
  parsePrCommitRequest,
  parsePrCreateRequest,
  parseStatusZ,
  parsePrDetails,
  parsePrMergeRequest,
  parsePrTarget,
  PR_TEMPLATE_PATHS,
  mergeArgs,
  mergeBlockers,
  AUTO_MERGE_OFF,
  parsePrTargets,
  pickPullRequest,
  prBody,
  prTitle,
  PR_DETAILS_QUERY,
  PR_IPC,
  PR_JSON_FIELDS,
  PR_POLL,
  repoArg,
  repoFromRemoteUrl,
  samePullRequest,
  type GhState,
  type GitHubRepo,
  type PrCloseResult,
  type PrCommitRequest,
  type PrCommitResult,
  type PrCreateResult,
  type PrDetails,
  type PrDraft,
  type ShipFile,
  type PrMergeRequest,
  type PrWriteResult,
  type PrStatus,
  type PrTarget,
  type PullRequestInfo
} from '@shared/pull-requests'
import { buildPtyEnv } from '../pty-host/env'
import { executableOnPath } from './agents-installed'
import { confirm } from './confirm'
import { fastForwardBase, fetchBase, withBase } from './git/base'
import { baseRemoteFor, remoteFor } from './git/remote'
import { ENGLISH_LOCALE, git, GIT_TIMEOUT_MS, gitEnv, gitOut, lastLines, NO_OPTIONAL_LOCKS, pinned, pushEnv, refExists, runProcess, searchPath, type Ran } from './git/run'
import { isProjectRoot } from './workspace-store'
import { defineMessages, pick } from '@shared/i18n'

// Push failures keep a word the renderer's createFailureStep matches (推送 / push / rejected …).
const M = defineMessages({
  zh: {
    noDetails: (n: number) => `没能读到 PR #${n} 的详情`,
    invalid: '请求无效',
    ghMissing: '没有找到 gh：装好 GitHub CLI 并运行 gh auth login',
    ghSignedOut: 'gh 还没有登录：在终端运行 gh auth login',
    creating: '正在创建 PR',
    notWorktree: '不是这个项目的 worktree',
    detachedPr: '处于分离 HEAD，没有分支可以提 PR',
    isBasePr: '这是基线分支本身，没有可以提 PR 的改动',
    noRemote: '没有远程仓库，没法推送分支',
    notGitHub: (remote: string) => `远程仓库 ${remote} 不在 GitHub 上`,
    noBase: (base: string) => `找不到基线分支 ${base}`,
    nothingAhead: (base: string) => `分支没有比 ${base} 新的提交`,
    pushTitle: (branch: string, remote: string) => `把分支 ${branch} 推送到 ${remote}？`,
    pushDetail: (remote: string, branch: string) => `这个分支还没有推送过，创建 PR 前要先推送（git push -u ${remote} ${branch}）。`,
    pushAndCreate: '推送并创建 PR',
    declined: '没有推送，也没有创建 PR',
    pushFailed: '推送失败',
    pushFailedWith: (output: string) => `推送失败：${output}`,
    createFailed: (output: string) => `gh 没能创建 PR：${output}`,
    exitCode: (code: number) => `退出码 ${code}`,
    busy: '正在提交或推送',
    detachedCommit: '处于分离 HEAD：先切到一个分支再提交',
    conflicts: '有没解决的冲突：先解决再提交',
    nothingTicked: '勾选的文件已经没有改动了',
    stageFailed: '没能暂存勾选的文件',
    commitFailed: '提交没有成功（git hook 或 git 报错）',
    detachedPush: '处于分离 HEAD，没有分支可以推送',
    isBasePush: '这是基线分支本身：Wavi 不往基线分支推送',
    behind: (remote: string, count?: number) =>
      `${remote} 上的分支有${count === undefined ? '' : ` ${count} 个`}本地没有的提交：先拉取或 rebase，再推送`,
    nothingToPush: '没有要推送的提交',
    pushedTo: (where: string) => `已推送到 ${where}`,
    failedWith: (what: string, output: string) => `${what}：${output}`,
    notShown: '这个 worktree 没有在 Wavi 里显示',
    fetchFailed: (name: string, why: string) => `没能获取 ${name}：${why}`,
    handlingPr: '正在处理这个 PR',
    noOpenPr: '这个分支没有打开的 PR',
    listSeparator: '；',
    autoMergeFailed: '没能打开自动合并',
    queued: (n: number) => `PR #${n} 已进入合并队列`,
    autoMerge: (n: number) => `检查通过后 GitHub 会合并 PR #${n}`,
    mergeFailed: 'GitHub 没有合并',
    branchSwitched: 'worktree 已经切到别的分支',
    otherUpstream: '分支的上游不是同名的远程分支',
    branchMoved: '远程分支有别人推的新提交',
    alreadyMerged: (n: number) => `PR #${n} 已经合并`,
    notThisPr: (n: number) => `PR #${n} 不是这个分支打开的 PR`,
    merged: (n: number) => `已合并 PR #${n}`
  },
  en: {
    noDetails: (n: number) => `Couldn't read the details of PR #${n}`,
    invalid: 'Invalid request',
    ghMissing: "Can't find gh: install GitHub CLI and run gh auth login",
    ghSignedOut: 'gh is not signed in: run gh auth login in a terminal',
    creating: 'Creating the PR',
    notWorktree: 'Not a worktree of this project',
    detachedPr: 'Detached HEAD: no branch to open a PR from',
    isBasePr: 'This is the base branch itself: no changes to open a PR for',
    noRemote: 'No remote: the branch has nowhere to push',
    notGitHub: (remote: string) => `The remote ${remote} isn't on GitHub`,
    noBase: (base: string) => `Can't find the base branch ${base}`,
    nothingAhead: (base: string) => `The branch has no commits newer than ${base}`,
    pushTitle: (branch: string, remote: string) => `Push the branch ${branch} to ${remote}?`,
    pushDetail: (remote: string, branch: string) =>
      `This branch hasn't been pushed yet; it has to be pushed before a PR can be created (git push -u ${remote} ${branch}).`,
    pushAndCreate: 'Push and create PR',
    declined: 'Nothing pushed and no PR created',
    pushFailed: 'Push failed',
    pushFailedWith: (output: string) => `Push failed: ${output}`,
    createFailed: (output: string) => `gh couldn't create the PR: ${output}`,
    exitCode: (code: number) => `exit code ${code}`,
    busy: 'Committing or pushing',
    detachedCommit: 'Detached HEAD: switch to a branch before committing',
    conflicts: 'There are unresolved conflicts: resolve them before committing',
    nothingTicked: 'The ticked files no longer have changes',
    stageFailed: "Couldn't stage the ticked files",
    commitFailed: 'The commit failed (a git hook or git reported an error)',
    detachedPush: 'Detached HEAD: no branch to push',
    isBasePush: "This is the base branch itself: Wavi doesn't push to the base branch",
    behind: (remote: string, count?: number) =>
      `The branch on ${remote} has ${count === undefined ? '' : `${count} `}${count === 1 ? 'commit' : 'commits'} you don't have locally: pull or rebase, then push`,
    nothingToPush: 'No commits to push',
    pushedTo: (where: string) => `Pushed to ${where}`,
    failedWith: (what: string, output: string) => `${what}: ${output}`,
    notShown: "This worktree isn't shown in Wavi",
    fetchFailed: (name: string, why: string) => `Couldn't fetch ${name}: ${why}`,
    handlingPr: 'Handling this PR',
    noOpenPr: 'This branch has no open PR',
    listSeparator: '; ',
    autoMergeFailed: "Couldn't turn on auto-merge",
    queued: (n: number) => `PR #${n} is in the merge queue`,
    autoMerge: (n: number) => `GitHub will merge PR #${n} once the checks pass`,
    mergeFailed: "GitHub didn't merge",
    branchSwitched: 'The worktree has switched to another branch',
    otherUpstream: "The branch's upstream is not the remote branch of the same name",
    branchMoved: 'The remote branch has new commits from someone else',
    alreadyMerged: (n: number) => `PR #${n} is already merged`,
    notThisPr: (n: number) => `PR #${n} is not this branch's open PR`,
    merged: (n: number) => `Merged PR #${n}`
  }
})

const GH_TIMEOUT_MS = 30_000
const PUSH_TIMEOUT_MS = 120_000
/** A commit runs the repository's hooks (lint, tests): they get this long. */
const COMMIT_TIMEOUT_MS = 5 * 60_000
/** A gh that was missing or signed out is looked at again after this long (when asked, or on focus). */
const GH_RECHECK_MS = 60_000
/** A ready gh is asked about its hosts again, when a remote's host is not among them, at most this often. */
const GH_HOSTS_RECHECK_MS = 10 * 60_000
/** Explicit refreshes (Git · 变更 opened) closer together than this reuse the last answer. */
const REFRESH_MIN_MS = 10_000
/** On window focus, worktrees not checked for this long are checked again. */
const FOCUS_REFRESH_MS = 60_000
/** gh processes at once. */
const GH_CONCURRENCY = 2

async function ghEnv(): Promise<Record<string, string>> {
  return buildPtyEnv(process.env, {
    PATH: await searchPath(),
    // Never a prompt, a pager, a spinner, colors or an update check: gh answers and exits.
    GH_PROMPT_DISABLED: '1',
    GH_NO_UPDATE_NOTIFIER: '1',
    GH_NO_EXTENSION_UPDATE_NOTIFIER: '1',
    GH_SPINNER_DISABLED: '1',
    GH_PAGER: 'cat',
    NO_COLOR: '1',
    CLICOLOR: '0',
    GIT_TERMINAL_PROMPT: '0',
    // The git gh runs (pushes in `gh pr create`, `gh pr merge`) speaks English, as Wavi's own git does.
    ...ENGLISH_LOCALE
  })
}

let ghSlots = GH_CONCURRENCY
const ghQueue: (() => void)[] = []

export async function gh(args: string[], options: { cwd?: string; tail?: number; timeout?: number; input?: string } = {}): Promise<Ran> {
  const bin = ghBin
  if (!bin) return { code: -1, stdout: '', stderr: 'gh not found' }
  if (ghSlots === 0) await new Promise<void>((resolve) => ghQueue.push(resolve))
  else ghSlots--
  try {
    return await runProcess(bin, args, { cwd: options.cwd ?? homedir(), env: await ghEnv(), timeout: options.timeout ?? GH_TIMEOUT_MS, tail: options.tail, input: options.input })
  } finally {
    const next = ghQueue.shift()
    if (next) next()
    else ghSlots++
  }
}

// ── is gh usable ────────────────────────────────────────────────────────────────────────────────────────────────

/** The hosts gh is logged in to (`gh auth status`), lower case: a GitHub Enterprise host is on GitHub only while gh knows it. */
let ghHosts: ReadonlySet<string> = new Set()
let ghState: GhState = 'checking'
let ghBin: string | null = null
let ghCheckedAt = 0
let ghProbe: Promise<GhState> | null = null

function broadcastGh(state: GhState): void {
  for (const window of BrowserWindow.getAllWindows()) {
    if (!window.isDestroyed()) window.webContents.send(PR_IPC.ghChanged, state)
  }
}

/**
 * Whether gh is installed and logged in. A ready gh is not asked again unless `force`; a missing or signed-out one
 * at most once per GH_RECHECK_MS. `TR_GH=off` (e2e) behaves as if gh were not installed.
 */
export function detectGh(force = false): Promise<GhState> {
  if (ghProbe) return ghProbe
  if (!force && (ghState === 'ready' || (ghState !== 'checking' && Date.now() - ghCheckedAt < GH_RECHECK_MS))) return Promise.resolve(ghState)
  ghProbe = (async () => {
    let next: GhState
    let hosts: ReadonlySet<string> = new Set()
    if (process.env.TR_GH === 'off') {
      ghBin = null
      next = 'missing'
    } else {
      ghBin = executableOnPath(await searchPath(), 'gh')
      if (!ghBin) next = 'missing'
      else {
        // `--active` (gh ≥ 2.40) ignores other accounts' trouble; an older gh rejects the flag and is asked without it.
        let ran = await gh(['auth', 'status', '--active'], { timeout: 15_000 })
        if (ran.code !== 0 && /unknown flag/i.test(`${ran.stdout}\n${ran.stderr}`)) ran = await gh(['auth', 'status'], { timeout: 15_000 })
        const printed = `${ran.stdout}\n${ran.stderr}`
        next = ran.code !== 0 && isSignedOut(printed) ? 'signed-out' : 'ready'
        hosts = ghLoggedInHosts(printed)
      }
    }
    ghCheckedAt = Date.now()
    ghHosts = hosts
    const changed = next !== ghState
    ghState = next
    if (changed) broadcastGh(next)
    return next
  })().finally(() => {
    ghProbe = null
  })
  return ghProbe
}

/** The hosts `gh auth status` says it is logged in to, lower case: "Logged in to HOST account NAME" (gh ≥ 2.40) or "… as NAME". */
export function ghLoggedInHosts(printed: string): Set<string> {
  return new Set([...printed.matchAll(/Logged in to (\S+) (?:account|as) /g)].map((m) => m[1]!.toLowerCase()))
}

// ── a worktree's branch ─────────────────────────────────────────────────────────────────────────────────────────

interface BranchInfo {
  /** The worktree's real path. */
  cwd: string
  branch: string | null
  /** The branch it is proposed into: `branch.<name>.base`, else the project's main branch. */
  base: string | null
  /** The upstream's remote and branch on it (`refs/heads/…`); null without an upstream. */
  remote: string | null
  remoteRef: string | null
}

async function realOrSelf(path: string): Promise<string> {
  return realpath(path).catch(() => path)
}

/** The worktree's branch facts, or null when `worktree` is not a worktree of the project at `root`. */
export async function branchInfo(target: PrTarget): Promise<BranchInfo | null> {
  if (!isProjectRoot(target.root)) return null
  const root = await realOrSelf(target.root)
  const listing = await git(root, ['worktree', 'list', '--porcelain'])
  if (listing.code !== 0) return null
  const entries = parseWorktreePorcelain(listing.stdout)
  const wanted = await realOrSelf(target.worktree)
  const reals = await Promise.all(entries.map((e) => realOrSelf(e.path)))
  const index = reals.findIndex((real, i) => !entries[i]!.bare && (real === wanted || entries[i]!.path === target.worktree))
  if (index < 0) return null
  const entry = entries[index]!
  const cwd = reals[index]!
  if (!entry.branch) return { cwd, branch: null, base: null, remote: null, remoteRef: null }
  const branch = entry.branch
  // The upstream from the config, not %(upstream): git leaves that empty when no fetch refspec maps the branch to a
  // remote-tracking ref (a single-branch or shallow clone), and the branch was pushed all the same.
  const [heads, originHead, baseConfig, remote, remoteRef] = await Promise.all([
    gitOut(root, ['for-each-ref', '--format=%(refname:short)', 'refs/heads']),
    gitOut(root, ['symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD']),
    gitOut(root, ['config', '--get-regexp', '^branch\\..*\\.base$']),
    gitOut(root, ['config', '--get', `branch.${branch}.remote`]).then((out) => out.trim()),
    gitOut(root, ['config', '--get', `branch.${branch}.merge`]).then((out) => out.trim())
  ])
  const mainIndex = mainWorktreeIndex(entries)
  const main = pickMainBranch(heads.split('\n').filter(Boolean), originHead.trim() || null, mainIndex === null ? null : entries[mainIndex]!.branch)
  const base = parseBaseConfig(baseConfig)[branch] ?? main
  // A branch made with `git switch -c x origin/main` tracks main: that is where it started, not where it is pushed.
  // Treating it as the branch's own would push the work straight to main (and look for PRs whose head is main).
  const shared = new Set([base, main].filter((b): b is string => Boolean(b)).map((b) => `refs/heads/${b}`))
  const tracked = remote && remoteRef?.startsWith('refs/heads/') && !shared.has(remoteRef) ? { remote, remoteRef } : null
  return { cwd, branch, base, remote: tracked?.remote ?? null, remoteRef: tracked?.remoteRef ?? null }
}

/**
 * `url` as a GitHub repository: github.com or a host gh is logged in to; null for GitLab, Bitbucket and the like. A host
 * gh did not list is asked about again once the list is GH_HOSTS_RECHECK_MS old (a login made while Wavi runs).
 */
export async function gitHubRepoFromUrl(url: string): Promise<GitHubRepo | null> {
  const repo = repoFromRemoteUrl(url.trim())
  if (!repo) return null
  if (repo.host === 'github.com') return repo
  if ((await detectGh()) === 'ready' && !ghHosts.has(repo.host) && Date.now() - ghCheckedAt >= GH_HOSTS_RECHECK_MS) await detectGh(true)
  return ghHosts.has(repo.host) ? repo : null
}

/** Where the PR lives (gh's set-default remote, else the branch's remote) and, in a fork workflow, the head's owner. */
export async function prRepoFor(cwd: string, remote: string): Promise<{ repo: GitHubRepo; headOwner: string | null } | null> {
  const [url, resolved] = await Promise.all([gitOut(cwd, ['remote', 'get-url', '--', remote]), gitOut(cwd, ['config', '--get-regexp', '^remote\\..*\\.gh-resolved$'])])
  const head = await gitHubRepoFromUrl(url)
  if (!head) return null
  const baseRemote = ghResolvedRemote(resolved)
  const repo = baseRemote && baseRemote !== remote ? await gitHubRepoFromUrl(await gitOut(cwd, ['remote', 'get-url', '--', baseRemote])) : head
  if (!repo) return null
  const same = repo.host === head.host && repo.owner.toLowerCase() === head.owner.toLowerCase() && repo.name.toLowerCase() === head.name.toLowerCase()
  return { repo, headOwner: same ? null : head.owner }
}

/** `gh pr list --head`: the branch's PR (null when it has none), or an error message. */
async function listPr(repo: GitHubRepo, headOwner: string | null, headBranch: string): Promise<{ pr: PullRequestInfo | null } | { error: string }> {
  const ran = await gh(['pr', 'list', `--repo=${repoArg(repo)}`, `--head=${headBranch}`, '--state=all', '--limit=10', `--json=${PR_JSON_FIELDS}`])
  // All main kept of it (not its last lines): the classifier reads the whole and shows its tail.
  if (ran.code !== 0) return { error: (ran.stderr.trim() || ran.stdout.trim()) || `gh exited with ${ran.code}` }
  try {
    return { pr: pickPullRequest(JSON.parse(ran.stdout) as unknown, headOwner) }
  } catch {
    return { error: 'gh printed no JSON' }
  }
}

/** Review threads, merge state and the repository's merge options of an open PR (PRD F16 v1.63); null when gh failed. */
async function prDetails(repo: GitHubRepo, number: number): Promise<{ details: PrDetails | null } | { error: string }> {
  const ran = await gh([
    'api',
    'graphql',
    `--hostname=${repo.host}`,
    '-f',
    `query=${PR_DETAILS_QUERY}`,
    '-f',
    `owner=${repo.owner}`,
    '-f',
    `name=${repo.name}`,
    '-F',
    `number=${number}`
  ])
  // All main kept of it (not its last lines): the classifier reads the whole and shows its tail.
  if (ran.code !== 0) return { error: (ran.stderr.trim() || ran.stdout.trim()) || `gh exited with ${ran.code}` }
  try {
    return { details: parsePrDetails(JSON.parse(ran.stdout) as unknown) }
  } catch {
    return { error: 'gh printed no JSON' }
  }
}

// ── watching ────────────────────────────────────────────────────────────────────────────────────────────────────

/** A window watching worktrees (WebContents in the app; a stub in tests). */
export interface PrWatcher {
  send(channel: string, payload: unknown): void
  isDestroyed(): boolean
}

interface Entry {
  target: PrTarget
  status: PrStatus | null
  failures: number
  timer: ReturnType<typeof setTimeout> | null
  inFlight: Promise<PrStatus | null> | null
  lastCheck: number
  /** From the last check that reached gh: where `failure()` reads logs. */
  repo: GitHubRepo | null
  /** When the polls started failing (the first failure in a row); null while they work. */
  errorSince: number | null
}

const entries = new Map<string, Entry>()
const watchers = new Map<PrWatcher, Set<string>>()
/** Every gh call waits until then (GitHub said "rate limit"). */
let pausedUntil = 0

/** The open (or draft) PR number the last check of a watched worktree found, or null (also when it is not watched). */
export function openPrNumber(worktree: string): number | null {
  const pr = entries.get(worktree)?.status?.pr
  return pr && (pr.state === 'open' || pr.state === 'draft') ? pr.number : null
}

/** When the pause after a GitHub rate limit ends (a time in the past: not paused). */
export function ghPausedUntil(): number {
  return pausedUntil
}

/** A gh call hit GitHub's rate limit: every gh call waits, as after one of this file's own. */
export function pauseGhForRateLimit(): void {
  pausedUntil = Date.now() + PR_POLL.rateLimitMs
}

function focused(): boolean {
  return BrowserWindow.getFocusedWindow() !== null
}

function broadcast(status: PrStatus): void {
  for (const [watcher, worktrees] of watchers) {
    if (worktrees.has(status.worktree) && !watcher.isDestroyed()) watcher.send(PR_IPC.status, status)
  }
}

function schedule(entry: Entry, delay?: number): void {
  if (entry.timer) clearTimeout(entry.timer)
  const wait = delay ?? Math.max(nextPollDelay({ pr: entry.status?.pr ?? null, focused: focused(), failures: entry.failures }), pausedUntil - Date.now())
  entry.timer = setTimeout(() => {
    entry.timer = null
    void checkEntry(entry)
  }, wait)
  entry.timer.unref?.()
}

/** `error`: the PR was read but a part of it (its details) could not be, in words; the status says so until it can. */
function setStatus(entry: Entry, branch: string | null, pr: PullRequestInfo | null, local?: PrStatus['local'], error?: string): PrStatus {
  const previous = entry.status
  const since = error ? (entry.errorSince ??= Date.now()) : null
  const status: PrStatus = {
    worktree: entry.target.worktree,
    branch,
    pr,
    checkedAt: Date.now(),
    ...(local ? { local } : {}),
    ...(error && since !== null ? { error: { message: error, since } } : {})
  }
  entry.status = status
  entry.errorSince = since
  const sameLocal = JSON.stringify(previous?.local) === JSON.stringify(status.local)
  const sameError = previous?.error?.message === status.error?.message && previous?.error?.since === status.error?.since
  if (!previous || previous.branch !== branch || !samePullRequest(previous.pr, pr) || !sameLocal || !sameError) broadcast(status)
  return status
}

/**
 * A poll that failed: the last status that was read stays (shown as stale), with what gh said in words and since when
 * the polls have been failing. Sent to the windows when the sentence changes or the failures start.
 */
function setPollError(entry: Entry, output: string, context: GitFailureContext, branch: string | null): PrStatus {
  const previous = entry.status
  const since = (entry.errorSince ??= Date.now())
  const message = classifyGitFailure('pr-status', output, context).message
  const status: PrStatus = previous
    ? { ...previous, error: { message, since } }
    : { worktree: entry.target.worktree, branch, pr: null, checkedAt: Date.now(), error: { message, since } }
  entry.status = status
  if (previous?.error?.message !== message || previous.error.since !== since) broadcast(status)
  return status
}

async function checkOnce(entry: Entry): Promise<PrStatus | null> {
  if ((await detectGh()) !== 'ready' || Date.now() < pausedUntil) return entry.status
  const info = await branchInfo(entry.target)
  if (!info) return setStatus(entry, null, null)
  // The base branch itself (the main checkout) does not get PRs; a branch nobody pushed has none on GitHub.
  if (!info.branch || !info.remote || !info.remoteRef || info.branch === info.base) {
    entry.failures = 0
    return setStatus(entry, info.branch, null)
  }
  const where = await prRepoFor(info.cwd, info.remote)
  if (!where) {
    entry.failures = 0
    return setStatus(entry, info.branch, null)
  }
  entry.repo = where.repo
  const found = await listPr(where.repo, where.headOwner, info.remoteRef.slice('refs/heads/'.length))
  if ('error' in found) {
    entry.failures++
    if (isRateLimited(found.error)) pausedUntil = Date.now() + PR_POLL.rateLimitMs
    if (isSignedOut(found.error)) void detectGh(true)
    return setPollError(entry, found.error, { base: info.base ?? 'main', remote: info.remote }, info.branch)
  }
  entry.failures = 0
  let pr = found.pr
  /** The details could not be read and none are known: 合并 PR #N… says why rather than waiting on them. */
  let detailsError: string | undefined
  if (pr && (pr.state === 'open' || pr.state === 'draft')) {
    const more = await prDetails(where.repo, pr.number)
    if ('details' in more && more.details) pr = { ...pr, details: more.details }
    else {
      // Keep what the last check knew about the same PR rather than flashing its threads away.
      const known = entry.status?.pr
      if (known?.number === pr.number && known.details) pr = { ...pr, details: known.details }
      if ('error' in more && isRateLimited(more.error)) pausedUntil = Date.now() + PR_POLL.rateLimitMs
      if ('error' in more && !pr.details) detailsError = classifyGitFailure('pr-status', more.error, { base: info.base ?? 'main', remote: info.remote }).message
      // gh answered but not with the PR's details (pullRequest null, a field missing): no less a failure than a failed call.
      else if (!pr.details) detailsError = pick(M).noDetails(pr.number)
    }
  }
  let local: PrStatus['local']
  if (pr && (pr.details || pr.state === 'merged' || pr.state === 'closed')) {
    const head = (await gitOut(info.cwd, ['rev-parse', '--verify', '--quiet', `refs/heads/${info.branch}`])).trim()
    // A merged or closed PR: the local head, so the chain can tell the PR's work from commits made after it.
    if (head && pr.details) local = { head, remoteAhead: pr.details.headOid !== head && !(await localHas(info.cwd, pr.details.headOid, info.branch)) }
    else if (head) local = { head, remoteAhead: false }
  }
  const wasOpen = entry.status?.pr?.number === pr?.number && (entry.status?.pr?.state === 'open' || entry.status?.pr?.state === 'draft')
  const status = setStatus(entry, info.branch, pr, local, detailsError)
  // Merged on GitHub (auto-merge, the queue, or someone else): bring the base here too, as after Wavi's own merge. Nobody
  // waits on this poll: a base that could not follow is logged (the preflight counts it as behind its upstream).
  if (wasOpen && pr?.state === 'merged' && info.base) {
    const caught = await catchUpMergedBase(info.cwd, info.branch, info.base)
    if (caught && !caught.ok) console.error(`[pull-requests] ${info.base} did not catch up after PR #${pr.number} was merged:`, caught.message)
  }
  return status
}

/** Checks one worktree now (one check per worktree at a time) and schedules the next. */
function checkEntry(entry: Entry): Promise<PrStatus | null> {
  if (entry.inFlight) return entry.inFlight
  if (entry.timer) {
    clearTimeout(entry.timer)
    entry.timer = null
  }
  entry.inFlight = checkOnce(entry)
    .catch((error: unknown) => {
      entry.failures++
      return setPollError(entry, error instanceof Error ? error.message : String(error), { base: 'main', remote: null }, entry.status?.branch ?? null)
    })
    .finally(() => {
      entry.inFlight = null
      entry.lastCheck = Date.now()
      if (entries.get(entry.target.worktree) === entry) schedule(entry)
    })
  return entry.inFlight
}

function prune(): void {
  const wanted = new Set<string>()
  for (const set of watchers.values()) for (const worktree of set) wanted.add(worktree)
  for (const [worktree, entry] of entries) {
    if (wanted.has(worktree)) continue
    if (entry.timer) clearTimeout(entry.timer)
    entries.delete(worktree)
  }
}

/** The worktrees `watcher` shows (replacing its earlier list). New ones are checked soon, a little apart. */
export function watchTargets(watcher: PrWatcher, raw: unknown): void {
  const targets = parsePrTargets(raw)
  if (!targets) return
  const mine = new Set<string>()
  let fresh = 0
  for (const target of targets) {
    if (!isProjectRoot(target.root)) continue
    mine.add(target.worktree)
    const known = entries.get(target.worktree)
    if (known) {
      if (known.target.root !== target.root) known.target = target
      continue
    }
    const entry: Entry = { target, status: null, failures: 0, timer: null, inFlight: null, lastCheck: 0, repo: null, errorSince: null }
    entries.set(target.worktree, entry)
    schedule(entry, 300 * fresh++)
  }
  watchers.set(watcher, mine)
  prune()
}

export function unwatch(watcher: PrWatcher): void {
  watchers.delete(watcher)
  prune()
}

/** Ask about a watched worktree now, unless it was asked a moment ago or GitHub asked us to wait. */
export function refreshWorktree(worktree: unknown): void {
  if (typeof worktree !== 'string') return
  const entry = entries.get(worktree)
  if (!entry || entry.inFlight || Date.now() < pausedUntil || Date.now() - entry.lastCheck < REFRESH_MIN_MS) return
  void checkEntry(entry)
}

export function statusesFor(watcher: PrWatcher): PrStatus[] {
  const mine = watchers.get(watcher)
  if (!mine) return []
  return [...mine].map((worktree) => entries.get(worktree)?.status).filter((s): s is PrStatus => Boolean(s))
}

/** Checks a watched worktree and waits for the answer (tests; 让 agent 修复 asks for fresh checks). */
export function checkWorktree(worktree: string): Promise<PrStatus | null> {
  const entry = entries.get(worktree)
  return entry ? checkEntry(entry) : Promise.resolve(null)
}

function onFocus(): void {
  void detectGh().then((state) => {
    if (state !== 'ready') return
    let n = 0
    for (const entry of entries.values()) {
      if (entry.failures > 0 || entry.inFlight || Date.now() - entry.lastCheck < FOCUS_REFRESH_MS) continue
      schedule(entry, 300 * n++)
    }
  })
}

// ── 创建 PR ─────────────────────────────────────────────────────────────────────────────────────────────────────

const creating = new Set<string>()

const blocked = (message: string): PrCreateResult => ({ ok: false, reason: 'blocked', message })

async function countCommits(cwd: string, range: string): Promise<number | null> {
  const ran = await git(cwd, ['rev-list', '--count', range, '--'])
  return ran.code === 0 ? Number(ran.stdout.trim()) || 0 : null
}

/**
 * Pushes the worktree's branch — after the user says yes in a native sheet when it has no upstream yet — and opens a
 * PR into its base with the session title and the commit subjects. An open PR the branch already has is returned.
 */
export async function createPullRequest(raw: unknown, parent?: BrowserWindow | null): Promise<PrCreateResult> {
  const request = parsePrCreateRequest(raw)
  if (!request || !isProjectRoot(request.root)) return blocked(pick(M).invalid)
  const state = await detectGh(true)
  if (state === 'missing') return blocked(pick(M).ghMissing)
  if (state !== 'ready') return blocked(pick(M).ghSignedOut)
  if (creating.has(request.worktree)) return blocked(pick(M).creating)
  creating.add(request.worktree)
  try {
    const info = await branchInfo(request)
    if (!info) return blocked(pick(M).notWorktree)
    const { cwd, branch, base } = info
    if (!branch) return blocked(pick(M).detachedPr)
    if (!base || base === branch) return blocked(pick(M).isBasePr)
    // The remote the preflight named (remoteFor), so 创建 PR is not offered and then refused.
    const remote = await remoteFor(cwd, branch, base)
    if (!remote) return blocked(pick(M).noRemote)
    const where = await prRepoFor(cwd, remote)
    if (!where) return blocked(pick(M).notGitHub(remote))
    const baseRef = (await refExists(cwd, `refs/remotes/${remote}/${base}`)) ? `refs/remotes/${remote}/${base}` : `refs/heads/${base}`
    const ahead = await countCommits(cwd, `${baseRef}..refs/heads/${branch}`)
    if (ahead === null) return blocked(pick(M).noBase(base))
    if (ahead === 0) return blocked(pick(M).nothingAhead(base))

    const headBranch = info.remoteRef ? info.remoteRef.slice('refs/heads/'.length) : branch
    if (info.remoteRef) {
      const existing = await listPr(where.repo, where.headOwner, headBranch)
      if ('pr' in existing && existing.pr && (existing.pr.state === 'open' || existing.pr.state === 'draft')) {
        await refreshAfterCreate(request.worktree)
        return { ok: true, url: existing.pr.url, number: existing.pr.number, existed: true, pushed: false, branch, head: await remoteHead(cwd, remote, branch, headBranch) }
      }
    }

    const env = await pushEnv(cwd)
    // Whether this call is what put the branch on the remote: 撤销 deletes it there only then.
    let published = false
    if (!info.remoteRef) {
      const yes = request.pushApproved === true || await confirm(
        {
          message: pick(M).pushTitle(branch, remote),
          detail: pick(M).pushDetail(remote, branch),
          confirmLabel: pick(M).pushAndCreate
        },
        parent
      )
      if (!yes) return { ok: false, reason: 'declined', message: pick(M).declined }
      // --porcelain says whether the remote branch is new: one pushed earlier without an upstream is not this call's.
      const pushed = await git(cwd, pinned.push('--porcelain', '--set-upstream', '--', remote, `refs/heads/${branch}:refs/heads/${branch}`), { timeout: PUSH_TIMEOUT_MS, env })
      if (pushed.code !== 0) return { ok: false, reason: 'failed', message: pick(M).pushFailedWith(lastLines(pushed.stderr || pushed.stdout)), failure: classified('push', pushed, { base, remote }), step: 'push' }
      published = /^\*\t/m.test(pushed.stdout)
    } else if ((await countCommits(cwd, `refs/remotes/${remote}/${headBranch}..refs/heads/${branch}`)) !== 0) {
      const pushed = await git(cwd, pinned.push('--quiet', '--', remote, `refs/heads/${branch}:${info.remoteRef}`), { timeout: PUSH_TIMEOUT_MS, env })
      if (pushed.code !== 0) return { ok: false, reason: 'failed', message: pick(M).pushFailedWith(lastLines(pushed.stderr || pushed.stdout)), failure: classified('push', pushed, { base, remote }), step: 'push' }
    }

    const sentHead = await remoteHead(cwd, remote, branch, headBranch)
    const subjects = (await gitOut(cwd, ['log', '--reverse', '--max-count=101', '--format=%s', `${baseRef}..refs/heads/${branch}`, '--'])).split('\n').filter(Boolean)
    const head = where.headOwner ? `${where.headOwner}:${headBranch}` : headBranch
    const body = request.body !== undefined ? request.body : prBody(subjects)
    const created = await gh(
      [
        'pr',
        'create',
        `--repo=${repoArg(where.repo)}`,
        `--head=${head}`,
        `--base=${base}`,
        `--title=${prTitle(request.title, branch)}`,
        `--body=${body}`,
        ...(request.draft ? ['--draft'] : [])
      ],
      { cwd, timeout: 60_000 }
    )
    const url = created.code === 0 ? parseCreatedUrl(created.stdout) : null
    if (!url) {
      return {
        ok: false,
        reason: 'failed',
        message: pick(M).createFailed(lastLines(created.stderr || created.stdout) || pick(M).exitCode(created.code)),
        failure: classified('pr-create', created, { base, remote }),
        // The branch is on the remote by now: gh's own call failed, not the push.
        step: 'create'
      }
    }
    await refreshAfterCreate(request.worktree)
    return { ok: true, url: url.url, number: url.number, existed: false, pushed: published, branch, head: sentHead }
  } finally {
    creating.delete(request.worktree)
  }
}

/** `gh pr view --json=headRefName,state`, or null when it printed something else. */
function viewedPr(printed: string): { headRefName: string; state: string } | null {
  try {
    const { headRefName, state } = JSON.parse(printed) as Record<string, unknown>
    return typeof headRefName === 'string' && typeof state === 'string' ? { headRefName, state } : null
  } catch {
    return null
  }
}

/** The commit the remote branch is at, as the push (or the last fetch) left its tracking ref; else the local head. */
async function remoteHead(cwd: string, remote: string, branch: string, headBranch: string): Promise<string> {
  const read = async (ref: string): Promise<string> => (await gitOut(cwd, ['rev-parse', '--verify', '--quiet', ref])).trim()
  return (await read(`refs/remotes/${remote}/${headBranch}`).catch(() => '')) || read(`refs/heads/${branch}`)
}

/** A failure's words; one no rule names is git's or gh's own line, as no step word in git-failures fits 撤销. */
function closeError(step: 'push' | 'pr-status', ran: Ran, context: GitFailureContext): string {
  const failure = classified(step, ran, context)
  return failure.kind === 'unknown' ? lastLines(ran.stderr || ran.stdout) || pick(M).exitCode(ran.code) : failure.message
}

/**
 * 撤销 of 创建 PR (PRD F16 v1.272): `gh pr close`, then — for a branch that creation put on the remote — the remote
 * branch and the local upstream config. Not `gh pr close --delete-branch`, which deletes the local branch too.
 */
export async function closePullRequest(raw: unknown): Promise<PrCloseResult> {
  const request = parsePrCloseRequest(raw)
  const refused = (message: string): PrCloseResult => ({ ok: false, message })
  if (!request || !isProjectRoot(request.root)) return refused(pick(M).invalid)
  const state = await detectGh()
  if (state === 'missing') return refused(pick(M).ghMissing)
  if (state !== 'ready') return refused(pick(M).ghSignedOut)
  if (creating.has(request.worktree)) return refused(pick(M).busy)
  creating.add(request.worktree)
  try {
    const info = await branchInfo(request)
    if (!info) return refused(pick(M).notWorktree)
    const { cwd, branch, base } = info
    if (!branch || !base) return refused(pick(M).detachedPr)
    const remote = info.remote ?? (await remoteFor(cwd, branch, base))
    if (!remote) return refused(pick(M).noRemote)
    const where = await prRepoFor(cwd, remote)
    if (!where) return refused(pick(M).notGitHub(remote))
    const context = { base, remote }
    // Only this branch's own PR, while it is open: the number comes from the window.
    const viewed = await gh(['pr', 'view', String(request.number), `--repo=${repoArg(where.repo)}`, '--json=headRefName,state'], { cwd })
    if (viewed.code !== 0) return refused(closeError('pr-status', viewed, context))
    const found = viewedPr(viewed.stdout)
    if (found?.state === 'MERGED') return refused(pick(M).alreadyMerged(request.number))
    // The head is named after the local branch, or after its upstream's branch when that is called otherwise.
    const heads = [request.branch, ...(branch === request.branch && info.remoteRef ? [info.remoteRef.slice('refs/heads/'.length)] : [])]
    if (found?.state !== 'OPEN' || !heads.includes(found.headRefName)) return refused(pick(M).notThisPr(request.number))
    const closed = await gh(['pr', 'close', String(request.number), `--repo=${repoArg(where.repo)}`], { cwd, timeout: 60_000 })
    if (closed.code !== 0) return refused(closeError('pr-status', closed, context))
    let branchDeleted = false
    let branchError: string | undefined
    if (request.deleteRemoteBranch) {
      // Only the branch the creation pushed: never whatever the worktree has switched to since.
      const ref = `refs/heads/${request.branch}`
      if (branch !== request.branch || request.branch === base) branchError = pick(M).branchSwitched
      else if (info.remoteRef && info.remoteRef !== ref) branchError = pick(M).otherUpstream
      else {
        // Leased on what the creation left there: a branch someone has pushed to since is left alone.
        const deleted = await git(cwd, pinned.push('--quiet', `--force-with-lease=${ref}:${request.head}`, '--delete', '--', remote, ref), { timeout: PUSH_TIMEOUT_MS, env: await pushEnv(cwd) })
        if (deleted.code !== 0) branchError = /stale info|\[rejected\]/i.test(deleted.stderr) ? pick(M).branchMoved : closeError('push', deleted, context)
        else {
          branchDeleted = true
          // The branch reads as never pushed again.
          if (info.remoteRef) await git(cwd, ['branch', '--unset-upstream', request.branch])
        }
      }
    }
    await refreshAfterCreate(request.worktree)
    return { ok: true, branchDeleted, ...(branchError ? { branchError } : {}) }
  } finally {
    creating.delete(request.worktree)
  }
}

/** The repository's PR template from the worktree (GitHub's locations, any case), or null. */
export async function prTemplate(cwd: string): Promise<string | null> {
  const listed = (await gitOut(cwd, ['ls-files', '--', '.github', 'docs', '*.md'])).split('\n').filter(Boolean)
  for (const wanted of PR_TEMPLATE_PATHS) {
    const path = listed.find((p) => p.toLowerCase() === wanted)
    if (!path) continue
    const text = await readFile(join(cwd, path), 'utf8').catch(() => null)
    if (text !== null && text.trim() !== '') return text.slice(0, 20_000)
  }
  return null
}

/** 创建 PR 面板 (PRD F16 v1.63): the branch, its base, whether it was pushed, and the body to start from. */
export async function prDraft(raw: unknown): Promise<PrDraft> {
  const target = parsePrTarget(raw)
  if (!target || !isProjectRoot(target.root)) return { ok: false, message: pick(M).invalid }
  const info = await branchInfo(target)
  if (!info) return { ok: false, message: pick(M).notWorktree }
  const { cwd, branch, base } = info
  if (!branch) return { ok: false, message: pick(M).detachedPr }
  if (!base || base === branch) return { ok: false, message: pick(M).isBasePr }
  const remote = await remoteFor(cwd, branch, base)
  if (!remote) return { ok: false, message: pick(M).noRemote }
  const baseRef = (await refExists(cwd, `refs/remotes/${remote}/${base}`)) ? `refs/remotes/${remote}/${base}` : `refs/heads/${base}`
  const [log, template, files, pushState] = await Promise.all([
    gitOut(cwd, ['log', '--reverse', '--max-count=101', '--format=%s', `${baseRef}..refs/heads/${branch}`, '--']),
    prTemplate(cwd),
    uncommittedFiles(cwd),
    pushCounts(cwd, branch, info.remoteRef ? { remote, remoteRef: info.remoteRef } : null)
  ])
  const subjects = log.split('\n').filter(Boolean)
  return {
    ok: true,
    branch,
    base,
    remote,
    pushed: info.remoteRef !== null,
    body: template ?? prBody(subjects),
    fromTemplate: template !== null,
    subjects,
    files: files.slice(0, MAX_SHIP_FILES),
    filesOmitted: Math.max(0, files.length - MAX_SHIP_FILES),
    ...pushState
  }
}

/** The worktree's uncommitted files, untracked ones included (one by one, not as folders). */
export async function uncommittedFiles(cwd: string): Promise<ShipFile[]> {
  const ran = await git(cwd, ['status', '--porcelain=v1', '-z', '--untracked-files=all', '--ignore-submodules=dirty'])
  return ran.code === 0 ? parseStatusZ(ran.stdout) : []
}

/** Commits not pushed yet (null: never pushed) and commits on the remote branch the local one does not have. */
async function pushCounts(cwd: string, branch: string, upstream: { remote: string; remoteRef: string } | null): Promise<{ unpushed: number | null; remoteAhead: number }> {
  if (!upstream) return { unpushed: null, remoteAhead: 0 }
  const tracking = `refs/remotes/${upstream.remote}/${upstream.remoteRef.slice('refs/heads/'.length)}`
  if (!(await refExists(cwd, tracking))) return { unpushed: null, remoteAhead: 0 }
  const ran = await git(cwd, ['rev-list', '--left-right', '--count', `${tracking}...refs/heads/${branch}`, '--'])
  const counts = ran.code === 0 ? parseAheadBehind(ran.stdout) : null
  return counts ? { unpushed: counts.ahead, remoteAhead: counts.behind } : { unpushed: null, remoteAhead: 0 }
}

// ── 提交 / 推送 (v1.68) ─────────────────────────────────────────────────────────────────────────────────────────

/**
 * Commits the ticked uncommitted files of a session's branch with the user's message: `git add -A` then
 * `git commit --only` on exactly those paths (whatever else the agent staged stays staged), hooks and all, with the
 * login shell's PATH so hooks find their tools. The base branch too (提交 in the project's main checkout); never a
 * detached HEAD, never with conflicts.
 */
export async function commitWorktree(raw: unknown): Promise<PrCommitResult> {
  const request = parsePrCommitRequest(raw)
  const blockedCommit = (message: string): PrCommitResult => ({ ok: false, reason: 'blocked', message })
  if (!request || !isProjectRoot(request.root)) return blockedCommit(pick(M).invalid)
  if (creating.has(request.worktree)) return blockedCommit(pick(M).busy)
  creating.add(request.worktree)
  try {
    const info = await branchInfo(request)
    if (!info) return blockedCommit(pick(M).notWorktree)
    if (!info.branch) return blockedCommit(pick(M).detachedCommit)
    const onBranch = { ...info, branch: info.branch }
    // A commit on the base moves it: held as 合并 and 推送 of the base hold it.
    if (info.base === info.branch) return await withBase(request.root, info.branch, blockedCommit, () => commitPaths(request, onBranch))
    return await commitPaths(request, onBranch)
  } finally {
    creating.delete(request.worktree)
  }
}

/** commitWorktree's commit, once nothing else holds what it moves. */
async function commitPaths(request: PrCommitRequest, info: BranchInfo & { branch: string }): Promise<PrCommitResult> {
  const blockedCommit = (message: string): PrCommitResult => ({ ok: false, reason: 'blocked', message })
  const files = await uncommittedFiles(info.cwd)
  if (files.some((f) => f.status === 'U')) return blockedCommit(pick(M).conflicts)
  const known = new Map(files.map((f) => [f.path, f]))
  const paths = request.paths.filter((path) => known.has(path))
  if (paths.length === 0) return blockedCommit(pick(M).nothingTicked)
  // A staged rename's source is gone from the index already (nothing to add), but the commit must take its removal.
  const sources = paths.map((path) => known.get(path)!.oldPath).filter((p): p is string => Boolean(p))
  const env = { GIT_LITERAL_PATHSPECS: '1', PATH: await searchPath() }
  const fromStdin = ['--pathspec-from-file=-', '--pathspec-file-nul']
  const added = await runProcess('git', ['add', '-A', ...fromStdin], { cwd: info.cwd, env: gitEnv({ ...NO_OPTIONAL_LOCKS, ...env }), timeout: GIT_TIMEOUT_MS, input: paths.join('\0') })
  const context = { base: info.base ?? info.branch, remote: info.remote }
  if (added.code !== 0) return { ok: false, reason: 'failed', message: pick(M).stageFailed, output: outputTail(added), failure: classified('commit', added, context) }
  const committed = await runProcess('git', ['commit', '--only', '--no-edit', `--message=${request.message}`, ...fromStdin], {
    cwd: info.cwd,
    env: gitEnv({ ...NO_OPTIONAL_LOCKS, ...env }),
    timeout: COMMIT_TIMEOUT_MS,
    input: [...new Set([...paths, ...sources])].join('\0')
  })
  if (committed.code !== 0) {
    return { ok: false, reason: 'failed', message: pick(M).commitFailed, output: outputTail(committed), failure: classified('commit', committed, context) }
  }
  const [short, sha] = await Promise.all([['rev-parse', '--short', 'HEAD'], ['rev-parse', 'HEAD']].map(async (args) => (await gitOut(info.cwd, args)).trim()))
  return { ok: true, commit: short!, sha: sha!, subject: commitSubject(request.message) }
}

/** What a failed git or gh call printed (both streams: hooks print to either), classified. */
function classified(step: GitStep, ran: Ran, context: GitFailureContext): GitFailure {
  return classifyGitFailure(step, [ran.stderr.trim(), ran.stdout.trim()].filter(Boolean).join('\n'), context)
}

/** What git and its hooks printed, the end of it (hooks print to either stream). */
function outputTail(ran: Ran): string {
  const lines = `${ran.stdout.trim()}\n${ran.stderr.trim()}`.split('\n').map((line) => stripControl(line).trimEnd())
  return lines.filter((line) => line.trim()).slice(-40).join('\n').slice(-4000)
}

/**
 * Pushes a session's branch — 提交并推送 / 推送 to its open PR, or the chain's 推送. A branch with an upstream goes to
 * it; one never pushed is published to the chain's remote with an upstream (`git push -u <remote> <branch>`: the user
 * clicked 推送). Never the base. Refuses when the remote branch has commits the local one has not (the push would be
 * rejected; pull or rebase first).
 */
export async function pushBranch(raw: unknown): Promise<PrWriteResult> {
  const target = parsePrTarget(raw)
  const refused = (message: string): PrWriteResult => ({ ok: false, reason: 'blocked', message })
  if (!target || !isProjectRoot(target.root)) return refused(pick(M).invalid)
  if (creating.has(target.worktree)) return refused(pick(M).busy)
  creating.add(target.worktree)
  try {
    const info = await branchInfo(target)
    if (!info) return refused(pick(M).notWorktree)
    const { cwd, branch, base } = info
    if (!branch) return refused(pick(M).detachedPush)
    if (!base || base === branch) return refused(pick(M).isBasePush)
    if (!info.remote || !info.remoteRef) {
      const published = await publishBranch(cwd, branch, base)
      if (published.ok) await refreshAfterCreate(target.worktree)
      return published
    }
    // As of the last fetch; a remote that moved since makes git refuse the push below, and that is said too.
    const counts = await pushCounts(cwd, branch, { remote: info.remote, remoteRef: info.remoteRef })
    const behind = pick(M).behind(info.remote)
    if (counts.remoteAhead > 0) return { ok: false, reason: 'blocked', message: pick(M).behind(info.remote, counts.remoteAhead), behind: counts.remoteAhead }
    if (counts.unpushed === 0) return { ok: true, outcome: 'pushed', message: pick(M).nothingToPush }
    const env = await pushEnv(cwd)
    const pushed = await git(cwd, pinned.push('--quiet', '--', info.remote, `refs/heads/${branch}:${info.remoteRef}`), { timeout: PUSH_TIMEOUT_MS, env })
    if (pushed.code !== 0) {
      const output = pushed.stderr || pushed.stdout
      const failure = classified('push', pushed, { base, remote: info.remote })
      if (/non-fast-forward|fetch first|\[rejected\]/i.test(output)) {
        // The remote moved: fetch that branch so the app knows by how much, and can offer 拉取.
        const ref = `refs/remotes/${info.remote}/${info.remoteRef.slice('refs/heads/'.length)}`
        await git(cwd, pinned.fetch('--quiet', '--', info.remote, `+${info.remoteRef}:${ref}`), { timeout: PUSH_TIMEOUT_MS, env })
        const now = await pushCounts(cwd, branch, { remote: info.remote, remoteRef: info.remoteRef })
        return { ok: false, reason: 'blocked', message: behind, failure, ...(now.remoteAhead > 0 ? { behind: now.remoteAhead } : {}) }
      }
      return { ok: false, reason: 'failed', message: pick(M).pushFailedWith(lastLines(output)), failure }
    }
    await refreshAfterCreate(target.worktree)
    return { ok: true, outcome: 'pushed', message: pick(M).pushedTo(`${info.remote}/${info.remoteRef.slice('refs/heads/'.length)}`) }
  } finally {
    creating.delete(target.worktree)
  }
}

/** 推送 of a branch never pushed: `git push -u <remote> <branch>` to the remote the chain pushes to (remoteFor). */
async function publishBranch(cwd: string, branch: string, base: string): Promise<PrWriteResult> {
  const remote = await remoteFor(cwd, branch, base)
  if (!remote) return { ok: false, reason: 'blocked', message: GIT_TEXT.noRemotePush }
  const pushed = await git(cwd, pinned.push('--quiet', '--set-upstream', '--', remote, `refs/heads/${branch}:refs/heads/${branch}`), {
    timeout: PUSH_TIMEOUT_MS,
    env: await pushEnv(cwd)
  })
  if (pushed.code !== 0) {
    const failure = classified('push', pushed, { base, remote })
    return { ok: false, reason: failure.kind === 'non-fast-forward' ? 'blocked' : 'failed', message: failure.message, failure }
  }
  return { ok: true, outcome: 'pushed', message: pick(M).pushedTo(`${remote}/${branch}`) }
}

async function refreshAfterCreate(worktree: string): Promise<void> {
  const entry = entries.get(worktree)
  if (!entry) return
  if (entry.inFlight) await entry.inFlight
  await checkEntry(entry)
}

// ── writing to GitHub (v1.63) ───────────────────────────────────────────────────────────────────────────────────

const writing = new Set<string>()

const writeBlocked = (message: string): PrWriteResult => ({ ok: false, reason: 'blocked', message })
const writeFailed = (what: string, ran: Ran, step: GitStep, context: GitFailureContext): PrWriteResult => ({
  ok: false,
  reason: 'failed',
  message: pick(M).failedWith(what, lastLines(ran.stderr || ran.stdout) || pick(M).exitCode(ran.code)),
  failure: classified(step, ran, context)
})

/** The watched entry of a validated target, freshly checked, with gh ready. */
async function freshEntry(where: { root: string; worktree: string }): Promise<Entry | PrWriteResult> {
  if (!isProjectRoot(where.root)) return writeBlocked(pick(M).invalid)
  const state = await detectGh()
  if (state === 'missing') return writeBlocked(pick(M).ghMissing)
  if (state !== 'ready') return writeBlocked(pick(M).ghSignedOut)
  const entry = entries.get(where.worktree)
  if (!entry || entry.target.root !== where.root) return writeBlocked(pick(M).notShown)
  if (entry.inFlight) await entry.inFlight
  await checkEntry(entry)
  return entry
}

/** Whether `oid` is a commit the local branch already has (fetching the remote branch first is the user's call). */
async function localHas(cwd: string, oid: string, branch: string): Promise<boolean> {
  if (!(await refExists(cwd, oid))) return false
  return (await git(cwd, ['merge-base', '--is-ancestor', oid, `refs/heads/${branch}`])).code === 0
}

/** Whether the local base followed its remote: moved or not, or why it could not (in words, and git's failure). */
export type CatchUp = { ok: true; moved: boolean } | { ok: false; message: string; failure?: GitFailure }

/**
 * After a merge (and in 同步): fetch the base (unless the caller just fetched `remote`), then fast-forward the local base
 * branch when nothing is in the way (fastForwardBase). A base with nothing new does not move and is fine; otherwise why
 * it could not move is returned.
 */
export async function catchUpBase(cwd: string, remote: string, base: string, options: { fetched?: boolean } = {}): Promise<CatchUp> {
  const tracking = `refs/remotes/${remote}/${base}`
  const name = `${remote}/${base}`
  if (!options.fetched) {
    const fetched = await fetchBase(cwd, remote, `refs/heads/${base}`, tracking)
    if (fetched.code !== 0) {
      const failure = classified('fetch', fetched, { base, remote })
      return { ok: false, message: pick(M).fetchFailed(name, failure.message), failure }
    }
  }
  const moved = await fastForwardBase(cwd, base, tracking, name)
  return moved.ok ? moved : { ok: false, message: moved.message }
}

/**
 * After a PR merged: the base catches up from the remote it is pushed to and tracks (see baseRemoteFor), not from the
 * fork the branch was published to. null when the base has no such remote.
 */
async function catchUpMergedBase(cwd: string, branch: string | null, base: string): Promise<CatchUp | null> {
  const remote = await baseRemoteFor(cwd, branch, base)
  return remote ? catchUpBase(cwd, remote, base) : null
}

async function runMerge(entry: Entry, method: PrMergeRequest['method'], headOid: string, auto: boolean): Promise<Ran | null> {
  const pr = entry.status?.pr
  if (!pr || !entry.repo) return null
  return gh(mergeArgs(entry.repo, pr.number, method, headOid, auto), { timeout: 120_000 })
}

/** After merging on GitHub: delete the remote branch when asked, bring the local base up; why it could not, or null. */
async function afterMerge(entry: Entry, deleteRemoteBranch: boolean): Promise<string | null> {
  const info = await branchInfo(entry.target)
  let notCaughtUp: string | null = null
  if (info?.remote && info.base) {
    if (deleteRemoteBranch && info.remoteRef) {
      const deleted = await git(info.cwd, pinned.push('--quiet', '--', info.remote, `:${info.remoteRef}`), { timeout: PUSH_TIMEOUT_MS, env: await pushEnv(info.cwd) })
      if (deleted.code !== 0) console.error(`[pull-requests] could not delete ${info.remote} ${info.remoteRef}:`, lastLines(deleted.stderr || deleted.stdout))
    }
    const caught = await catchUpMergedBase(info.cwd, info.branch, info.base)
    if (caught && !caught.ok) notCaughtUp = caught.message
  }
  await checkEntry(entry)
  return notCaughtUp
}

/**
 * 合并 PR (PRD F16 v1.63): checks the PR fresh, refuses what GitHub would refuse anyway or what the user has not seen
 * (commits on the PR that are not local), pushes local commits first, then `gh pr merge` pinned to that head. With
 * `when-ready` (also after pushing local commits, whose checks start over) turns on GitHub auto-merge; a repository
 * that does not allow it gets a blocked result, since Wavi no longer waits for checks itself.
 */
export async function mergePullRequest(raw: unknown): Promise<PrWriteResult> {
  const request = parsePrMergeRequest(raw)
  if (!request) return writeBlocked(pick(M).invalid)
  if (writing.has(request.worktree)) return writeBlocked(pick(M).handlingPr)
  writing.add(request.worktree)
  try {
    const entry = await freshEntry(request)
    if ('ok' in entry) return entry
    const pr = entry.status?.pr
    const info = await branchInfo(entry.target)
    if (!pr || !info?.branch || !info.remote || !info.remoteRef || !entry.repo) return writeBlocked(pick(M).noOpenPr)
    const details = pr.details
    const localHead = (await gitOut(info.cwd, ['rev-parse', '--verify', '--quiet', `refs/heads/${info.branch}`])).trim()
    const remoteAhead = details ? details.headOid !== localHead && !(await localHas(info.cwd, details.headOid, info.branch)) : false
    const blockers = mergeBlockers({ pr, method: request.method, remoteAhead, when: request.when })
    if (blockers.length > 0 || !details) return writeBlocked(blockers.join(pick(M).listSeparator))
    // Local commits the PR lacks are pushed first and their checks start over, so that merge waits too.
    if ((request.when === 'when-ready' || (localHead && localHead !== details.headOid)) && !details.repo.autoMergeAllowed) return writeBlocked(AUTO_MERGE_OFF)

    let headOid = details.headOid
    let when = request.when
    if (localHead && localHead !== headOid) {
      // Local commits the PR does not have yet: push them; the checks start over, so the merge waits for them.
      const pushed = await git(info.cwd, pinned.push('--quiet', '--', info.remote, `refs/heads/${info.branch}:${info.remoteRef}`), { timeout: PUSH_TIMEOUT_MS, env: await pushEnv(info.cwd) })
      if (pushed.code !== 0) return writeFailed(pick(M).pushFailed, pushed, 'push', { base: info.base ?? 'main', remote: info.remote })
      headOid = localHead
      when = 'when-ready'
    }

    if (when === 'when-ready') {
      const ran = await runMerge(entry, request.method, headOid, true)
      if (!ran || ran.code !== 0) return writeFailed(pick(M).autoMergeFailed, ran ?? { code: -1, stdout: '', stderr: '' }, 'pr-merge', { base: info.base ?? 'main', remote: info.remote })
      await checkEntry(entry)
      const queued = entry.status?.pr?.details?.inMergeQueue === true
      return { ok: true, outcome: queued ? 'queued' : 'auto-merge', message: queued ? pick(M).queued(pr.number) : pick(M).autoMerge(pr.number) }
    }

    const ran = await runMerge(entry, request.method, headOid, false)
    if (!ran || ran.code !== 0) return writeFailed(pick(M).mergeFailed, ran ?? { code: -1, stdout: '', stderr: '' }, 'pr-merge', { base: info.base ?? 'main', remote: info.remote })
    const notCaughtUp = await afterMerge(entry, request.deleteRemoteBranch)
    const merged = entry.status?.pr?.state === 'merged'
    if (!merged && entry.status?.pr?.details?.inMergeQueue) return { ok: true, outcome: 'queued', message: pick(M).queued(pr.number) }
    return { ok: true, outcome: 'merged', message: pick(M).merged(pr.number), ...(notCaughtUp ? { baseNotCaughtUp: notCaughtUp } : {}) }
  } finally {
    writing.delete(request.worktree)
  }
}

// ── IPC ─────────────────────────────────────────────────────────────────────────────────────────────────────────

const hooked = new WeakSet<object>()

export function registerPullRequestHandlers(): void {
  ipcMain.handle(PR_IPC.gh, () => detectGh())
  ipcMain.on(PR_IPC.watch, (event, raw: unknown) => {
    const sender = event.sender
    if (!hooked.has(sender)) {
      hooked.add(sender)
      sender.once('destroyed', () => unwatch(sender))
    }
    watchTargets(sender, raw)
  })
  ipcMain.on(PR_IPC.refresh, (_event, worktree: unknown) => refreshWorktree(worktree))
  ipcMain.handle(PR_IPC.statuses, (event) => statusesFor(event.sender))
  ipcMain.handle(PR_IPC.create, (event, raw: unknown) => createPullRequest(raw, hostWindowFor(event.sender)))
  ipcMain.handle(PR_IPC.close, (_event, raw: unknown) => closePullRequest(raw))
  ipcMain.handle(PR_IPC.draft, (_event, raw: unknown) => prDraft(raw))
  ipcMain.handle(PR_IPC.commit, (_event, raw: unknown) => commitWorktree(raw))
  ipcMain.handle(PR_IPC.push, (_event, raw: unknown) => pushBranch(raw))
  ipcMain.handle(PR_IPC.merge, (_event, raw: unknown) => mergePullRequest(raw))
  app.on('browser-window-focus', onFocus)
  app.on('before-quit', () => {
    for (const entry of entries.values()) if (entry.timer) clearTimeout(entry.timer)
    entries.clear()
  })
}
