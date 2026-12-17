// The pure half of src/main/git-graph.ts (PRD F6 / F17 Git · 图谱 + 变更, 悬停卡; PRD §6.21): the requests and results
// the Git view's calls carry, their validation, and the decisions between the git runs (which revisions a page logs,
// the trunk, which base 已提交 compares against, an untracked file's entry, the signature). WaviCore's GitGraphService
// runs git; Tests/WaviKitTests/Vectors/git-graph-main.json holds the TS outputs.
import CryptoKit
import Foundation

/// A request or value the caller passed that a git call refuses (the TS `throw new Error('invalid …')`).
public struct GitRequestError: Error, Hashable, Sendable, CustomStringConvertible {
  public var message: String
  public var description: String { message }

  public init(_ message: String) { self.message = message }
}

public enum GitLogScope: String, Hashable, Sendable {
  case all, worktrees
}

public struct GitLogRequest: Hashable, Sendable {
  /// Any worktree of the repo (the active session's).
  public var root: String
  public var skip: Int
  public var limit: Int
  public var scope: GitLogScope
  /// Include remote-tracking branches (全部分支 only; 隐藏远程分支 turns it off).
  public var remotes: Bool
  /// Workspace worktree paths to resolve (symlinks), so the caller can match them to `worktrees`.
  public var known: [String]

  public init(root: String, skip: Int, limit: Int, scope: GitLogScope, remotes: Bool, known: [String]) {
    self.root = root
    self.skip = skip
    self.limit = limit
    self.scope = scope
    self.remotes = remotes
    self.known = known
  }
}

public struct GitLogPage: Hashable, Sendable {
  public var commits: [GitCommit]
  public var hasMore: Bool
  public var refs: [GitGraphRef]
  public var worktrees: [GitWorktreeEntry]
  /// HEAD of `root`.
  public var head: String?
  /// The default branch and its tip; the graph keeps it in column 0.
  public var trunk: GitTrunk?
  /// `known` path → its real path.
  public var realPaths: [String: String]
  /// Changes whenever a ref or a worktree HEAD moves.
  public var signature: String

  public init(
    commits: [GitCommit], hasMore: Bool, refs: [GitGraphRef], worktrees: [GitWorktreeEntry], head: String?,
    trunk: GitTrunk?, realPaths: [String: String], signature: String
  ) {
    self.commits = commits
    self.hasMore = hasMore
    self.refs = refs
    self.worktrees = worktrees
    self.head = head
    self.trunk = trunk
    self.realPaths = realPaths
    self.signature = signature
  }
}

public struct GitChanges: Hashable, Sendable {
  public var branch: String?
  /// The branch compared against for 已提交 (`main`, `origin/main`); nil when there is none (or this is it).
  public var base: String?
  /// Its full ref, for a file diff.
  public var baseRef: String?
  /// Commits on HEAD that the base does not have, and the other way round.
  public var ahead: Int
  public var behind: Int
  /// Working tree + index vs HEAD, untracked files included.
  public var uncommitted: [GitFileChange]
  /// Untracked files left out of `uncommitted` past the cap.
  public var untrackedOmitted: Int
  /// `base...HEAD`: what this branch committed since it left the base.
  public var committed: [GitFileChange]
  /// The commit HEAD was at when the list was read; nil without a commit.
  public var head: String?

  public init(
    branch: String?, base: String?, baseRef: String?, ahead: Int, behind: Int, uncommitted: [GitFileChange],
    untrackedOmitted: Int, committed: [GitFileChange], head: String?
  ) {
    self.branch = branch
    self.base = base
    self.baseRef = baseRef
    self.ahead = ahead
    self.behind = behind
    self.uncommitted = uncommitted
    self.untrackedOmitted = untrackedOmitted
    self.committed = committed
    self.head = head
  }
}

public enum GitDiffScope: String, Hashable, Sendable {
  case uncommitted, committed
}

public struct GitFileDiffRequest: Hashable, Sendable {
  public var root: String
  public var path: String
  public var oldPath: String?
  public var scope: GitDiffScope
  /// For `committed`: GitChanges.baseRef.
  public var baseRef: String?
  /// For `uncommitted`: a file git does not track yet.
  public var untracked: Bool

  public init(
    root: String, path: String, oldPath: String? = nil, scope: GitDiffScope, baseRef: String? = nil,
    untracked: Bool = false
  ) {
    self.root = root
    self.path = path
    self.oldPath = oldPath
    self.scope = scope
    self.baseRef = baseRef
    self.untracked = untracked
  }
}

public struct GitBranchDetail: Hashable, Sendable {
  /// The base the Worktree view compares against; nil when the branch is the base or none is found.
  public var base: String?
  public var ahead: Int?
  public var behind: Int?
  /// nil: no upstream configured.
  public var upstream: GitUpstream?

  public init(base: String?, ahead: Int?, behind: Int?, upstream: GitUpstream?) {
    self.base = base
    self.ahead = ahead
    self.behind = behind
    self.upstream = upstream
  }
}

/// What the Worktree view's base lookup found for one branch (`branchBase`).
public struct BranchBase: Hashable, Sendable {
  public var base: String?
  public var ahead: Int?
  public var behind: Int?

  public init(base: String?, ahead: Int?, behind: Int?) {
    self.base = base
    self.ahead = ahead
    self.behind = behind
  }

  public static let none = BranchBase(base: nil, ahead: nil, behind: nil)
}

/// What a page logs: the revisions, the refs it returns and the trunk kept in column 0.
public struct GitLogPlan: Hashable, Sendable {
  public var revs: [String]
  public var refs: [GitGraphRef]
  public var trunk: GitTrunk?
}

/// An untracked file's line count as read from disk (`countLines`).
public enum UntrackedLines: Hashable, Sendable {
  /// Lines, or nil for a binary or unreadable file.
  case lines(Int?)
  /// Past the preview cap.
  case large
}

/// A file diff's validated request: the relative path, the pathspecs and the base.
public struct GitDiffPlan: Hashable, Sendable {
  public var path: String
  public var paths: [String]
  public var scope: GitDiffScope
  public var baseRef: String?
  public var untracked: Bool
}

public enum GitGraph {
  public static let gitTimeoutMs = 15_000
  public static let fetchTimeoutMs = 60_000
  /// stdout a Git view command may print (UTF-16 units).
  public static let maxBuffer = 64 * 1024 * 1024
  static let maxPath = 4096
  public static let maxKnownPaths = 1000
  public static let maxSkip = 1_000_000
  /// Untracked files listed in 未提交 at most (the rest is counted).
  public static let maxUntracked = 1000
  /// Untracked files read at once to count their lines.
  public static let countConcurrency = 16
  /// git's empty tree: what an unborn branch is compared against.
  public static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
  /// The environment every Git view command adds: no index lock, pathspecs taken literally.
  public static let env = ["GIT_OPTIONAL_LOCKS": "0", "GIT_LITERAL_PATHSPECS": "1"]
  /// The text 拉取 answers for a folder that is no repository.
  public static func notRepo(_ lang: Lang) -> String { localized("不是 git 仓库", lang) }

  /// A non-empty absolute path without NUL, at most 4096 UTF-16 units (`isPathLike`).
  public static func isPathLike(_ value: String) -> Bool {
    !value.isEmpty && value.utf16.count <= maxPath && !value.utf16.contains(0) && NodePath.isAbsolute(value)
  }

  /// `parseLogRequest`'s checks on a typed request; throws with the TS message.
  public static func validate(_ request: GitLogRequest) throws {
    if !isPathLike(request.root) { throw GitRequestError("invalid worktree root") }
    if request.skip < 0 || request.skip > maxSkip { throw GitRequestError("invalid skip") }
    if request.limit < 1 || request.limit > GitLog.graphMaxReload { throw GitRequestError("invalid limit") }
    if request.known.count > maxKnownPaths || !request.known.allSatisfy(isPathLike) {
      throw GitRequestError("invalid known paths")
    }
  }

  /// Which revisions a page logs and which trunk it keeps: every branch and tag (remotes when shown) plus each worktree
  /// HEAD for 全部分支, only the worktree HEADs (the main checkout's is the trunk) for the worktree scope.
  /// `worktrees` are the listed ones in order, paths resolved; `originHead` is `symbolic-ref` trimmed ('' for none).
  public static func logPlan(
    scope: GitLogScope, remotes: Bool, allRefs: [GitGraphRef], originHead: String, worktrees: [GitWorktreeEntry]
  ) -> GitLogPlan {
    let refs = remotes || scope == .worktrees ? allRefs : allRefs.filter { $0.kind != .remote }
    // Worktree HEADs count as tips too (a detached HEAD is not on any branch).
    var heads: [String] = []
    for head in worktrees.compactMap(\.head) where !heads.contains(head) { heads.append(head) }
    var trunk = GitLog.pickTrunk(allRefs, originHead: originHead.isEmpty ? nil : originHead)
    let revs: [String]
    if scope == .all {
      revs = ["--branches", "--tags"] + (remotes ? ["--remotes"] : []) + heads
      // A remote trunk is not in the log when remotes are hidden; reserving column 0 for it would leave a gap.
      if let t = trunk, !refs.contains(where: { $0.hash == t.hash }), !heads.contains(t.hash) { trunk = nil }
    } else {
      revs = heads
      // Only what the worktrees reach: the main checkout's HEAD is the trunk there.
      trunk = worktrees.first.flatMap { main in main.head.map { GitTrunk(name: main.branch ?? "HEAD", hash: $0) } }
    }
    return GitLogPlan(revs: revs, refs: refs, trunk: trunk)
  }

  /// `git log` for one page: one commit more than `limit`, to tell whether there is more.
  public static func logArgs(skip: Int, limit: Int, revs: [String]) -> [String] {
    [
      "log", "--no-show-signature", "--topo-order", "--format=\(GitLog.logFormat)", "--skip=\(skip)",
      "--max-count=\(limit + 1)",
    ] + revs + ["--"]
  }

  /// The refs and worktrees signature: SHA-1 of the two listings with two NULs between, as hex.
  public static func signature(refsOut: String, worktreesOut: String) -> String {
    var hash = Insecure.SHA1()
    hash.update(data: Data(refsOut.utf8))
    hash.update(data: Data([0, 0]))
    hash.update(data: Data(worktreesOut.utf8))
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Lines of an untracked file's bytes: nil when it looks binary; a last line without a newline counts.
  public static func lineCount(_ data: [UInt8]) -> Int? {
    if WorktreeFiles.looksBinary(data) { return nil }
    if data.isEmpty { return 0 }
    let lines = data.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
    return data[data.count - 1] == 10 ? lines : lines + 1
  }

  /// An entry of `ls-files --others` as 未提交 lists it: a folder that is a repo of its own (`dir/`) is one nested
  /// entry, a file too large to count is marked, any other has its lines as added.
  public static func untrackedChange(_ entry: String, lines: UntrackedLines) -> GitFileChange {
    if entry.jsEnds(with: "/") {
      return GitFileChange(
        path: entry.jsSlice(0, -1), status: .added, added: nil, removed: nil, untracked: true, nested: true)
    }
    switch lines {
    case .large:
      return GitFileChange(path: entry, status: .added, added: nil, removed: nil, untracked: true, tooLarge: true)
    case .lines(let count):
      return GitFileChange(path: entry, status: .added, added: count, removed: count == nil ? nil : 0, untracked: true)
    }
  }

  /// Tracked changes and untracked entries in path order (a stable sort, as JavaScript's).
  public static func sortedChanges(_ changes: [GitFileChange]) -> [GitFileChange] {
    changes.enumerated().sorted { a, b in
      GitLog.byPath(a.element, b.element) || (!GitLog.byPath(b.element, a.element) && a.offset < b.offset)
    }.map(\.element)
  }

  /// The full ref of a branch name (local first), or nil.
  public static func refFor(_ name: String, refs: [GitGraphRef]) -> String? {
    if refs.contains(where: { $0.kind == .local && $0.name.jsEquals(name) }) { return "refs/heads/\(name)" }
    if refs.contains(where: { $0.kind == .remote && $0.name.jsEquals(name) }) { return "refs/remotes/\(name)" }
    return nil
  }

  /// `refs/heads/x` / `refs/remotes/o/x` → `x` / `o/x`.
  public static func shortName(_ ref: String) -> String {
    ref.jsStarts(with: "refs/heads/") ? ref.jsDropFirst(11) : ref.jsDroppingPrefix("refs/remotes/")
  }

  /// The remote ref `remoteAhead` asks git about: `counterpart` (the local branch on the remote it is read from, as
  /// `refs/remotes/<remote>/<name>`) when the local branch (at `local`) and that ref (at `remote`) both exist, differ,
  /// and this is not that remote branch checked out; nil otherwise.
  public static func remoteAheadCandidate(counterpart: String, branch: String?, local: String?, remote: String?)
    -> String?
  {
    guard let local, !local.isEmpty, let remote, !remote.isEmpty, local != remote else { return nil }
    if let branch, "refs/remotes/\(branch)".jsEquals(counterpart) { return nil }
    return counterpart
  }

  /// The bases 已提交 tries in order: the session's base (when a valid name), the default branch, HEAD's upstream.
  /// `originHead` and `upstream` are git's output trimmed ('' for none).
  public static func baseCandidates(base: String?, refs: [GitGraphRef], originHead: String, upstream: String)
    -> [String?]
  {
    [
      base.flatMap { GitLog.isValidRefName($0) ? $0 : nil },
      GitLog.pickTrunk(refs, originHead: originHead.isEmpty ? nil : originHead)?.name,
      upstream.isEmpty ? nil : upstream,
    ]
  }

  /// Whether `name` may be tried as a base for `branch` at all (`pickBase`'s first check).
  public static func isBaseCandidate(_ name: String?, branch: String?) -> Bool {
    guard let name, !name.isEmpty else { return false }
    if let branch, name.jsEquals(branch) { return false }
    return GitLog.isValidRefName(name)
  }

  /// `fileDiff`'s checks: the relative path, a rename's old path (a malformed one is ignored, an empty one refused), the
  /// scope's base; throws with the TS message. The root is checked when it is resolved.
  public static func diffPlan(_ request: GitFileDiffRequest) throws -> GitDiffPlan {
    guard let rel = WorktreeFiles.normalizeRelative(request.path), !rel.isEmpty else {
      throw GitRequestError("invalid path")
    }
    let old = request.oldPath.flatMap(WorktreeFiles.normalizeRelative)
    if old == "" { throw GitRequestError("invalid path") }
    if request.scope == .committed && !(request.baseRef.map(GitLog.isBaseRef) ?? false) {
      throw GitRequestError("invalid base")
    }
    let paths = old.map { $0.jsEquals(rel) ? [rel] : [$0, rel] } ?? [rel]
    return GitDiffPlan(
      path: rel, paths: paths, scope: request.scope, baseRef: request.baseRef, untracked: request.untracked)
  }

  /// `git diff` of a file: against the base (`committed`) or HEAD (the empty tree without a commit).
  public static func diffArgs(_ plan: GitDiffPlan, hasHead: Bool) -> [String] {
    let flags = ["diff", "--no-color", "--no-ext-diff", "-M"]
    if plan.scope == .committed { return flags + ["\(plan.baseRef ?? "")...HEAD", "--"] + plan.paths }
    return flags + [hasHead ? "HEAD" : emptyTree, "--"] + plan.paths
  }
}
