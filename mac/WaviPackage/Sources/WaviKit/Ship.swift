// The git steps of the session header's button (PRD F16 v1.257): what main reads before anything runs. The types of
// src/shared/ship.ts that the git button (GitButton.swift) and the PR logic (PullRequests.swift) read. The steps'
// requests are in ShipRequests.swift, their results and texts in ShipRules.swift.

/// The two exits: 合并到 <base> (local) or 创建 PR.
public enum ShipExitKind: String, Hashable, Sendable {
  case main, pr
}

/// A merge, rebase or cherry-pick that stopped in the worktree (合入链路 v2, PRD v1.170): 继续 / 中止 apply to it, and
/// while files are unresolved the conflicts go to the agent. Main never reports a revert here.
public struct ShipOperation: Hashable, Sendable {
  public var kind: GitOperation
  /// Paths git still lists as unmerged; empty once every conflict is resolved (then 继续 applies).
  public var unresolved: [String]

  public init(kind: GitOperation, unresolved: [String]) {
    self.kind = kind
    self.unresolved = unresolved
  }
}

/// What the two exits need to know before anything runs (Figma 29A), when main could read it.
public struct ShipReady: Hashable, Sendable {
  public var branch: String
  public var base: String
  /// The remote PRs and pushes of the branch go to; nil when the repository has none (then only 合并到 main).
  public var remote: String?
  /// The base has branch protection or required reviews on GitHub; nil when gh could not tell.
  public var baseProtected: Bool?
  /// The exit to offer first when this repository has no remembered choice yet.
  public var suggested: ShipExitKind
  /// Uncommitted paths in the worktree.
  public var uncommitted: Int
  /// Commits on the branch the base lacks (the base Git · 变更 compares against).
  public var ahead: Int
  /// The branch's work is already in the base.
  public var merged: Bool
  /// Upstream base commits the local base lacks: 合并到 main pulls first.
  public var baseBehindUpstream: Int
  /// Local base commits its upstream lacks, as last fetched; nil when not known.
  public var baseUnpushed: Int?
  /// The branch's open PR, if any.
  public var openPr: Int?
  /// The branch's tip commit.
  public var head: String
  /// Whether gh is installed and logged in, as main last checked.
  public var gh: GhState
  /// `remote` is a GitHub repository gh can make PRs in; nil when there is no remote.
  public var remoteOnGitHub: Bool?
  /// A merge / rebase / cherry-pick stopped in the worktree; nil when none.
  public var operation: ShipOperation?
  /// Commits on the base the branch lacks (同步 <base> brings them in).
  public var behindBase: Int
  /// Files that would conflict if the branch landed on the base now; nil when unknown.
  public var baseConflicts: [String]?
  /// The branch has an upstream or a same-named branch on `remote`.
  public var pushed: Bool
  /// Against that remote branch as last fetched; nil when never pushed or not known.
  public var upstream: ShipUpstream?
  /// Where 推送 of the base pushes it; nil without a remote. (The TS also allows it absent, from an older main, which
  /// counts as a remote there: Swift's main always says.)
  public var baseRemote: String?
  /// What 拉取 fetches: `<remote>/<the branch there>`; nil when the branch was never pushed.
  public var pullFrom: String?

  public init(
    branch: String, base: String, remote: String?, baseProtected: Bool?, suggested: ShipExitKind, uncommitted: Int,
    ahead: Int, merged: Bool, baseBehindUpstream: Int, baseUnpushed: Int?, openPr: Int?, head: String, gh: GhState,
    remoteOnGitHub: Bool?, operation: ShipOperation?, behindBase: Int, baseConflicts: [String]?, pushed: Bool,
    upstream: ShipUpstream?, baseRemote: String?, pullFrom: String?
  ) {
    self.branch = branch
    self.base = base
    self.remote = remote
    self.baseProtected = baseProtected
    self.suggested = suggested
    self.uncommitted = uncommitted
    self.ahead = ahead
    self.merged = merged
    self.baseBehindUpstream = baseBehindUpstream
    self.baseUnpushed = baseUnpushed
    self.openPr = openPr
    self.head = head
    self.gh = gh
    self.remoteOnGitHub = remoteOnGitHub
    self.operation = operation
    self.behindBase = behindBase
    self.baseConflicts = baseConflicts
    self.pushed = pushed
    self.upstream = upstream
    self.baseRemote = baseRemote
    self.pullFrom = pullFrom
  }
}

/// The local branch against its remote branch: commits to push (`ahead`) and to pull (`behind`).
public struct ShipUpstream: Hashable, Sendable {
  public var ahead: Int
  public var behind: Int

  public init(ahead: Int, behind: Int) {
    self.ahead = ahead
    self.behind = behind
  }
}

/// The preflight's answer: what main read, or why it could not (a rebase leaves HEAD detached, so a failed preflight
/// still names the operation and 继续 / 中止 stay reachable).
public enum ShipPreflight: Hashable, Sendable {
  case ready(ShipReady)
  case failed(message: String, operation: ShipOperation?)

  public var ready: ShipReady? {
    if case .ready(let ready) = self { return ready }
    return nil
  }

  public var operation: ShipOperation? {
    switch self {
    case .ready(let ready): ready.operation
    case .failed(_, let operation): operation
    }
  }
}
