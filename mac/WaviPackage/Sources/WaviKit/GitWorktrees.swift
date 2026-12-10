// A project's git worktrees for the right panel's Worktree view (PRD F17): the pure parsers for
// `git worktree list --porcelain`, `git diff --numstat`, `git rev-list`, `git for-each-ref`, reflogs and git config.
// Port of src/shared/git-worktrees.ts; Tests/WaviKitTests/Vectors/git-worktrees.json holds its outputs. Strings in
// UTF-16 units. Approaches (not code) follow lazygit (rebase head-name, main worktree detection) and VS Code's git
// extension (only offer --force for one recognised refusal), both MIT.

/// A raw entry of `git worktree list --porcelain`.
public struct PorcelainWorktree: Hashable, Sendable {
  public var path: String
  public var head: String?
  public var branch: String?
  public var bare: Bool
  public var locked: Bool
  /// `prunable <reason>`: the reason ('' when git gave none); nil when not prunable.
  public var prunable: String?

  public init(
    path: String, head: String? = nil, branch: String? = nil, bare: Bool = false, locked: Bool = false,
    prunable: String? = nil
  ) {
    self.path = path
    self.head = head
    self.branch = branch
    self.bare = bare
    self.locked = locked
    self.prunable = prunable
  }
}

/// Why a worktree was not removed.
public enum WorktreeRemoveRefusal: String, Hashable, Sendable {
  /// uncommitted changes (including untracked files)
  case dirty
  /// git could not tell whether there is uncommitted work or orphaned commits
  case unverified
  /// a detached HEAD with commits no branch / tag / remote has
  case unreachableCommits = "unreachable-commits"
  /// the uncommitted changes are no longer the ones the discard dialog named: nothing was removed
  case changed
  /// a rebase is in progress there
  case busy
  case locked
  /// the main checkout (or the project folder itself)
  case main
  /// not a worktree of this repository
  case unknown
  /// git refuses because of submodules: the one refusal `force` may get past
  case submodules
  /// any other git error
  case git
}

public struct UnreachableLog: Hashable, Sendable {
  public var commits: Int
  public var headIsSnapshot: Bool

  public init(commits: Int, headIsSnapshot: Bool) {
    self.commits = commits
    self.headIsSnapshot = headIsSnapshot
  }
}

public struct GitLineCounts: Hashable, Sendable {
  public var added: Int
  public var removed: Int

  public init(added: Int, removed: Int) {
    self.added = added
    self.removed = removed
  }
}

public enum GitWorktreesError: Error, Equatable {
  /// git printed something the parser does not understand: unknown is never safe.
  case unexpectedOutput
}

public enum GitWorktrees {
  /// Where Wavi puts new worktrees, under the home folder: `~/.tr/worktrees/<repo folder name>/<name>` (PRD F4).
  public static let waviWorktreesDir = [".tr", "worktrees"]

  /// Wavi's own snapshot commits (PRD F21 `--base snapshot`, F17 v1.218): a commit-tree of a working tree, on no
  /// branch by construction; not counted as commits removal would orphan. The committer counts too: an amend keeps
  /// the author and the subject but sets the committer to whoever amended.
  public static let snapshotAuthorName = "Wavi"
  public static let snapshotAuthorEmail = "wavi@localhost"
  public static let snapshotCommitterName = snapshotAuthorName
  public static let snapshotCommitterEmail = snapshotAuthorEmail
  public static let snapshotSubject = "Wavi snapshot"

  public static let maxDirtyFiles = 50

  /// Parses `git worktree list --porcelain` (one attribute per line, blank line between worktrees; paths with newlines
  /// are not supported, as in git's own non-z output).
  public static func parseWorktreePorcelain(_ output: String) -> [PorcelainWorktree] {
    var result: [PorcelainWorktree] = []
    for line in output.jsSplit("\n") {
      if line.jsStarts(with: "worktree ") {
        result.append(PorcelainWorktree(path: line.jsDropFirst("worktree ".utf16.count)))
        continue
      }
      if result.isEmpty { continue }
      let space = line.jsIndex(of: " ")
      let key = space.map { line.jsSlice(0, $0) } ?? line
      let value = space.map { line.jsSlice($0 + 1) } ?? ""
      switch key {
      case "HEAD": result[result.count - 1].head = GitLog.isZeros(value) ? nil : value
      case "branch": result[result.count - 1].branch = value.jsDroppingPrefix("refs/heads/")
      case "bare": result[result.count - 1].bare = true
      case "locked": result[result.count - 1].locked = true
      case "prunable": result[result.count - 1].prunable = value
      default: break
      }
    }
    return result
  }

  /// `git log --format=%an%x00%ae%x00%cn%x00%ce%x00%s <head> --not --branches --tags --remotes`: how many commits are
  /// not Wavi snapshot commits, and whether the first line (HEAD) is one. All five fields must match. Throws when git
  /// printed something else.
  public static func parseUnreachableLog(_ output: String) throws -> UnreachableLog {
    var lines = output.jsSplit("\n")
    if lines.last == "" { lines.removeLast() }
    var commits = 0
    var headIsSnapshot = false
    let snapshot = [
      snapshotAuthorName, snapshotAuthorEmail, snapshotCommitterName, snapshotCommitterEmail, snapshotSubject,
    ]
    for (index, line) in lines.enumerated() {
      let fields = line.jsSplit("\0")
      guard fields.count == 5 else { throw GitWorktreesError.unexpectedOutput }
      let isSnapshot = zip(fields, snapshot).allSatisfy { $0.jsEquals($1) }
      if index == 0 { headIsSnapshot = isSnapshot }
      if !isSnapshot { commits += 1 }
    }
    return UnreachableLog(commits: commits, headIsSnapshot: headIsSnapshot)
  }

  /// The main checkout is the first entry of `git worktree list`, unless that entry is the bare repository itself:
  /// then every worktree is a linked one. Decided before bare entries are dropped.
  public static func mainWorktreeIndex(_ entries: [PorcelainWorktree]) -> Int? {
    entries.first.map { $0.bare ? nil : 0 } ?? nil
  }

  /// Sums `git diff --numstat` lines ("added\tremoved\tpath"); binary files ("-\t-") count as no lines.
  public static func parseNumstat(_ output: String) -> GitLineCounts {
    var added = 0.0
    var removed = 0.0
    for line in output.jsSplit("\n") {
      let parts = line.jsSplit("\t")
      guard parts.count >= 2 else { continue }
      added += Double(JSNumber.intOrZero(JSNumber.parseInt(parts[0])))
      removed += Double(JSNumber.intOrZero(JSNumber.parseInt(parts[1])))
    }
    return GitLineCounts(added: JSNumber.intOrZero(added), removed: JSNumber.intOrZero(removed))
  }

  /// `^(\d+)\s+(\d+)\s*$` (`spaces`) or `^(\d+) (\d+)$`: the two numbers.
  static func twoNumbers(_ text: String, spaces: Bool) -> (Int, Int)? {
    let u = Array(text.utf16)
    var i = 0
    while i < u.count, JSCheck.isDigit(u[i]) { i += 1 }
    let first = i
    guard first > 0 else { return nil }
    if spaces {
      while i < u.count, JSText.isWhitespace(u[i]) { i += 1 }
    } else if i < u.count, u[i] == 0x20 {
      i += 1
    }
    guard i > first else { return nil }
    let second = i
    while i < u.count, JSCheck.isDigit(u[i]) { i += 1 }
    let end = i
    guard end > second else { return nil }
    if spaces { while i < u.count, JSText.isWhitespace(u[i]) { i += 1 } }
    guard i == u.count else { return nil }
    return (JSNumber.digits(JSText.string(u[0..<first])), JSNumber.digits(JSText.string(u[second..<end])))
  }

  /// `git rev-list --left-right --count <base>...<head>` prints "behind\tahead" (left = only in base).
  public static func parseAheadBehind(_ output: String) -> GitAheadBehind? {
    guard let (behind, ahead) = twoNumbers(output.jsTrimmed, spaces: true) else {
      return nil
    }
    return GitAheadBehind(ahead: ahead, behind: behind)
  }

  /// `git for-each-ref --format='%(refname:short)%00%(ahead-behind:<base>)' refs/heads` (git ≥ 2.41): one line per
  /// branch, "name\0ahead behind". Nil when the output is not in that shape (older git prints the atom literally or
  /// fails). A Swift dictionary: two branch names that are canonically equivalent are one key here.
  public static func parseForEachRefAheadBehind(_ output: String) -> [String: GitAheadBehind]? {
    var result: [String: GitAheadBehind] = [:]
    for line in output.jsSplit("\n") {
      if line.isEmpty { continue }
      let parts = line.jsSplit("\0")
      let name = parts[0]
      guard parts.count > 1, !parts[1].isEmpty, !name.isEmpty,
        let (ahead, behind) = twoNumbers(parts[1].jsTrimmed, spaces: false)
      else { return nil }
      result[name] = GitAheadBehind(ahead: ahead, behind: behind)
    }
    return result
  }

  /// Whether a branch ever had commits of its own, from its reflog subjects (`git reflog show --format=%gs <ref>`):
  /// "commit: …", "commit (amend): …", "commit (merge): …", "cherry-pick: …", "revert: …". Creation, fast-forwards and
  /// resets do not count. A missing reflog (empty) proves nothing.
  public static func hadOwnCommits(_ reflogSubjects: String) -> Bool {
    reflogSubjects.jsSplit("\n").contains { line in
      let units = Array(line.jsTrimmed.utf16)
      return ["commit", "cherry-pick", "revert"].contains { word in
        let w = Array(word.utf16)
        return units.starts(with: w) && (units.count == w.count || !GitLog.isWordUnit(units[w.count]))
      }
    }
  }

  /// Merged into the base: nothing on HEAD is missing from the base, and the branch made commits of its own.
  public static func isMergedInto(ahead: Int?, ownCommits: Bool) -> Bool { ahead == 0 && ownCommits }

  /// The branch a rebase works on, from `<gitdir>/rebase-merge/head-name` or `rebase-apply/head-name`.
  public static func parseRebaseHeadName(_ text: String) -> String? {
    let name = text.jsTrimmed
    if name.isEmpty || name.jsEquals("detached HEAD") { return nil }
    return name.jsDroppingPrefix("refs/heads/")
  }

  /// Which refusal a failed `git worktree remove` was; only `.submodules` may be retried with --force.
  public static func classifyRemoveError(_ message: String) -> WorktreeRemoveRefusal {
    // JavaScript's `/…/i` without the `u` flag folds ASCII letters only.
    let text = message.asciiLowercased
    if text.jsIncludes("containing submodules") { return .submodules }
    if text.jsIncludes("contains modified or untracked files") { return .dirty }
    if text.jsIncludes("is locked") || text.jsIncludes("locked working tree") { return .locked }
    return .git
  }

  /// The branch that counts as "main": origin's default branch when it exists locally, else `main` / `master`, else
  /// what the main checkout has out.
  public static func pickMainBranch(
    localBranches: [String], originHead: String?, mainCheckoutBranch: String?
  ) -> String? {
    func has(_ name: String) -> Bool { localBranches.contains { $0.jsEquals(name) } }
    if let fromOrigin = originHead?.jsDroppingPrefix("origin/"), !fromOrigin.isEmpty, has(fromOrigin) {
      return fromOrigin
    }
    for name in ["main", "master"] where has(name) { return name }
    return mainCheckoutBranch
  }

  /// Base branch per branch from `git config --get-regexp '^branch\..*\.base$'` ("branch.<name>.base <base>" lines).
  /// Branch names may contain dots, so the key is cut at the last ".base". A Swift dictionary (see
  /// parseForEachRefAheadBehind).
  public static func parseBaseConfig(_ output: String) -> [String: String] {
    var bases: [String: String] = [:]
    for line in output.jsSplit("\n") {
      // `/^branch\.(.+)\.base (.+)$/`: `.` takes no line terminator; the greedy name ends at the last ".base ".
      let u = Array(line.jsTrimmed.utf16)
      let prefix = Array("branch.".utf16)
      let marker = Array(".base ".utf16)
      guard u.starts(with: prefix), !u.contains(where: GitLog.isLineTerminator), u.count >= prefix.count + marker.count
      else { continue }
      let found = stride(from: u.count - marker.count, through: prefix.count + 1, by: -1).first { at in
        u[at..<at + marker.count].elementsEqual(marker) && at + marker.count < u.count
      }
      guard let at = found else { continue }
      bases[JSText.string(u[prefix.count..<at])] = JSText.string(u[(at + marker.count)...])
        .jsDroppingPrefix("refs/heads/")
    }
    return bases
  }

  /// Whether a `.git` path (relative to the common dir) is something the worktree list depends on.
  public static func affectsWorktreeList(_ relative: String) -> Bool {
    let path = relative.jsSplit("\\").joined(separator: "/")
    if path == "HEAD" || path == "packed-refs" || path == "worktrees" || path.jsStarts(with: "refs/heads/") {
      return true
    }
    // `^worktrees\/[^/]+$` and `^worktrees\/[^/]+\/(HEAD|locked)$`.
    guard path.jsStarts(with: "worktrees/") else { return false }
    let rest = path.jsDropFirst("worktrees/".utf16.count).jsSplit("/")
    if rest.count == 1 { return !rest[0].isEmpty }
    return rest.count == 2 && !rest[0].isEmpty && (rest[1] == "HEAD" || rest[1] == "locked")
  }
}
