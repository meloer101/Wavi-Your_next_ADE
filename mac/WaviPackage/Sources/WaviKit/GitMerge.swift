// Local merge of a worktree's branch into its base (PRD F4, Figma 05): the request validation and the pure parsers for
// `git merge-tree --write-tree`, `git status --porcelain=v1 -z` and the commit messages Wavi writes. Port of
// src/shared/git-merge.ts; Tests/WaviKitTests/Vectors/git-merge.json holds its outputs. Strings in UTF-16 units.
//
// The merge never runs in a working tree: the caller builds the merged (or squashed) commit with
// `merge-tree --write-tree` and `commit-tree`, then moves the base forward — `merge --ff-only` where the base is
// checked out, `update-ref` (compare-and-swap) where it is not.
import Foundation

public enum MergeMethod: String, CaseIterable, Hashable, Sendable {
  case squash, merge, rebase
}

/// A file `git merge-tree` could not merge, with git's conflict type (content, modify/delete, add/add, rename/…).
public struct MergeConflict: Hashable, Sendable {
  public var path: String
  public var type: String

  public init(path: String, type: String) {
    self.path = path
    self.type = type
  }
}

public enum GitOperation: String, Hashable, Sendable {
  case merge, rebase
  case cherryPick = "cherry-pick"
  case revert
}

public struct MergeRequest: Hashable, Sendable {
  /// The workspace project root (the caller refuses anything else).
  public var root: String
  /// The worktree whose branch is merged.
  public var worktree: String
  public var method: MergeMethod
  /// From the precheck: the merge refuses when either moved.
  public var head: String
  public var baseHead: String
  public var push: Bool
  /// Squash only: the commit's subject (the session's title); the caller falls back to the branch name.
  public var title: String?
  /// Squash only (exit A, PRD F16 v1.78): the whole agent-written message, subject first; wins over `title`.
  public var message: String?
  /// Squash only (PRD F26): an issue this merge finishes — `Closes #n` ends the message when no line closes it yet.
  public var closes: Int?

  public init(
    root: String, worktree: String, method: MergeMethod, head: String, baseHead: String, push: Bool,
    title: String? = nil, message: String? = nil, closes: Int? = nil
  ) {
    self.root = root
    self.worktree = worktree
    self.method = method
    self.head = head
    self.baseHead = baseHead
    self.push = push
    self.title = title
    self.message = message
    self.closes = closes
  }
}

/// One commit a squash lists: its subject and its whole message.
public struct SquashCommit: Hashable, Sendable {
  public var subject: String
  public var body: String

  public init(subject: String, body: String) {
    self.subject = subject
    self.body = body
  }
}

public enum GitMerge {
  public static let mergeMethods = MergeMethod.allCases
  static let maxPath = 4096
  static let maxTitle = 200
  /// Longest squash message the caller accepts.
  public static let maxMergeMessage = 10_000

  /// `/^[0-9a-f]{40}([0-9a-f]{24})?$/`.
  static func isSha(_ s: String) -> Bool {
    let units = s.utf16
    return (units.count == 40 || units.count == 64)
      && units.allSatisfy { JSCheck.isDigit($0) || (0x61...0x66).contains($0) }
  }

  static func absolutePath(_ value: JSONValue?) -> String? {
    guard case .string(let s)? = value, !s.isEmpty, s.utf16.count <= maxPath, !s.utf16.contains(0),
      s.jsStarts(with: "/")
    else { return nil }
    return s
  }

  /// Validates a merge request from the interface; nil when anything is off.
  public static func parseMergeRequest(_ raw: JSONValue) -> MergeRequest? {
    guard let r = raw.object, let root = absolutePath(r["root"]), let worktree = absolutePath(r["worktree"]),
      let method = r["method"]?.string.flatMap(MergeMethod.init(rawValue:)),
      let head = r["head"]?.string, isSha(head), let baseHead = r["baseHead"]?.string, isSha(baseHead),
      let push = r["push"]?.bool
    else { return nil }
    var request = MergeRequest(
      root: root, worktree: worktree, method: method, head: head, baseHead: baseHead, push: push)
    if let value = r["title"] {
      guard let text = value.string else { return nil }
      let title = oneLine(text).jsSlice(0, maxTitle)
      if !title.isEmpty { request.title = title }
    }
    if let value = r["message"] {
      guard let text = value.string, text.utf16.count <= maxMergeMessage else { return nil }
      let message = multiLine(text)
      if !message.isEmpty { request.message = message }
    }
    if let value = r["closes"] {
      guard let n = value.number, JSCheck.isInteger(n), n >= 1, n <= 1e9 else { return nil }
      request.closes = Int(n)
    }
    return request
  }

  /// `[\u0000-\u0008\u000b-\u001f\u007f-\u009f]`: the control characters a message drops (tab and line feed stay).
  static func isDroppedControl(_ unit: UInt16) -> Bool {
    unit <= 0x08 || (0x0B...0x1F).contains(unit) || (0x7F...0x9F).contains(unit)
  }

  /// A commit message as typed: line breaks and tabs kept, other control characters out, trailing spaces trimmed.
  public static func multiLine(_ text: String) -> String {
    let units = Array(text.utf16)
    var normalized: [UInt16] = []
    var i = 0
    // `\r\n?` → `\n`.
    while i < units.count {
      if units[i] == 0x0D {
        normalized.append(0x0A)
        i += units.count > i + 1 && units[i + 1] == 0x0A ? 2 : 1
      } else {
        normalized.append(units[i])
        i += 1
      }
    }
    let kept = normalized.filter { !isDroppedControl($0) }
    let lines = kept.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> ArraySlice<UInt16> in
      guard let last = line.lastIndex(where: { !JSText.isWhitespace($0) }) else { return [] }
      return line[...last]
    }
    var joined: [UInt16] = []
    for (n, line) in lines.enumerated() {
      if n > 0 { joined.append(0x0A) }
      joined.append(contentsOf: line)
    }
    // `\n{4,}` → three.
    var collapsed: [UInt16] = []
    var run = 0
    for unit in joined {
      run = unit == 0x0A ? run + 1 : 0
      if run <= 3 { collapsed.append(unit) }
    }
    return JSText.string(JSText.trim(ArraySlice(collapsed)))
  }

  /// `[\u0000-\u001f\u007f-\u009f]`.
  static func isControl(_ unit: UInt16) -> Bool { unit <= 0x1F || (0x7F...0x9F).contains(unit) }

  /// Control characters and line breaks out, runs of spaces collapsed.
  public static func oneLine(_ text: String) -> String {
    JSText.string(JSText.collapseWhitespace(text.utf16.map { isControl($0) ? 0x20 : $0 }))
  }

  public struct MergeTree: Hashable, Sendable {
    public var tree: String
    public var conflicts: [MergeConflict]
  }

  /// `git merge-tree --write-tree --name-only <base> <branch>` output (core.quotePath=false): the tree on the first
  /// line; when it conflicts, the conflicted paths follow, then a blank line and git's messages, whose
  /// `CONFLICT (<type>)` lines name each path's conflict type.
  public static func parseMergeTree(_ output: String, conflicted: Bool) -> MergeTree {
    let lines = output.jsSplit("\n")
    let tree = lines[0].jsTrimmed
    if !conflicted { return MergeTree(tree: tree, conflicts: []) }
    var paths: [String] = []
    var i = 1
    while i < lines.count && !lines[i].isEmpty {
      if !paths.contains(where: { $0.jsEquals(lines[i]) }) { paths.append(lines[i]) }
      i += 1
    }
    let messages = lines.dropFirst(i + 1).filter { $0.jsStarts(with: "CONFLICT (") }
    let conflicts = paths.map { path in
      let message = messages.first { mentions($0, path) }
      return MergeConflict(path: path, type: message.flatMap(conflictType) ?? "content")
    }
    return MergeTree(tree: tree, conflicts: conflicts)
  }

  /// `/^CONFLICT \(([^)]+)\)/`.
  static func conflictType(_ line: String) -> String? {
    let units = Array(line.utf16)
    let start = "CONFLICT (".utf16.count
    guard let close = units[start...].firstIndex(of: 0x29), close > start else { return nil }
    return JSText.string(units[start..<close])
  }

  /// Whether a merge message names `path` as a whole word ("… in src/a.ts", "a.ts deleted in …"), not inside another.
  static func mentions(_ line: String, _ path: String) -> Bool {
    line.jsEnds(with: " \(path)") || line.jsIncludes(" \(path) ") || line.jsIncludes(" \(path).")
      || line.jsIncludes(" \(path),")
  }

  /// git's merge commit subject: "Merge branch 'x'", plus " into y" unless y is main / master (as fmt-merge-msg does).
  public static func mergeMessage(branch: String, base: String) -> String {
    base == "main" || base == "master" ? "Merge branch '\(branch)'" : "Merge branch '\(branch)' into \(base)"
  }

  /// A GitHub closing keyword and the issue it names ("Closes #12", "fixes: acme/web#3", "Resolves https://…/issues/4"),
  /// anywhere in a line. The TS `/…/i` pattern with JavaScript's classes spelled out (ICU's `\b`, `\w`, `\s` and case
  /// folding are Unicode-wide; JavaScript's without the `u` flag are not).
  static let closingReference: NSRegularExpression = {
    let word = "A-Za-z0-9_"
    let space =
      "\\t\\n\\x{0B}\\f\\r \\x{A0}\\x{1680}\\x{2000}-\\x{200A}\\x{2028}\\x{2029}\\x{202F}\\x{205F}\\x{3000}\\x{FEFF}"
    func ci(_ text: String) -> String { text.map { "[\($0.uppercased())\($0)]" }.joined() }
    let keyword = "(?:\(ci("close"))[sSdD]?|\(ci("fix"))(?:[eE][sSdD])?|\(ci("resolve"))[sSdD]?)"
    let pattern =
      "(?<![\(word)])\(keyword)(?![\(word)]):?[\(space)]+"
      + "(?:(?:[\(word).-]+/[\(word).-]+)?#([0-9]+)|\(ci("http"))[sS]?://[^\(space)]+/\(ci("issues"))/([0-9]+))"
    return try! NSRegularExpression(pattern: pattern)
  }()

  static func closingMatches(_ line: String) -> [NSTextCheckingResult] {
    closingReference.matches(in: line, range: NSRange(location: 0, length: line.utf16.count))
  }

  /// Whether a line already closes issue `n` ("Closes #12", "fixes #12", "Resolves https://…/issues/12").
  static func closesIssue(_ line: String, _ n: Int) -> Bool {
    let text = line as NSString
    return closingMatches(line).contains { match in
      let group = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
      return JSNumber.digits(text.substring(with: group)) == n
    }
  }

  /// The message with `Closes #n` at its end, unless one of its lines already closes that issue (so a message that
  /// carries the line itself, from the agent's commit, never gets it twice). Without `closes`: the message unchanged.
  public static func withClosing(_ message: String, closes: Int?) -> String {
    guard let closes else { return message }
    if message.jsSplit("\n").contains(where: { closesIssue($0, closes) }) { return message }
    return "\(message.jsTrimmedEnd)\n\nCloses #\(closes)"
  }

  /// A squash commit's message: the title (the session's) and a list of the commits' subjects (oldest first), one
  /// commit or several. Without a title one commit keeps its own message and several get "Squash merge branch 'x'" and
  /// the list. The lines of the commits' bodies that close an issue ("Closes #12") follow the list, once each: GitHub
  /// closes the issue when they reach the default branch, as it would have from the commits themselves (PRD F16
  /// v1.192). `closes` (PRD F26): an issue this merge finishes, closed by a line at the end when no line closes it.
  public static func squashMessage(
    branch: String, commits: [SquashCommit], title: String? = nil, closes: Int? = nil
  ) -> String {
    let titled = title?.jsTrimmed ?? ""
    let message: String
    if commits.count == 1 && titled.isEmpty {
      let body = commits[0].body.jsTrimmed
      message = body.isEmpty ? commits[0].subject : body
    } else {
      let subject = titled.isEmpty ? "Squash merge branch '\(branch)'" : titled
      if commits.isEmpty {
        message = subject
      } else {
        // `body` is the whole message: its first line is the subject, which the list already carries.
        var closing: [String] = []
        var seen = Set<[UInt16]>()
        for commit in commits {
          for line in commit.body.jsSplit("\n").dropFirst().map(\.jsTrimmed) where !closingMatches(line).isEmpty {
            if seen.insert(line.jsKey).inserted { closing.append(line) }
          }
        }
        let list = commits.map { "- \($0.subject)" }.joined(separator: "\n")
        message = "\(subject)\n\n\(list)\n\(closing.isEmpty ? "" : "\n\(closing.joined(separator: "\n"))\n")"
      }
    }
    return withClosing(message, closes: closes)
  }

  /// Which operation a git dir shows in progress, from the names of the files and folders in it.
  public static func operationInProgress(_ entries: [String]) -> GitOperation? {
    func has(_ name: String) -> Bool { entries.contains { $0.jsEquals(name) } }
    if has("rebase-merge") || has("rebase-apply") { return .rebase }
    if has("MERGE_HEAD") { return .merge }
    if has("CHERRY_PICK_HEAD") { return .cherryPick }
    if has("REVERT_HEAD") { return .revert }
    return nil
  }

  /// Tracked paths with uncommitted changes, from `git status --porcelain=v1 -z` (untracked `??` entries skipped).
  public static func trackedDirtyPaths(_ statusZ: String) -> [String] {
    let parts = statusZ.jsSplit("\0")
    var paths: [String] = []
    var i = 0
    while i < parts.count {
      defer { i += 1 }
      let entry = parts[i]
      if entry.utf16.count < 4 { continue }
      let code = entry.jsSlice(0, 2)
      if code == "??" || code == "!!" { continue }
      paths.append(entry.jsSlice(3))
      // Renames and copies are followed by their source path.
      if code.jsFirstUnit == 0x52 || code.jsFirstUnit == 0x43 {
        i += 1
        paths.append(i < parts.count ? parts[i] : "")
      }
    }
    return paths.filter { !$0.isEmpty }
  }
}
