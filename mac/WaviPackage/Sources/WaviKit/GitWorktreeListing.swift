// The pure half of src/main/git-worktrees.ts (PRD F17 Worktree view, v1.217 untracked links, v1.218 丢弃并删除; PRD
// §6.21): the listing and removal results, the discard payload's checks, and the decisions between the git runs.
// WaviCore's GitWorktreeService runs git; Tests/WaviKitTests/Vectors/git-worktrees-main.json holds the TS outputs.

public struct GitWorktreeInfo: Hashable, Sendable {
  /// Path as `git worktree list` prints it.
  public var path: String
  /// `path` with symlinks resolved (equals `path` when it no longer exists).
  public var realPath: String
  /// Commit checked out; nil for an unborn branch.
  public var head: String?
  /// Short branch name; nil when detached.
  public var branch: String?
  /// The repository's main checkout. False for every entry of a bare repository's worktrees.
  public var isMain: Bool
  public var locked: Bool
  /// The folder is gone; why, in git's words, or nil when it is there.
  public var prunable: String?
  /// Branch being rebased in this worktree (it shows as detached meanwhile), else nil.
  public var rebasing: String?
  /// Detached only: commits of HEAD no branch, tag or remote has (Wavi's snapshots aside); nil when unchecked.
  public var unreachableCommits: Int?
  /// Detached at a commit Wavi made as a snapshot.
  public var snapshot: Bool
  /// Branch the ahead / behind and merged state compare with; nil for the base itself or when there is none.
  public var base: String?
  public var ahead: Int?
  public var behind: Int?
  /// Merged into `base`: nothing ahead, and the branch had commits of its own.
  public var merged: Bool
  /// Uncommitted line stats vs HEAD (untracked files are not counted).
  public var added: Int
  public var removed: Int
  /// Uncommitted paths (tracked changes and untracked files), at most `maxDirtyFiles`. Not an untracked symlink.
  public var dirtyFiles: [String]
  /// All uncommitted paths; nil when `git status` failed (unknown is never treated as clean).
  public var dirtyCount: Int?
  /// False when this listing skipped the per-worktree details (a partial refresh); keep the previous ones.
  public var detailed: Bool

  public init(
    path: String, realPath: String, head: String?, branch: String?, isMain: Bool, locked: Bool, prunable: String?,
    rebasing: String?, unreachableCommits: Int?, snapshot: Bool, base: String?, ahead: Int?, behind: Int?,
    merged: Bool, added: Int, removed: Int, dirtyFiles: [String], dirtyCount: Int?, detailed: Bool
  ) {
    self.path = path
    self.realPath = realPath
    self.head = head
    self.branch = branch
    self.isMain = isMain
    self.locked = locked
    self.prunable = prunable
    self.rebasing = rebasing
    self.unreachableCommits = unreachableCommits
    self.snapshot = snapshot
    self.base = base
    self.ahead = ahead
    self.behind = behind
    self.merged = merged
    self.added = added
    self.removed = removed
    self.dirtyFiles = dirtyFiles
    self.dirtyCount = dirtyCount
    self.detailed = detailed
  }
}

public struct GitWorktreeListing: Hashable, Sendable {
  public var worktrees: [GitWorktreeInfo]
  /// Resolved path of each known path asked about (missing ones are left out).
  public var realPaths: [String: String]

  public init(worktrees: [GitWorktreeInfo], realPaths: [String: String]) {
    self.worktrees = worktrees
    self.realPaths = realPaths
  }
}

public enum WorktreeRemoveResult: Hashable, Sendable {
  case removed
  case refused(WorktreeRemoveRefusal, message: String?)
}

/// What a 丢弃并删除 confirmation showed: how many uncommitted paths and which.
public struct WorktreeDiscard: Hashable, Sendable {
  public var count: Int
  public var files: [String]

  public init(count: Int, files: [String]) {
    self.count = count
    self.files = files
  }
}

/// One worktree's uncommitted state as the listing and removal read it (`DirtyState`).
public struct WorktreeDirtyState: Hashable, Sendable {
  public var added: Int
  public var removed: Int
  public var dirtyFiles: [String]
  public var dirtyCount: Int?
  /// Untracked symbolic links, relative to the worktree: removing the worktree only drops them.
  public var untrackedLinks: [String]

  public init(added: Int, removed: Int, dirtyFiles: [String], dirtyCount: Int?, untrackedLinks: [String]) {
    self.added = added
    self.removed = removed
    self.dirtyFiles = dirtyFiles
    self.dirtyCount = dirtyCount
    self.untrackedLinks = untrackedLinks
  }

  /// git could not tell.
  public static let unknown = WorktreeDirtyState(
    added: 0, removed: 0, dirtyFiles: [], dirtyCount: nil, untrackedLinks: [])
}

extension GitWorktrees {
  static let maxPath = 4096
  public static let maxKnownPaths = 1000
  /// Git processes one listing may run at once.
  public static let maxParallelGit = 4
  /// The worktree list watcher's debounce.
  public static let watchDebounceMs = 500
  /// The worktree view's git runs (worktree-files.ts `git`).
  public static let gitTimeoutMs = 10_000
  public static let maxBuffer = 64 * 1024 * 1024

  /// A non-empty absolute path without NUL, at most 4096 UTF-16 units (`isPath`).
  public static func isPath(_ value: String) -> Bool {
    !value.isEmpty && value.utf16.count <= maxPath && !value.utf16.contains(0) && NodePath.isAbsolute(value)
  }

  /// The discard payload's checks (`parseDiscard`): a count of at least 1 and at most `maxDirtyFiles` paths, each
  /// non-empty, at most 4096 units and without NUL; throws 'invalid discard' otherwise.
  public static func validate(_ discard: WorktreeDiscard) throws {
    if discard.count < 1 || discard.files.count > maxDirtyFiles
      || !discard.files.allSatisfy({ !$0.isEmpty && $0.utf16.count <= maxPath && !$0.utf16.contains(0) })
    {
      throw GitRequestError("invalid discard")
    }
  }

  /// git's own words of a failed run: the last two lines on one line, at most 500 units (`gitMessage`).
  public static func gitMessage(_ text: String) -> String {
    let lines = text.jsTrimmed.jsSplit("\n")
    return lines.suffix(2).joined(separator: " ").jsSlice(0, 500)
  }

  /// `for-each-ref --format=%(refname:short)%00%(objectname) refs/heads` → branch → commit.
  public static func localBranches(_ out: String) -> [String: String] {
    var heads: [String: String] = [:]
    for line in out.jsSplit("\n") {
      let parts = line.jsSplit("\0")
      if !parts[0].isEmpty, parts.count > 1, !parts[1].isEmpty { heads[parts[0]] = parts[1] }
    }
    return heads
  }

  /// A status's paths in sorted order (UTF-16), split into the uncommitted ones and the untracked symlinks
  /// (`isLink(path)` for an untracked plain path; an untracked folder `dir/` never is one).
  public static func splitDirty(_ changes: [String: GitLetter], isLink: (String) -> Bool) -> (
    files: [String], links: [String]
  ) {
    var files: [String] = []
    var links: [String] = []
    for file in changes.keys.sorted(by: { $0.jsPrecedes($1) }) {
      if changes[file] == .untracked && !file.jsEnds(with: "/") && isLink(file) {
        links.append(file)
      } else {
        files.append(file)
      }
    }
    return (files, links)
  }

  /// Whether any of `files` is tracked (`diff HEAD` has lines for it).
  public static func hasTracked(_ files: [String], _ changes: [String: GitLetter]) -> Bool {
    files.contains { changes[$0] != .untracked }
  }

  /// The base a branch compares with: its `branch.<name>.base`, else the main branch; nil when that is the branch.
  public static func baseFor(branch: String?, bases: [String: String], mainBranch: String?) -> String? {
    let wanted = branch.flatMap { bases[$0] } ?? mainBranch
    guard let wanted else { return nil }
    if let branch, wanted.jsEquals(branch) { return nil }
    return wanted
  }

  /// `a` and `b` hold the same paths in the same order.
  public static func sameList(_ a: [String], _ b: [String]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { $0.jsEquals($1) }
  }

  /// A worktree the listing did not detail this time (`only` left it out).
  public static func undetailed(_ entry: PorcelainWorktree, realPath: String, isMain: Bool) -> GitWorktreeInfo {
    GitWorktreeInfo(
      path: entry.path, realPath: realPath, head: entry.head, branch: entry.branch, isMain: isMain,
      locked: entry.locked, prunable: entry.prunable, rebasing: nil, unreachableCommits: nil, snapshot: false,
      base: nil, ahead: nil, behind: nil, merged: false, added: 0, removed: 0, dirtyFiles: [], dirtyCount: nil,
      detailed: false)
  }

  /// Why a link removal stopped: the link is outside the worktree.
  public static func linkOutside(_ link: String) -> String { "refusing to remove \(link): outside the worktree" }
}
