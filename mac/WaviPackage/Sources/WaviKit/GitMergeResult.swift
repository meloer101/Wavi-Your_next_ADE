// The pure half of src/main/git-merge.ts (PRD F4 本地合并, Figma 05; PRD §6.21): what the precheck reports, what a merge
// answers, and the decisions between its git runs (the commit message, the counts, what a failed run shows). WaviCore's
// GitMergeRunner runs git; Tests/WaviKitTests/Vectors/git-merge-main.json holds the TS outputs.

/// Where an operation in progress blocks the merge.
public enum MergeBusyPlace: String, Hashable, Sendable {
  case worktree, base
}

/// Why the worktree cannot be merged at all (nothing the merge method changes).
public enum MergeBlocker: Hashable, Sendable {
  /// the worktree is not on a branch
  case detached
  /// there is no base to merge into (no `branch.<name>.base`, no main branch), or it is the branch itself
  case noBase
  /// the base is not a local branch
  case baseMissing(base: String)
  /// a merge / rebase / cherry-pick / revert is in progress in the worktree or in the base's checkout
  case busy(where: MergeBusyPlace, operation: GitOperation)
  /// the branch has no commits the base lacks; `merged` when it made commits of its own (all in the base now)
  case nothing(merged: Bool)
  /// git is older than 2.38 (no `merge-tree --write-tree`)
  case oldGit
  /// the base's checkout has uncommitted changes in files the merge changes
  case baseDirty(files: [String])
  /// the worktree is the main checkout (it is on the base, or merging into itself)
  case main
  /// rebase only: the worktree has uncommitted changes to tracked files (git would refuse)
  case worktreeDirty
  /// git failed while checking
  case unverified(message: String)

  /// The TS `kind`.
  public var kind: String {
    switch self {
    case .detached: "detached"
    case .noBase: "no-base"
    case .baseMissing: "base-missing"
    case .busy: "busy"
    case .nothing: "nothing"
    case .oldGit: "old-git"
    case .baseDirty: "base-dirty"
    case .main: "main"
    case .worktreeDirty: "worktree-dirty"
    case .unverified: "unverified"
    }
  }
}

public struct MergePrecheck: Hashable, Sendable {
  /// The worktree's branch and the base it merges into ('' when unknown).
  public var branch = ""
  public var base = ""
  /// Commits as checked; the merge refuses to run when either moved meanwhile.
  public var head = ""
  public var baseHead = ""
  /// Commits on the branch the base lacks / on the base the branch lacks.
  public var ahead = 0
  public var behind = 0
  /// Files that would conflict; empty when the merge is clean.
  public var conflicts: [MergeConflict] = []
  /// Uncommitted paths in the worktree (not part of the merge); nil when git could not tell.
  public var uncommitted: Int?
  /// Where the base is checked out, if anywhere (the merge fast-forwards that checkout).
  public var baseCheckout: String?
  /// The base's upstream (e.g. origin/main) and how many commits it has that the base does not.
  public var upstream: String?
  public var upstreamAhead = 0
  /// The remote a push of the base goes to; nil without one.
  public var pushRemote: String?
  public var blocker: MergeBlocker?

  public init() {}
}

public enum MergeFailure: String, Hashable, Sendable {
  /// the branch or the base moved since the precheck: check again
  case stale
  /// the merge would conflict (or the rebase stopped on a conflict and was aborted)
  case conflict
  /// a precheck blocker (see `blocker`)
  case blocked
  case invalid
  /// any other git error; nothing was changed unless `rebased`
  case git
}

/// A merge that did not happen (`{ ok: false, … }`).
public struct MergeFailed: Hashable, Sendable {
  public var reason: MergeFailure
  public var message: String?
  /// Everything git printed when a git run failed (for classifying the failure; not for the interface).
  public var output: String?
  public var blocker: MergeBlocker?
  public var conflicts: [MergeConflict]?
  /// Rebase only: the branch was rebased onto the base but the base could not be moved.
  public var rebased: Bool?

  public init(
    reason: MergeFailure, message: String? = nil, output: String? = nil, blocker: MergeBlocker? = nil,
    conflicts: [MergeConflict]? = nil, rebased: Bool? = nil
  ) {
    self.reason = reason
    self.message = message
    self.output = output
    self.blocker = blocker
    self.conflicts = conflicts
    self.rebased = rebased
  }
}

public enum MergeResult: Hashable, Sendable {
  /// The base's new commit; `push` nil when not asked to push, '' pushed, otherwise git's error (the merge stands).
  case merged(commit: String, push: String?)
  case failed(MergeFailed)
}

/// Where a merge pushes the base (`options.remote` of `mergeWorktree`).
public enum MergePushTarget: Hashable, Sendable {
  /// The precheck's `pushRemote` when the request asks to push.
  case precheck
  /// Nowhere.
  case none
  /// This remote when the request asks to push.
  case named(String)
}

/// What a failed git run of the merge reports: its last lines, and all it printed for classifying it.
public struct GitRunFailure: Error, Hashable, Sendable, CustomStringConvertible {
  public var message: String
  public var output: String
  public var description: String { message }

  public init(message: String, output: String) {
    self.message = message
    self.output = output
  }
}

extension GitMerge {
  /// A merge's own git runs (merge-tree, rev-list, status).
  public static let gitTimeoutMs = 30_000
  /// A rebase or a fast-forward checks out files.
  public static let checkoutTimeoutMs = 5 * 60_000
  public static let pushTimeoutMs = 60_000
  /// stdout a merge's git run may print (UTF-16 units).
  public static let maxBuffer = 32 * 1024 * 1024
  public static let maxSquashSubjects = 100
  /// Nothing a merge runs may open an editor (rebase's todo list, commit messages).
  public static let noEditor = ["GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true"]
  /// Base files `base-dirty` names at most.
  public static let maxBaseDirtyFiles = 20

  /// Whether a merge-tree error means git is too old for `--write-tree` (`/write-tree|usage: git merge-tree/i`).
  public static func isOldGit(_ message: String) -> Bool {
    let text = message.asciiLowercased
    return text.jsIncludes("write-tree") || text.jsIncludes("usage: git merge-tree")
  }

  /// What a failed git run of the merge shows: git's last lines ('git failed' when it printed nothing), and stderr and
  /// stdout that are not blank, joined by a newline.
  public static func runFailure(stderr: String, stdout: String) -> GitRunFailure {
    let last = GitRun.lastLines(stderr.isEmpty ? stdout : stderr)
    let output = [stderr, stdout].filter { !$0.jsTrimmed.isEmpty }.joined(separator: "\n")
    return GitRunFailure(message: last.isEmpty ? "git failed" : last, output: output)
  }

  /// `git rev-list --left-right --count <base>...<head>`: behind, then ahead (0 for anything not a number).
  public static func counts(_ revList: String) -> (behind: Int, ahead: Int) {
    let words = GitLog.jsSplitWhitespace(revList.jsTrimmed)
    func number(_ i: Int) -> Int { i < words.count ? JSNumber.intOrZero(JSNumber.parse(words[i])) : 0 }
    return (number(0), number(1))
  }

  /// `Number(text.trim()) || 0` of a count git printed.
  public static func count(_ text: String) -> Int { JSNumber.intOrZero(JSNumber.parse(text.jsTrimmed)) }

  /// The one commit of a squash from `git log -1 --format=%B <head>`.
  public static func singleSquashCommit(_ body: String) -> SquashCommit {
    SquashCommit(subject: body.jsSplit("\n")[0], body: body)
  }

  /// `git log --reverse --format=%x1e%s%x1f%B <base>..<head>` → the commits a squash lists (subject not empty).
  public static func parseSquashLog(_ log: String) -> [SquashCommit] {
    log.jsSplit("\u{1e}").filter { $0.jsIncludes("\u{1f}") }.map { record in
      let parts = record.jsSplit("\u{1f}")
      return SquashCommit(subject: parts[0], body: (parts.count > 1 ? parts[1] : "").jsTrimmedEnd)
    }.filter { !$0.subject.isEmpty }
  }

  /// The commit message a merge or squash writes: git's merge subject; for a squash the agent's message (with its
  /// closing line) or the title and the commits' subjects.
  public static func commitMessage(_ request: MergeRequest, branch: String, base: String, commits: [SquashCommit])
    -> String
  {
    switch request.method {
    case .merge: mergeMessage(branch: branch, base: base)
    case .squash:
      request.message.map { withClosing($0, closes: request.closes) }
        ?? squashMessage(branch: branch, commits: commits, title: request.title, closes: request.closes)
    case .rebase: squashMessage(branch: branch, commits: commits, title: request.title)
    }
  }

  /// A failed push's text: stderr, else stdout (trimmed), else the exit code.
  public static func pushError(code: Int32, stderr: String, stdout: String) -> String {
    let err = stderr.jsTrimmed
    if !err.isEmpty { return err }
    let out = stdout.jsTrimmed
    return out.isEmpty ? "git exited with \(code)" : out
  }

  /// Why the base was not pushed: it tracks a branch of another name on that remote.
  public static func renamedUpstreamText(base: String, renamed: String, lang: Lang) -> String {
    localized("\(base) 跟踪的是 \(renamed)，不是同名分支，没有推送", lang)
  }
}
