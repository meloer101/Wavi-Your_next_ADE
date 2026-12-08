// State of the Git view, kept per worktree root so switching sessions swaps it at once and switching back finds it
// as it was. The graph loads in pages (layout continues from the previous page's lane state); a cheap ref
// signature, checked on file changes and every few seconds, decides when to reload it — with as many commits as
// were loaded, so a reader deep in history stays there. The change list (what the git button reads) reloads at most once
// a second while files change.
import { create } from 'zustand'
import { initialLaneState, layoutRows, type GraphRow, type LaneState } from '@shared/git-graph/lanes'
import {
  GRAPH_MAX_RELOAD,
  GRAPH_PAGE_SIZE,
  type GitBranchDetail,
  type GitChanges,
  type GitCommit,
  type GitCommitDetail,
  type GitLogPage,
  type GitLogScope
} from '@shared/git-graph/log'
import { pruneUnticked } from './changes-model'

export interface GraphData {
  commits: GitCommit[]
  rows: GraphRow[]
  lanes: LaneState
  /** Graph width the text column is aligned to: the first page's widest row (a wider row later shifts only itself). */
  columns: number
  hasMore: boolean
  /** Refs, worktrees, HEAD, trunk and real paths of the first page. */
  meta: Omit<GitLogPage, 'commits' | 'hasMore'>
}

export interface RootGit {
  scope: GitLogScope
  /** 全部分支 shows remote-tracking branches unless 隐藏远程分支 is on. */
  remotes: boolean
  /** undefined = loading the first page; null = not a git repo (or `graphError`). */
  graph: GraphData | null | undefined
  graphError: string | null
  loadingMore: boolean
  fetching: boolean
  fetchError: string | null
  /** undefined = not loaded yet; null = not a git repo (or the read failed). */
  changes: GitChanges | null | undefined
  /** 未提交 paths the user unticked (合入链路 v2): left out of 提交… and the exits. Not persisted; pruned when a path
   *  leaves the list. */
  unticked: ReadonlySet<string>
}

const EMPTY: RootGit = {
  scope: 'all',
  remotes: true,
  graph: undefined,
  graphError: null,
  loadingMore: false,
  fetching: false,
  fetchError: null,
  changes: undefined,
  unticked: new Set()
}

export const useGit = create<{ roots: Record<string, RootGit> }>()(() => ({ roots: {} }))

export const gitOf = (root: string): RootGit => useGit.getState().roots[root] ?? EMPTY

function patch(root: string, update: Partial<RootGit> | ((current: RootGit) => Partial<RootGit>)): void {
  useGit.setState((s) => {
    const current = s.roots[root] ?? EMPTY
    return { roots: { ...s.roots, [root]: { ...current, ...(typeof update === 'function' ? update(current) : update) } } }
  })
}

const api = () => window.tr.git

/** Main's message without Electron's "Error invoking remote method 'git:…': Error: " wrapper. */
export function errorMessage(error: unknown): string {
  const text = error instanceof Error ? error.message : String(error)
  return text.replace(/^Error invoking remote method '[^']*': (?:Error: )?/, '')
}

// --- graph ------------------------------------------------------------------------------------------------------

/** Bumped on every reload so answers to an older request are dropped. */
const generations = new Map<string, number>()
/** Workspace worktree paths of the root's project, sent along so main can resolve them. */
const knownPaths = new Map<string, string[]>()

function graphFrom(page: GitLogPage, previous?: GraphData): GraphData {
  const lanes = previous?.lanes ?? initialLaneState(page.trunk?.hash)
  const { rows, state } = layoutRows(page.commits, lanes)
  const { commits: _commits, hasMore, ...meta } = page
  return {
    commits: previous ? [...previous.commits, ...page.commits] : page.commits,
    rows: previous ? [...previous.rows, ...rows] : rows,
    lanes: state,
    columns: previous?.columns ?? Math.max(1, ...rows.slice(0, GRAPH_PAGE_SIZE).map((r) => r.width)),
    hasMore,
    meta: previous?.meta ?? meta
  }
}

/** (Re)loads the graph from the top, keeping at least as many commits as were loaded (plus `extra`). */
export async function loadGraph(root: string, options: { known?: string[]; extra?: number } = {}): Promise<void> {
  if (options.known) knownPaths.set(root, options.known)
  const generation = (generations.get(root) ?? 0) + 1
  generations.set(root, generation)
  const current = gitOf(root)
  const loaded = current.graph?.commits.length ?? 0
  const limit = Math.min(GRAPH_MAX_RELOAD, Math.max(GRAPH_PAGE_SIZE, loaded + (options.extra ?? 0)))
  try {
    const page = await api().log({
      root,
      skip: 0,
      limit,
      scope: current.scope,
      remotes: current.remotes,
      known: knownPaths.get(root) ?? []
    })
    if (generations.get(root) !== generation) return
    patch(root, { graph: page ? graphFrom(page) : null, graphError: null, loadingMore: false })
  } catch (error) {
    if (generations.get(root) !== generation) return
    patch(root, { graph: null, graphError: errorMessage(error), loadingMore: false })
  }
}

/** Next page, laid out from where the last one stopped. */
export async function loadMore(root: string): Promise<void> {
  const current = gitOf(root)
  if (!current.graph?.hasMore || current.loadingMore) return
  const generation = generations.get(root) ?? 0
  patch(root, { loadingMore: true })
  try {
    const page = await api().log({
      root,
      skip: current.graph.commits.length,
      limit: GRAPH_PAGE_SIZE,
      scope: current.scope,
      remotes: current.remotes,
      known: knownPaths.get(root) ?? []
    })
    if (generations.get(root) !== generation) return
    const graph = gitOf(root).graph
    // Refs moved since the first page: the pages no longer line up. Reload everything plus the page asked for.
    if (!page || !graph || page.signature !== graph.meta.signature) return void loadGraph(root, { extra: GRAPH_PAGE_SIZE })
    patch(root, { graph: graphFrom(page, graph), loadingMore: false })
  } catch {
    if (generations.get(root) === generation) patch(root, { loadingMore: false })
  }
}

/** Reloads the graph (and the changes) when a ref or worktree HEAD moved. */
export async function checkForUpdates(root: string): Promise<void> {
  const graph = gitOf(root).graph
  if (graph === undefined) return
  const signature = await api()
    .signature(root)
    .catch(() => '')
  if (signature === (graph?.meta.signature ?? '')) return
  void loadGraph(root)
  scheduleChanges(root)
}

export function setScope(root: string, scope: GitLogScope): void {
  if (gitOf(root).scope === scope) return
  patch(root, { scope, graph: undefined })
  void loadGraph(root)
}

export function setRemotes(root: string, remotes: boolean): void {
  if (gitOf(root).remotes === remotes) return
  patch(root, { remotes, graph: undefined })
  void loadGraph(root)
}

export async function fetchRemotes(root: string): Promise<void> {
  if (gitOf(root).fetching) return
  patch(root, { fetching: true, fetchError: null })
  const error = await api()
    .fetch(root)
    .catch(errorMessage)
  patch(root, { fetching: false, fetchError: error || null })
  void checkForUpdates(root)
}

// --- changes ----------------------------------------------------------------------------------------------------

/** The change list reloads at most this often while files keep changing (trailing). */
const CHANGES_THROTTLE_MS = 1000

const bases = new Map<string, string | undefined>()
const changeRuns = new Map<string, { running: boolean; again: boolean }>()
const changeTimers = new Map<string, number>()

/** Reloads 未提交 / 已提交; one run at a time per root, a request while one runs schedules one more. */
export async function loadChanges(root: string, options?: { base: string | undefined }): Promise<void> {
  if (options) bases.set(root, options.base)
  const run = changeRuns.get(root) ?? { running: false, again: false }
  changeRuns.set(root, run)
  if (run.running) {
    run.again = true
    return
  }
  run.running = true
  try {
    do {
      run.again = false
      try {
        const changes = await api().changes(root, bases.get(root))
        patch(root, (c) => ({ changes, unticked: pruneUnticked(c.unticked, changes?.uncommitted ?? []) }))
      } catch {
        patch(root, { changes: null })
      }
    } while (run.again)
  } finally {
    run.running = false
  }
}

/** A reload of the change list within CHANGES_THROTTLE_MS (watcher ticks come every 250 ms while an agent writes). */
export function scheduleChanges(root: string): void {
  if (changeTimers.has(root)) return
  changeTimers.set(
    root,
    window.setTimeout(() => {
      changeTimers.delete(root)
      void loadChanges(root)
    }, CHANGES_THROTTLE_MS)
  )
}

// --- watching ---------------------------------------------------------------------------------------------------

// Main reports file changes for roots this window watches (GitView starts and stops the watch).
let listening = false
export function listenForChanges(): void {
  if (listening) return
  listening = true
  window.tr.worktree.onChanged((change) => {
    if (!useGit.getState().roots[change.root]) return
    // An install or a rebuild writing node_modules / .next changes nothing git reports (WorktreeChange.code).
    if (change.code || change.git) scheduleChanges(change.root)
    if (change.git) void checkForUpdates(change.root)
  })
}

/** Whether git is installed; asked once per app run. */
let gitInstalled: Promise<boolean> | null = null
export const gitAvailable = (): Promise<boolean> => (gitInstalled ??= api().available().catch(() => false))

// --- hover cards (PRD F17 v1.310) ---------------------------------------------------------------------------------

const CARD_CACHE_MAX = 200

/** Answers kept by key, oldest dropped first; a null answer (unreadable) is not kept, so the next hover asks again. */
function cachedRead<T>(cache: Map<string, Promise<T | null>>, key: string, read: () => Promise<T | null>): Promise<T | null> {
  const hit = cache.get(key)
  if (hit) return hit
  const answer = read().catch(() => null)
  cache.set(key, answer)
  if (cache.size > CARD_CACHE_MAX) cache.delete(cache.keys().next().value!)
  void answer.then((value) => value === null && cache.get(key) === answer && cache.delete(key))
  return answer
}

const commitDetails = new Map<string, Promise<GitCommitDetail | null>>()
const branchDetails = new Map<string, Promise<GitBranchDetail | null>>()

/** What the commit card needs beyond the row; a commit never changes, so the answer is kept by its hash. */
export const readCommitDetail = (root: string, hash: string): Promise<GitCommitDetail | null> =>
  cachedRead(commitDetails, hash, () => api().commitDetail(root, hash))

/**
 * The branch card's base and upstream; they move with the refs, so the answer is kept per graph `signature`. Edits to
 * `branch.<name>.base` or the upstream config alone refresh only once a ref moves.
 */
export const readBranchDetail = (root: string, branch: string, signature: string): Promise<GitBranchDetail | null> =>
  cachedRead(branchDetails, `${root}\0${signature}\0${branch}`, () => api().branchDetail(root, branch))
