// The merge chain (PRD F13 / F16 v1.78, Figma 29): three checkpoints (diff, optional review, CI) and two exits
// (合并 / 创建 PR, then 推送 of the base). The agent in the session writes every piece of text and fixes code; Wavi runs the
// mechanical steps (commit, merge, push, gh) and the brakes. These are the IPC payloads of window.tr.ship.
import type { GitFailure } from './git-failures'
import type { MergeConflict, MergeMethod } from './git-merge'
import type { ChecksSummary, GhState, PrTarget, RepoMergeMethods } from './pull-requests'
import type { RiskMarker } from './risk-markers'
import type { HandoffKind } from './ship-handoff'

export type ShipExitKind = 'main' | 'pr'

/**
 * A merge, rebase or cherry-pick that stopped in the worktree (合入链路 v2, PRD v1.170): 继续 / 中止 apply to it, and
 * while files are unresolved the conflicts go to the agent. A revert in progress is not reported here.
 */
export interface ShipOperation {
  kind: 'merge' | 'rebase' | 'cherry-pick'
  /** Paths git still lists as unmerged; empty once every conflict is resolved (then 继续 applies). */
  unresolved: string[]
}

/** What the two exits need to know before anything runs (Figma 29A). */
export type ShipPreflight =
  | {
      ok: true
      branch: string
      base: string
      /** The remote PRs and pushes of the branch go to; null when the repository has none (then only 合并到 main). The
       *  base's protection and merge settings are read where the base is pushed (its own upstream remote first). */
      remote: string | null
      /** The base has branch protection or required reviews on GitHub; null when gh could not tell. */
      baseProtected: boolean | null
      /** The exit to offer first when this repository has no remembered choice yet. */
      suggested: ShipExitKind
      /** Uncommitted paths in the worktree. */
      uncommitted: number
      /** Commits on the branch the base lacks. The base here and in `behindBase`, `merged` and `baseConflicts` is what
       *  Git · 变更 compares against: origin/<base> when the local base is only behind it. */
      ahead: number
      /** The branch's work is already in the base: its commits' content (a squash merge leaves them ahead), or, with
       *  nothing ahead, commits it made itself that the base now has (a fast-forward; the merge sheet's 已经全部合并). */
      merged: boolean
      /** Local base commits not on its upstream: a PR or a push would carry them too (Figma 29 note). */
      baseAheadOfUpstream: number
      /** Upstream base commits the local base lacks: 合并到 main pulls first. */
      baseBehindUpstream: number
      /** Local base commits its upstream lacks, as last fetched (a local 合并 leaves the base ahead until 推送): the
       *  chain's 推送 of the base. null when the base has no upstream with a remote-tracking ref, or it could not be
       *  counted. Absent from an older main. */
      baseUnpushed?: number | null
      /** The branch's open PR, if any (then 创建 PR becomes 推送到 PR #N). */
      openPr: number | null
      /** The merge methods the repository allows on GitHub and its default (PRD F16 v1.105); null when there are no
       *  GitHub settings to go by (no GitHub remote, no gh, or gh could not tell): the user picks, Wavi remembers. */
      mergeMethods: RepoMergeMethods | null
      // ── 合入链路 v2 (PRD v1.170), read by src/shared/ship-chain.ts ─────────────────────────────────────────────────
      /** The branch's tip commit (a merged PR counts as this branch only while the tip is the PR's head). */
      head: string
      /** Whether gh is installed and logged in, as main last checked. */
      gh: GhState
      /** `remote` is a GitHub repository gh can make PRs in (its URL names a host / owner / repository); null when
       *  there is no remote. */
      remoteOnGitHub: boolean | null
      /** A merge / rebase / cherry-pick stopped in the worktree; null when none. */
      operation: ShipOperation | null
      /** Commits on the base the branch lacks (同步 <base> brings them in). */
      behindBase: number
      /** Files that would conflict if the branch landed on the base now (`merge-tree --write-tree`); null when unknown
       *  (git older than 2.38, the check failed). */
      baseConflicts: string[] | null
      /** The branch has an upstream (configured, even without a remote-tracking ref) or a same-named branch on `remote`
       *  (同步 merges then, never rebases). */
      pushed: boolean
      /** Against that remote branch as last fetched (no network call): commits the local branch has that it lacks
       *  (`ahead`, 推送) and the other way round (`behind`, 拉取); null when the branch was never pushed, or when git
       *  keeps no remote-tracking ref of it (a single-branch clone) so they cannot be known. */
      upstream: { ahead: number; behind: number } | null
      /** Where 推送 of the base pushes it (its own upstream remote first, see main's baseRemoteFor); null without
       *  a remote. Absent from an older main. */
      baseRemote?: string | null
      /** What 拉取 fetches: `<remote>/<the branch there>` of the branch's upstream (or same-named remote branch), which
       *  can be named otherwise than the local branch; null when the branch was never pushed. Absent from an older main. */
      pullFrom?: string | null
      /** The project's main checkout on its base (branch === base): the answer is about the base and its upstream
       *  (`baseUnpushed`, `baseRemote`), with nothing of a branch's own to merge or propose. Absent otherwise. */
      onBase?: true
    }
  | {
      ok: false
      message: string
      /** A rebase leaves HEAD detached, so main answers ok: false and still names the operation (继续 / 中止 stay
       *  reachable); null when none (or the request was not valid). Main always fills it; optional because the renderer
       *  makes failures of its own (the IPC call threw), which know of no operation. */
      operation?: ShipOperation | null
    }

/** Where the agent writes one piece of text for Wavi: `<git dir>/wavi/<kind>.md` of the worktree. */
export interface HandoffRequest extends PrTarget {
  kind: HandoffKind
}

/** handoff() clears any old file and answers where the agent should write the new one. */
export type HandoffSlot = { ok: true; path: string } | { ok: false; message: string }

/** 合并 (exit A, local only): commit `paths` (null: nothing to commit) with `message`, fast-forward the base to its
 *  upstream, merge the branch into it; push the base only when `push` asks (自动修复 of the base). */
export interface ShipMainRequest extends PrTarget {
  /** The commit message, subject first; also the squash commit's message. '': the squash message is `title` and the
   *  branch's commit subjects (the branch's own message without a title). */
  message: string
  method: MergeMethod
  paths: string[] | null
  /** Push the base after the merge (自动修复's fix of the base). Absent or false: the merge stays local (合并). */
  push?: boolean
  /** The session's title: the squash commit's subject when `message` is ''. */
  title?: string
  /** PRD F26: the issue this merge finishes. A squash merge's message ends with `Closes #n` unless a line already
   *  closes it (the agent's own commit may have written it). */
  closes?: number
  /** The branch tip the caller checked (the merge sheet's precheck and test): the merge refuses (`stale`) when the
   *  branch moved since. Absent: whatever the branch is at. */
  head?: string
}

export type ShipMainResult =
  | {
      ok: true
      commit: string
      pushed: boolean
      pushError?: string
      /** The push was refused because the base is protected: 改为创建 PR is the way on (not after a network error). */
      pushRefused?: true
      /** pushed false after a failed push: what git said, classified (src/shared/git-failures.ts). */
      failure?: GitFailure
      /** A push refused because the remote moved: how many commits the local ref lacks, fetched just now. */
      behind?: number
    }
  | {
      ok: false
      /** The ticked paths were committed before this step failed: a retry must not commit them again. */
      committed?: true
      step: 'commit' | 'merge' | 'push'
      reason: 'blocked' | 'conflicts' | 'failed' | 'declined'
      message: string
      /** reason 'conflicts': the files to hand to the agent. */
      conflicts?: string[]
      /** The end of what git and its hooks printed. */
      output?: string
      /** A step git ran and that failed: what it said, classified (src/shared/git-failures.ts). Absent when Wavi refused
       *  before running git (the message says why). */
      failure?: GitFailure
      /** The branch or the base moved since the caller checked: check again before another try. */
      stale?: true
    }

/** 推送 of the base (ShipApi.pushBase): after a local 合并, or the retry of a failed push. */
export interface PushBaseRequest extends PrTarget {
  /** The base's tip the push node's review read (prepush's `tip`), a full commit id: exactly that commit is pushed, and
   *  the push is refused as `stale` when the base is elsewhere once pulled first. Absent (自动修复): whatever the base is at. */
  expect?: string
}

/**
 * What a push is about to send, before the push node's review (ShipApi.prepush): `base` the local base (推送 of the
 * base, also from the main checkout on it), `branch` the branch to its remote branch (推送到 PR #N, 推送), `new-pr` the
 * branch as a PR proposes it (创建 PR).
 */
export interface ShipPrepushRequest extends PrTarget {
  push: 'base' | 'branch' | 'new-pr'
}

/** Two full commit ids: the commits `to` has that `from` lacks, read as `git diff from...to`. */
export interface CommitRange {
  from: string
  to: string
}

/**
 * The push node's first step (pull first): the remote's commits the local ref lacks are brought in — a fast-forward,
 * or, for a base with unpushed commits, a rebase of those onto its upstream (never a pushed branch, never a force-push).
 * `pulled`: what was brought in (null: the remote had nothing new); `range` / `commits`: what the push will send that
 * the remote lacks (null / 0: nothing). `from` names the remote ref, `<remote>/<branch>`.
 */
export type ShipPrepushResult =
  | {
      ok: true
      pulled: { from: string; commits: number } | null
      range: CommitRange | null
      commits: number
      /** The local ref's tip once pulled (a full commit id): what the push sends, the request's `expect`. */
      tip: string
      /** A push of the base whose remote has no base to compare against (no upstream, no remote-tracking ref of the same
       *  name): `range` is null because what it sends cannot be told, not because it sends nothing. */
      remoteMissing?: true
    }
  /** Nothing ran, or what ran was undone: why, in words (a rebase that conflicted away from any checkout is aborted). */
  | { ok: false; reason: 'blocked'; message: string; from?: string }
  | { ok: false; reason: 'failed'; failure: GitFailure; from?: string }
  /** The rebase of the base stopped on these files in the checkout that has the base out (left there to resolve). */
  | { ok: false; reason: 'conflicts'; files: string[]; from: string; message: string; checkout: string }

/** The diff of the worktree's branch from `since` to HEAD (a fix the agent committed, before Wavi pushes it). */
export interface ShipUncommitRequest extends PrTarget {
  commit: string
}

export type ShipUncommitResult = { ok: true } | { ok: false; message: string }

/** 拉取 <base>: the base's upstream commits come in, its unpushed ones rebased onto them (never a push). `conflicts`:
 *  the rebase stopped in `checkout`, to resolve there. */
export type ShipPullBaseResult =
  | { ok: true; pulled: { from: string; commits: number } | null }
  | { ok: false; reason: 'blocked'; message: string; from?: string }
  | { ok: false; reason: 'failed'; failure: GitFailure; from?: string }
  | { ok: false; reason: 'conflicts'; files: string[]; from: string; message: string; checkout: string }

export interface DiffSinceRequest extends PrTarget {
  since: string
}

/** diffSince's text with whether it was cut at the cap: a cut diff names only some of the changed files. */
export interface DiffSinceAnswer {
  text: string
  cut: boolean
}

/** CI on the base after 合并到 main pushed it (Figma 29E / 29F), pushed to the windows that watch the worktree. */
export interface BaseCi {
  worktree: string
  base: string
  sha: string
  checks: ChecksSummary
  /** The commit's checks page on GitHub, for 打开 CI; null when not on GitHub. */
  url: string | null
  checkedAt: number
}

/** The failing checks of the pushed base commit and the tail of their logs (raw; the fix prompt quotes it). */
export interface BaseCiFailure {
  base: string
  sha: string
  checks: string[]
  log: string
}

export interface ShipApi {
  preflight(target: PrTarget): Promise<ShipPreflight>
  handoff(request: HandoffRequest): Promise<HandoffSlot>
  /** The text the agent wrote, or null while the file is not there yet. */
  readHandoff(request: HandoffRequest): Promise<string | null>
  shipToMain(request: ShipMainRequest): Promise<ShipMainResult>
  /** 推送 of the base after a local 合并 (or after a push failed): pulls first, then pushes the base (nothing is merged);
   *  given `expect`, exactly that tip, or nothing (`stale`). */
  pushBase(request: PushBaseRequest): Promise<ShipMainResult>
  /** The push node's pull first, and what the push will send (the pre-push review's range). Never pushes. */
  prepush(request: ShipPrepushRequest): Promise<ShipPrepushResult>
  diffSince(request: DiffSinceRequest): Promise<string | null>
  /** The same diff, saying whether it was cut at the cap (a file list read from a cut diff is not the whole list). */
  diffSinceWithCut(request: DiffSinceRequest): Promise<DiffSinceAnswer | null>
  /** 丢弃 (Figma 29G): moves the worktree's branch back to `since` (a fix the brake stopped). Refuses with
   *  uncommitted changes or when `since` is not an ancestor of HEAD. */
  discardSince(request: DiffSinceRequest): Promise<{ ok: true } | { ok: false; message: string }>
  /** Risk markers of the worktree's whole change against its base (Figma 29A), computed from the diff, no model. */
  risks(target: PrTarget): Promise<RiskMarker[]>
  /** The latest CI state of the base commit this worktree pushed, if Wavi pushed one. */
  baseCi(target: PrTarget): Promise<BaseCi | null>
  baseFailure(target: PrTarget): Promise<BaseCiFailure | null>
  /** Check names failing on the base's upstream tip too (the brake asks before fixing them); null when unknown. */
  baseFailing(target: PrTarget): Promise<string[] | null>
  onBaseCi(listener: (ci: BaseCi) => void): () => void
  /** 同步 <base> (合入链路 v2): fetch, fast-forward the local base, bring it into the branch. Never pushes. */
  sync(request: ShipSyncRequest): Promise<ShipSyncResult>
  /** 拉取: fast-forward the branch to its upstream. */
  pull(request: ShipPullRequest): Promise<ShipPullResult>
  /** 拉取 <base> (the git button after the remote moved under the base). */
  pullBase(request: PrTarget): Promise<ShipPullBaseResult>
  /** 撤销 of a commit: `git reset --soft HEAD~1`, only while HEAD is `commit` and no remote has it. */
  uncommit(request: ShipUncommitRequest): Promise<ShipUncommitResult>
  /** 继续 / 中止 the merge, rebase or cherry-pick stopped in the worktree. */
  operation(request: ShipOperationRequest): Promise<ShipOperationResult>
}

export const SHIP_IPC = {
  /** invoke(PrTarget) → ShipPreflight */
  preflight: 'ship:preflight',
  /** invoke(HandoffRequest) → HandoffSlot */
  handoff: 'ship:handoff',
  /** invoke(HandoffRequest) → string | null */
  readHandoff: 'ship:read-handoff',
  /** invoke(ShipMainRequest) → ShipMainResult */
  shipToMain: 'ship:to-main',
  /** invoke(PushBaseRequest) → ShipMainResult */
  pushBase: 'ship:push-base',
  /** invoke(ShipPrepushRequest) → ShipPrepushResult */
  prepush: 'ship:prepush',
  /** invoke(DiffSinceRequest) → string | null */
  diffSince: 'ship:diff-since',
  /** invoke(DiffSinceRequest) → DiffSinceAnswer | null */
  diffSinceWithCut: 'ship:diff-since-with-cut',
  /** invoke(DiffSinceRequest) → { ok } */
  discardSince: 'ship:discard-since',
  /** invoke(PrTarget) → RiskMarker[] */
  risks: 'ship:risks',
  /** invoke(PrTarget) → BaseCi | null */
  baseCi: 'ship:base-ci',
  /** invoke(PrTarget) → BaseCiFailure | null */
  baseFailure: 'ship:base-failure',
  /** invoke(PrTarget) → string[] | null */
  baseFailing: 'ship:base-failing',
  /** main → renderer, payload BaseCi */
  baseCiChanged: 'ship:base-ci-changed',
  /** invoke(ShipSyncRequest) → ShipSyncResult (合入链路 v2) */
  sync: 'ship:sync',
  /** invoke(ShipPullRequest) → ShipPullResult (合入链路 v2) */
  pull: 'ship:pull',
  /** invoke(PrTarget) → ShipPullBaseResult */
  pullBase: 'ship:pull-base',
  /** invoke(ShipUncommitRequest) → ShipUncommitResult */
  uncommit: 'ship:uncommit',
  /** invoke(ShipOperationRequest) → ShipOperationResult (合入链路 v2) */
  operation: 'ship:operation'
} as const

// --- 合入链路 v2 (PRD v1.170): 同步 / 拉取 / 继续 · 中止 (src/main/ship.ts, members of ShipApi) ----------------------

/**
 * 同步 <base>: fetch; fast-forward the local base when its checkout is clean; then bring the base into the branch —
 * `git rebase <base>` when the branch was never pushed, `git merge <base>` once it was (never a force-push). Checked
 * with `merge-tree --write-tree` first: on conflicts nothing is started.
 */
export type ShipSyncRequest = PrTarget

/**
 * The base ref 同步 brought in (or would have): the local base, or `<remote>/<base>` when the local base is only behind
 * it and could not catch up. `onto` is the name as git prints it (`main`, `origin/main`), for the step's words;
 * `ontoRef` the full ref (`refs/heads/main`, `refs/remotes/origin/main`), for a command (a tag of the same name never wins).
 */
export interface ShipSyncOnto {
  onto: string
  ontoRef: string
}

export type ShipSyncResult =
  /** `baseNotCaughtUp`: the local base could not be fast-forwarded to its upstream (its checkout has uncommitted
   *  changes, the two diverged): why, in words; the branch was synced with the local base as it is. */
  | ({ ok: true; baseNotCaughtUp?: string } & ShipSyncOnto)
  /** Nothing ran: tracked uncommitted changes (先提交改动), an operation in progress, no base. */
  | { ok: false; reason: 'blocked'; message: string }
  /** Nothing ran (or what ran was aborted): these files would conflict. `mode` is what 同步 would have run, so the
   *  hand-off names the right steps; `conflicts` adds how each conflicts when the pre-check could tell (else []). */
  | ({ ok: false; reason: 'conflicts'; files: string[]; mode: 'rebase' | 'merge'; conflicts: MergeConflict[]; baseNotCaughtUp?: string } & ShipSyncOnto)
  /** `step: 'fetch'`: the fetch failed and nothing else ran (otherwise the rebase or merge failed). */
  | { ok: false; reason: 'failed'; failure: GitFailure; step?: 'fetch' }

/** 拉取: fast-forward the branch to its upstream, nothing else (a diverged branch fails as `diverged`). */
export type ShipPullRequest = PrTarget

export type ShipPullResult = { ok: true } | { ok: false; reason: 'blocked'; message: string } | { ok: false; reason: 'failed'; failure: GitFailure }

/** 继续 / 中止 the merge, rebase or cherry-pick stopped in the worktree (`GIT_EDITOR=true`: no editor opens). */
export interface ShipOperationRequest extends PrTarget {
  action: 'continue' | 'abort'
  /** 中止 after the user said yes to losing `files` (a `confirm` answer). */
  force?: true
  /** With `force`: the files the user was shown (the `confirm` answer's); main asks again when the abort would now lose
   *  another. Absent: an older renderer, nothing is compared. */
  confirmed?: string[]
}

export type ShipOperationResult =
  | { ok: true }
  | { ok: false; reason: 'blocked'; message: string }
  /** 中止 of a rebase or cherry-pick ran nothing: it would lose these tracked files' resolutions or edits made since the
   *  stop. Ask, then send the request again with `force`. A merge's 中止 keeps unrelated edits and never asks. */
  | { ok: false; reason: 'confirm'; files: string[] }
  /** 继续 of a rebase stopped again on the next commit's conflicts. */
  | { ok: false; reason: 'conflicts'; files: string[] }
  | { ok: false; reason: 'failed'; failure: GitFailure }

/** The ShipApi members 合入链路 v2 added (folded into ShipApi). */
export type ShipChainApi = Pick<ShipApi, 'sync' | 'pull' | 'operation'>

// --- the Ship block's state (Git · 变更, Figma 29C / 29D / 29H), saved with the workspace while a run is open ---------

/**
 * `main`: 合并 (squash the branch into the local base, no push); `push-base`: 推送 of the base a local 合并 left ahead
 * of its upstream; `pr`: 创建 PR; `push-pr`: the branch's PR is open (or, with none, 推送 alone), push what is committed.
 * 合入链路 v2: `commit`: 提交 alone (write → glance → commit); `sync`: 同步 <base> (fetch, bring the base into the branch);
 * `pull`: 拉取 (fast-forward the branch to its upstream).
 */
export type ShipKind = 'main' | 'push-base' | 'pr' | 'push-pr' | 'commit' | 'sync' | 'pull'
/** `sync`: the fetch of a `sync` run, and the one step of a `pull` run (the rebase / merge of a `sync` run is `merge`). */
export type StepId = 'review' | 'write' | 'commit' | 'merge' | 'push' | 'create' | 'sync'
export type StepState = 'pending' | 'working' | 'done' | 'failed'
/** writing: steps before the user sees the text; glance: the text is shown for a last look; running: Wavi's own steps. */
export type ShipStage = 'writing' | 'glance' | 'running'

export interface FlowStep {
  id: StepId
  label: string
  state: StepState
  /** A quiet addition to the label (what the step is waiting for, why it was skipped). */
  note?: string
}

/** What the user can edit in the glance. */
export interface ShipTexts {
  /** The commit message: subject, blank line, body. */
  commit: string
  title: string
  body: string
  draft: boolean
}

export interface ShipError {
  step: StepId
  message: string
  /** The end of what git and its hooks printed. */
  output?: string
  /** 合并 stopped on these files: 交给 agent 解. */
  conflicts?: string[]
  /** The push of the base was refused (protection, a hook): 改为创建 PR. */
  pushRefused?: boolean
  /** What git or gh said, classified (合入链路 v2): its message is shown, its `next` picks the one way on. */
  failure?: GitFailure
  /** What 交给 <agent> puts into the agent's input line (never sent): a conflict or a failure, worked out when it happened. */
  prompt?: string
  /** The pre-push review found a P0 or P1: nothing was pushed; the ways on are 让 <agent> 修 and 照样推送. */
  reviewStop?: true
}

export interface ShipState {
  kind: ShipKind
  /** The exit's label, the block's title line. */
  title: string
  agent: string
  steps: FlowStep[]
  stage: ShipStage
  texts: ShipTexts
  error: ShipError | null
  /** The stage the error happened in: 重试 resumes there. */
  failedIn: ShipStage | null
}
