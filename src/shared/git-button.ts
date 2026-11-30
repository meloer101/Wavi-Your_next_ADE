// The session header's git button (PRD F16 v1.257, Figma 120′): from what the app already knows (the ship preflight,
// the PR poll, the change list, the worktree's sessions) it picks the one primary step (the B1–B12 table, first match)
// and lists the ⌄ menu: the fixed items, each with the reason it cannot run now, and the stopped operation's group on
// top. Pure; the button, ⇧⌘M, ⌘K and the phone read it. One click runs one git operation.
import { archiveBlocker } from './archive'
import { defineMessages, pick } from './i18n'
import { CHAIN_TEXT, onOwnBase, remoteBranch, type ChainInput } from './ship-chain'

/** The ⌄ menu's eight items, in order. `update`: 从 <base> 更新; `pr`: 创建 PR (打开 PR #N while one is open). */
export const GIT_ITEMS = ['commit', 'pull', 'push', 'update', 'merge', 'pr', 'merge-pr', 'archive'] as const
export type GitItemId = (typeof GIT_ITEMS)[number]

/** Everything a click can run: a menu item, what a stopped or diverged state offers, and the base's own pull / push
 *  (the 拉取 / 推送 rows act on the base while the next step does). */
export type GitStepId = GitItemId | 'open-pr' | 'resolve' | 'merge-remote' | 'continue' | 'abort' | 'push-base' | 'pull-base'

/** ↑N: commits to send; ↓N: commits to take in. */
export interface GitCount {
  way: 'up' | 'down'
  n: number
}

export interface GitStep {
  id: GitStepId
  label: string
  count: GitCount | null
  /** Why it cannot run now (UI copy), or null. */
  blocker: string | null
}

export interface GitPrimary extends GitStep {
  /** What this click does, for the hover (120′C1–C3). */
  hint: string
  /** B9: led by the alert glyph. */
  alert: boolean
}

export interface GitButtonState {
  /** The button's label (the B1–B12 table); null: no button. */
  primary: GitPrimary | null
  /** The ⌄ menu's groups, a hairline between them. */
  menu: GitStep[][]
  /** The base the labels name. */
  base: string
  /** The open PR, or null. */
  openPr: number | null
  /** The branch's work is merged (a local 合并, or its PR was merged or closed) and the worktree is clean. */
  done: boolean
}

export interface GitButtonInput extends ChainInput {
  /** The HEAD at which 拉取 last found the branch and its remote branch diverged; null or absent: it has not. */
  divergedAt?: string | null
}

const nFiles = (n: number): string => `${n} ${n === 1 ? 'file' : 'files'}`
const nCommits = (n: number): string => `${n} ${n === 1 ? 'commit' : 'commits'}`

const M = defineMessages({
  zh: {
    commit: '提交',
    pull: '拉取',
    push: '推送',
    update: (base: string) => `从 ${base} 更新`,
    merge: (base: string) => `合并到 ${base}`,
    createPr: '创建 PR',
    openPr: (n: number) => `打开 PR #${n}`,
    mergePr: (n: number | null) => (n === null ? '合并 PR' : `合并 PR #${n}`),
    archive: '归档',
    pushBase: (base: string) => `推送 ${base}`,
    pullBase: (base: string) => `拉取 ${base}`,
    resolve: (agent: string | null) => `让 ${agent ?? 'agent'} 解决冲突`,
    mergeRemote: (agent: string | null) => `让 ${agent ?? 'agent'} 合并远程改动`,
    continue: '继续',
    abort: (op: string) => `中止 ${op}`,
    notMerged: '还没有合并',
    noConflicts: '没有没解决的冲突',
    hintCommit: (n: number) => `提交 ${n} 个文件`,
    hintPush: (n: number | null, to: string) => (n === null ? `推送到 ${to}` : `推送 ${n} 个提交到 ${to}`),
    hintPull: (n: number | null, from: string) => (n === null ? `从 ${from} 拉取` : `从 ${from} 拉取 ${n} 个提交`),
    hintMerge: (base: string) => `把分支合并成 ${base} 上的一个提交，不推送`,
    hintCreatePr: '推送分支并创建 PR',
    hintMergePr: (n: number) => `在 GitHub 上合并 PR #${n}`,
    hintOpenPr: (n: number) => `打开 PR #${n}`,
    hintArchive: '归档这个 worktree…',
    hintResolve: (op: string, n: number, agent: string | null) => `${op} 停在 ${n} 个文件的冲突上，把解决的说明放进 ${agent ?? 'agent'} 的输入行`,
    hintMergeRemote: (agent: string | null) => `远程分支和本地分叉，把合并的说明放进 ${agent ?? 'agent'} 的输入行`,
    hintContinue: (op: string) => `继续 ${op}`
  },
  en: {
    commit: 'Commit',
    pull: 'Pull',
    push: 'Push',
    update: (base: string) => `Update from ${base}`,
    merge: (base: string) => `Merge into ${base}`,
    createPr: 'Create PR',
    openPr: (n: number) => `Open PR #${n}`,
    mergePr: (n: number | null) => (n === null ? 'Merge PR' : `Merge PR #${n}`),
    archive: 'Archive',
    pushBase: (base: string) => `Push ${base}`,
    pullBase: (base: string) => `Pull ${base}`,
    resolve: (agent: string | null) => `Have ${agent ?? 'agent'} resolve`,
    mergeRemote: (agent: string | null) => `Have ${agent ?? 'agent'} merge remote`,
    continue: 'Continue',
    abort: (op: string) => `Abort ${op}`,
    notMerged: 'Not merged yet',
    noConflicts: 'No unresolved conflicts',
    hintCommit: (n: number) => `Commit ${nFiles(n)}`,
    hintPush: (n: number | null, to: string) => (n === null ? `Push to ${to}` : `Push ${nCommits(n)} to ${to}`),
    hintPull: (n: number | null, from: string) => (n === null ? `Pull from ${from}` : `Pull ${nCommits(n)} from ${from}`),
    hintMerge: (base: string) => `Squash the branch into ${base}; nothing is pushed`,
    hintCreatePr: 'Push the branch and create a PR',
    hintMergePr: (n: number) => `Merge PR #${n} on GitHub`,
    hintOpenPr: (n: number) => `Open PR #${n}`,
    hintArchive: 'Archive this worktree…',
    hintResolve: (op: string, n: number, agent: string | null) =>
      `The ${op} stopped on conflicts in ${nFiles(n)}; put how to resolve them into ${agent ?? 'agent'}'s input line`,
    hintMergeRemote: (agent: string | null) => `The branch and its remote have diverged; put how to merge into ${agent ?? 'agent'}'s input line`,
    hintContinue: (op: string) => `Continue the ${op}`
  }
})

const first = (...reasons: Array<string | false | null | undefined>): string | null => reasons.find((r): r is string => typeof r === 'string') ?? null
const up = (n: number | null | undefined): GitCount | null => (n && n > 0 ? { way: 'up', n } : null)
const down = (n: number | null | undefined): GitCount | null => (n && n > 0 ? { way: 'down', n } : null)

export function gitButton(input: GitButtonInput): GitButtonState {
  const m = pick(M)
  const { preflight, local, isMain } = input
  const pf = preflight?.ok ? preflight : null
  const operation = preflight?.operation ?? null
  const remoteBase = /^refs\/remotes\/[^/]+\/(.+)$/.exec(local.baseRef ?? '')
  const base = pf?.base ?? remoteBase?.[1] ?? local.base ?? 'main'
  const ahead = pf ? pf.ahead : local.ahead
  const merged = pf?.merged === true
  const onBase = onOwnBase(isMain, local)
  const pr = input.pr
  const prDone = input.prMerged || input.prClosed !== undefined
  const uncommitted = local.uncommitted
  /** What 提交 takes: the ticked files (every one when the ticks are not known). */
  const ticked = Math.min(input.ticked ?? uncommitted, uncommitted)
  const clean = uncommitted === 0
  /** Local base commits its upstream lacks, and the other way round, as last fetched. */
  const baseUnpushed = pf?.baseUnpushed ?? 0
  const baseBehind = pf?.baseBehindUpstream ?? 0
  const baseHasRemote = pf ? pf.baseRemote !== null && pf.remote !== null : false
  const landedUnpushed = merged && !input.prMerged && baseUnpushed > 0
  /** The 拉取 / 推送 rows and the next step act on the base. */
  const baseTurn = onBase || (landedUnpushed && clean)
  const rb = remoteBranch(pf, pr)
  const remoteAhead = (rb?.behind ?? 0) > 0 || pr?.remoteAhead === true
  const unpushed = pr !== null && !remoteAhead && (pr.unpushed || (rb?.ahead ?? 0) > 0)
  // The counts are the remote-tracking ref's: the PR poll only says that there is something, not how much.
  const behindCount = pr?.remoteAhead ? null : (pf?.upstream?.behind ?? null)
  const aheadCount = rb === null ? ahead : (pf?.upstream?.ahead ?? null)
  const diverged = Boolean(input.divergedAt && input.divergedAt === (pf?.head ?? local.head) && remoteAhead)
  const gh = input.gh && input.gh !== 'checking' ? input.gh : (pf?.gh ?? input.gh)
  const conflicts = pf?.baseConflicts ?? input.radarConflicts ?? null
  const ownCommits = ahead > 0 && !merged
  const noOwnCommits = (nothing: string): string | false => !ownCommits && (ticked > 0 ? CHAIN_TEXT.commitFirst : nothing)
  const prConflicts = pr !== null && (pr.conflicting || (conflicts !== null && conflicts.length > 0))
  const prConflictText = conflicts !== null && conflicts.length > 0 ? CHAIN_TEXT.baseConflicts(base, conflicts.length) : CHAIN_TEXT.prConflicts(base)
  /** The change list and the preflight describe the same worktree state (a preflight asked before a commit does not). */
  const agreed = !pf || (local.head ? pf.head === local.head : pf.ahead === local.ahead && pf.uncommitted === uncommitted)
  const done = (prDone || merged) && clean && agreed

  const operationText = operation && CHAIN_TEXT.operation(operation.kind)
  const noProject = !input.projectRoot && CHAIN_TEXT.noProject
  // What stops every item but 归档.
  const blocked = first(operationText, noProject, !preflight && CHAIN_TEXT.checking, preflight?.ok === false && preflight.message)
  // 提交 needs neither a branch of its own nor the preflight's answer: it runs on the base in the main checkout.
  const commitBlocked = onBase ? first(operationText, noProject) : blocked
  const pushBlocked = onBase ? first(operationText, noProject, !preflight && CHAIN_TEXT.checking, preflight?.ok === false && preflight.message) : blocked
  /** The items of a branch of its own, in the main checkout on its base. */
  const ownBranch = onBase && !operation ? CHAIN_TEXT.onBase : null

  const step = (id: GitStepId, label: string, count: GitCount | null, held: string | null, own: string | null = null): GitStep => {
    const blocker = held ?? own
    return { id, label, count: blocker ? null : count, blocker }
  }

  const commit = step('commit', m.commit, null, commitBlocked, first(uncommitted === 0 && CHAIN_TEXT.nothingToCommit, ticked === 0 && CHAIN_TEXT.noTicked))
  const pullBase = step('pull-base', m.pullBase(base), down(baseBehind), pushBlocked, first(!baseHasRemote && CHAIN_TEXT.noRemotePull, baseBehind === 0 && CHAIN_TEXT.remoteHasNothing))
  const pushBase = step('push-base', m.pushBase(base), up(baseUnpushed), pushBlocked, first(!baseHasRemote && CHAIN_TEXT.noRemotePush, baseUnpushed === 0 && CHAIN_TEXT.nothingToPush))
  const pull = step(
    'pull',
    m.pull,
    down(behindCount),
    blocked,
    first(
      pf?.remote === null && CHAIN_TEXT.noRemotePull,
      rb === null && CHAIN_TEXT.neverPushed,
      rb !== null && rb !== undefined && rb.behind === 0 && CHAIN_TEXT.remoteHasNothing,
      diverged && CHAIN_TEXT.diverged
    )
  )
  const push = step(
    'push',
    m.push,
    up(aheadCount),
    blocked,
    first(
      pf?.remote === null && CHAIN_TEXT.noRemotePush,
      remoteAhead && CHAIN_TEXT.remoteAhead,
      rb === null || rb === undefined ? ahead === 0 && CHAIN_TEXT.nothingToPush : !(rb.ahead > 0 || unpushed) && CHAIN_TEXT.nothingToPush
    )
  )
  const update = step(
    'update',
    m.update(base),
    down(pf?.behindBase),
    blocked,
    first(
      ownBranch,
      local.trackedUncommitted > 0 && CHAIN_TEXT.commitFirst,
      // GitHub's conflict with a base the last fetch has not seen: the update fetches first.
      pf?.behindBase === 0 && !(pr?.conflicting === true && pf.remote !== null) && CHAIN_TEXT.baseHasNothing(base)
    )
  )
  const merge = step(
    'merge',
    m.merge(base),
    null,
    blocked,
    first(
      ownBranch,
      pr !== null && CHAIN_TEXT.hasPr(pr.number),
      noOwnCommits(CHAIN_TEXT.nothingToMerge),
      conflicts !== null && conflicts.length > 0 && CHAIN_TEXT.baseConflicts(base, conflicts.length)
    )
  )
  const prItem = pr
    ? step('open-pr', m.openPr(pr.number), null, operationText ?? null)
    : step(
        'pr',
        m.createPr,
        null,
        blocked,
        first(
          ownBranch,
          pf?.remote === null && CHAIN_TEXT.noRemotePush,
          pf?.remoteOnGitHub === false && CHAIN_TEXT.notGitHub,
          gh === 'missing' && CHAIN_TEXT.ghMissing,
          gh === 'signed-out' && CHAIN_TEXT.ghSignedOut,
          noOwnCommits(CHAIN_TEXT.nothingNewer(base)),
          (rb?.behind ?? 0) > 0 && CHAIN_TEXT.remoteAhead
        )
      )
  const mergePr = step(
    'merge-pr',
    m.mergePr(pr?.number ?? null),
    null,
    blocked,
    first(
      ownBranch,
      !pr && CHAIN_TEXT.noPr,
      pr?.draft === true && CHAIN_TEXT.draftPr,
      pr?.remoteAhead === true && CHAIN_TEXT.prRemoteAhead,
      prConflicts && prConflictText,
      // gh takes the method and the head from the PR's details. Without gh they never come; a failed poll says why.
      pr !== null && !pr.details && (gh === 'missing' ? CHAIN_TEXT.ghMissingMerge : gh === 'signed-out' ? CHAIN_TEXT.ghSignedOutMerge : (pr.error ?? CHAIN_TEXT.checking))
    )
  )
  const archive = step(
    'archive',
    m.archive,
    null,
    operationText ?? null,
    first(archiveBlocker(input.sessions, isMain), landedUnpushed && CHAIN_TEXT.pushBaseFirst(base), !prDone && !merged && m.notMerged)
  )

  const menu: GitStep[][] = [
    [commit, baseTurn ? pullBase : pull, baseTurn ? pushBase : push],
    [update, merge, prItem, mergePr],
    [archive]
  ]

  const agent = input.agent
  const noAgent = agent ? null : CHAIN_TEXT.noAgent
  const primaryOf = (of: GitStep, hint: string, alert = false): GitPrimary => ({ ...of, hint, alert })
  const state = (primary: GitPrimary | null): GitButtonState => ({ primary, menu, base, openPr: pr?.number ?? null, done })

  // B9 / B10: a merge, rebase or cherry-pick stopped in the worktree; its group tops the menu.
  if (operation) {
    const unresolved = operation.unresolved.length
    const resolve = step('resolve', m.resolve(agent), null, first(unresolved === 0 && m.noConflicts, noAgent))
    const cont = step('continue', m.continue, null, unresolved > 0 ? CHAIN_TEXT.operationConflicts(operation.kind, unresolved) : null)
    const abort = step('abort', m.abort(operation.kind), null, null)
    menu.unshift([resolve, cont, abort])
    if (unresolved > 0) return state(primaryOf(resolve, m.hintResolve(operation.kind, unresolved, agent), true))
    return state(primaryOf(cont, m.hintContinue(operation.kind)))
  }
  if (!input.projectRoot || preflight?.ok === false) return state(ticked > 0 && onBase ? primaryOf(commit, m.hintCommit(ticked)) : null)

  const branchRemote = pf?.pullFrom ?? `${pf?.remote ?? 'origin'}/${local.branch ?? ''}`
  const pushTo = pf?.pullFrom ?? `${pf?.remote ?? 'origin'}/${local.branch ?? ''}`
  const baseFrom = `${pf?.baseRemote ?? pf?.remote ?? 'origin'}/${base}`
  const commitPrimary = (): GitButtonState => state(primaryOf(commit, m.hintCommit(ticked)))
  /** The base's own commits: taken in first, sent after. */
  const baseMove = (): GitPrimary | null => {
    if (baseUnpushed > 0 && baseBehind > 0) return primaryOf(pullBase, m.hintPull(baseBehind, baseFrom))
    if (baseUnpushed > 0) return primaryOf(pushBase, m.hintPush(baseUnpushed, baseFrom))
    if (onBase && baseBehind > 0) return primaryOf(pullBase, m.hintPull(baseBehind, baseFrom))
    return null
  }

  if (diverged) {
    const mergeRemote = step('merge-remote', m.mergeRemote(agent), null, noAgent)
    return state(primaryOf(mergeRemote, m.hintMergeRemote(agent), true))
  }
  // B1
  if (ticked > 0) return commitPrimary()
  // While the preflight runs only 提交 is certain.
  if (!pf) return state(null)
  if (onBase) return state(baseMove())

  // B2 / B3: the pushed branch against its remote branch. Work already in the base needs neither.
  if (!merged && !prDone) {
    if (remoteAhead && pf.remote !== null && rb !== null) return state(primaryOf(pull, m.hintPull(behindCount, branchRemote)))
    if (rb !== null && rb !== undefined && (rb.ahead > 0 || unpushed)) return state(primaryOf(push, m.hintPush(aheadCount, pushTo)))
  }
  if (pr) {
    // GitHub merges it by itself: the PR is only there to look at.
    if (pr.autoMerge) return state(primaryOf(prItem, m.hintOpenPr(pr.number)))
    // B6
    return state(primaryOf(mergePr, m.hintMergePr(pr.number)))
  }
  // B4 / B5: the repository's last exit, else the preflight's suggestion; only 合并 where no PR is possible.
  if (!merged && !prDone && ahead > 0) {
    const onlyMerge = pf.remote === null || pf.remoteOnGitHub === false
    const kind = onlyMerge ? 'main' : (input.remembered ?? pf.suggested)
    return state(kind === 'main' ? primaryOf(merge, m.hintMerge(base)) : primaryOf(prItem, m.hintCreatePr))
  }
  // B7: a local 合并 left the base ahead.
  if (landedUnpushed && clean) return state(agreed ? baseMove() : null)
  // B8
  if (done && !archive.blocker) return state(primaryOf(archive, m.hintArchive))
  // B12
  return state(null)
}

/** Every item of the menu by id, the operation's group included. */
export const gitStepOf = (state: GitButtonState, id: GitStepId): GitStep | null => state.menu.flat().find((s) => s.id === id) ?? (state.primary?.id === id ? state.primary : null)
