// Contracts and parsers for the Git view of the right panel (PRD F6 / F17 Git · 图谱 + 变更, 悬停卡). Port of
// src/shared/git-graph/log.ts; Tests/WaviKitTests/Vectors/git-log.json holds its outputs. Strings are read in UTF-16
// units, as the TS does; numbers git prints are Ints here (the TS keeps a JavaScript number: a fraction git never
// prints is cut toward zero).

public struct GitCommit: Hashable, Sendable {
  public var hash: String
  /// First parent first.
  public var parents: [String]
  /// Committer time, epoch seconds.
  public var time: Int
  public var author: String
  public var subject: String

  public init(hash: String, parents: [String], time: Int, author: String, subject: String) {
    self.hash = hash
    self.parents = parents
    self.time = time
    self.author = author
    self.subject = subject
  }
}

public enum GitRefKind: String, Hashable, Sendable {
  case local, remote, tag
}

/// A branch or tag as the graph shows it (`GitRef` in the TS; SavedDispatch.swift's `GitRef` holds the name checks).
public struct GitGraphRef: Hashable, Sendable {
  /// Short name: `main`, `origin/main`, `v1.0`.
  public var name: String
  public var kind: GitRefKind
  /// The commit it points at (annotated tags peeled).
  public var hash: String

  public init(name: String, kind: GitRefKind, hash: String) {
    self.name = name
    self.kind = kind
    self.hash = hash
  }
}

public struct GitWorktreeEntry: Hashable, Sendable {
  /// Absolute, symlinks resolved by the caller.
  public var path: String
  public var head: String?
  /// Short branch name; nil when detached.
  public var branch: String?

  public init(path: String, head: String?, branch: String?) {
    self.path = path
    self.head = head
    self.branch = branch
  }
}

/// The default branch and its tip; the graph keeps it in column 0.
public struct GitTrunk: Hashable, Sendable {
  public var name: String
  public var hash: String

  public init(name: String, hash: String) {
    self.name = name
    self.hash = hash
  }
}

public enum GitChangeStatus: String, Hashable, Sendable {
  case modified = "M"
  case added = "A"
  case deleted = "D"
  case renamed = "R"
  case unmerged = "U"
}

public struct GitFileChange: Hashable, Sendable {
  public var path: String
  /// Where a rename came from.
  public var oldPath: String?
  public var status: GitChangeStatus
  /// Line counts; nil for binary files (and nested repos / files too large to count).
  public var added: Int?
  public var removed: Int?
  /// 未提交 only: a file git does not track yet.
  public var untracked: Bool?
  /// 未提交 only: an untracked folder that is a git repo of its own.
  public var nested: Bool?
  /// 未提交 only: an untracked file too large to count or diff.
  public var tooLarge: Bool?

  public init(
    path: String, oldPath: String? = nil, status: GitChangeStatus, added: Int?, removed: Int?,
    untracked: Bool? = nil, nested: Bool? = nil, tooLarge: Bool? = nil
  ) {
    self.path = path
    self.oldPath = oldPath
    self.status = status
    self.added = added
    self.removed = removed
    self.untracked = untracked
    self.nested = nested
    self.tooLarge = tooLarge
  }
}

public struct GitAheadBehind: Hashable, Sendable {
  public var ahead: Int
  public var behind: Int

  public init(ahead: Int, behind: Int) {
    self.ahead = ahead
    self.behind = behind
  }
}

public struct GitCoAuthor: Hashable, Sendable {
  public var name: String
  public var email: String

  public init(name: String, email: String) {
    self.name = name
    self.email = email
  }
}

public struct GitCommitFile: Hashable, Sendable {
  /// The new path of a rename.
  public var path: String
  public var added: Int
  public var removed: Int
  public var binary: Bool

  public init(path: String, added: Int, removed: Int, binary: Bool) {
    self.path = path
    self.added = added
    self.removed = removed
    self.binary = binary
  }
}

public struct GitCommitDetail: Hashable, Sendable {
  /// Message without its subject line and without the trailer block, trimmed.
  public var body: String
  public var coAuthors: [GitCoAuthor]
  public var parents: [String]
  /// The first `commitCardFiles` against the first parent (the empty tree for a root commit).
  public var files: [GitCommitFile]
  /// All files changed, `files` or not.
  public var fileCount: Int
  /// Lines over all files.
  public var total: Total

  public struct Total: Hashable, Sendable {
    public var added: Int
    public var removed: Int
  }
}

/// A branch's upstream (`GitBranchDetail.upstream` in the TS).
public struct GitUpstream: Hashable, Sendable {
  public var name: String
  public var ahead: Int
  public var behind: Int
  public var gone: Bool

  public init(name: String, ahead: Int, behind: Int, gone: Bool) {
    self.name = name
    self.ahead = ahead
    self.behind = behind
    self.gone = gone
  }
}

public enum GitLog {
  /// Commits per `git log` page.
  public static let graphPageSize = 200
  /// A reload asks for everything that was loaded (so scrolling deep survives refs moving), up to this many.
  public static let graphMaxReload = 20_000
  /// `git log --format` fields: hash, parents, committer time, author, subject — unit / record separated.
  public static let logFormat = "%H%x1f%P%x1f%ct%x1f%an%x1f%s%x1e"
  /// `git for-each-ref --format`: object, peeled object (annotated tags), full ref name.
  public static let refFormat = "%(objectname)%00%(*objectname)%00%(refname)"
  /// `git show` format for a commit card: raw message, parents, the trailers git finds, the Co-authored-by values;
  /// `--numstat -z` follows.
  public static let detailFormat =
    "%x1e%B%x1e%P%x1e%(trailers:only,unfold)%x1e%(trailers:key=Co-authored-by,valueonly,unfold)%x1e"
  /// Files a commit card lists; the rest is only counted.
  public static let commitCardFiles = 5

  /// `/^[0-9a-f]{7,64}$/`.
  static func isHexId(_ s: String) -> Bool {
    JSCheck.matches(s, all: { JSCheck.isDigit($0) || (0x61...0x66).contains($0) }, min: 7, max: 64)
  }

  /// Output of `git log --format=<logFormat>`.
  public static func parseLog(_ out: String) -> [GitCommit] {
    var commits: [GitCommit] = []
    for record in out.jsSplit("\u{1e}") {
      // Config can put other lines before a record (log.showSignature prints "No signature"); the record is the last.
      guard let line = record.jsSplit("\n").last(where: { $0.jsIncludes("\u{1f}") }), !line.isEmpty else { continue }
      let fields = line.jsSplit("\u{1f}")
      func field(_ i: Int, _ fallback: String) -> String { i < fields.count ? fields[i] : fallback }
      let hash = field(0, "")
      guard isHexId(hash) else { continue }
      let parents = field(1, "")
      commits.append(
        GitCommit(
          hash: hash, parents: parents.isEmpty ? [] : parents.jsSplit(" "),
          time: JSNumber.intOrZero(JSNumber.parse(field(2, "0"))), author: field(3, ""), subject: field(4, "")))
    }
    return commits
  }

  /// Output of `git for-each-ref --format=<refFormat> refs/heads refs/remotes refs/tags`.
  public static func parseRefs(_ out: String) -> [GitGraphRef] {
    var refs: [GitGraphRef] = []
    for line in out.jsSplit("\n") {
      let parts = line.jsSplit("\0")
      let object = parts[0]
      let peeled = parts.count > 1 ? parts[1] : ""
      let full = parts.count > 2 ? parts[2] : ""
      if object.isEmpty || full.isEmpty { continue }
      let hash = peeled.isEmpty ? object : peeled
      if full.jsStarts(with: "refs/heads/") {
        refs.append(GitGraphRef(name: full.jsSlice(11), kind: .local, hash: hash))
      } else if full.jsStarts(with: "refs/remotes/") {
        // origin/HEAD only repeats the remote's default branch.
        if !full.jsEnds(with: "/HEAD") { refs.append(GitGraphRef(name: full.jsSlice(13), kind: .remote, hash: hash)) }
      } else if full.jsStarts(with: "refs/tags/") {
        refs.append(GitGraphRef(name: full.jsSlice(10), kind: .tag, hash: hash))
      }
    }
    return refs
  }

  /// `/^0+$/`: the all-zero HEAD of an unborn branch.
  static func isZeros(_ s: String) -> Bool { !s.isEmpty && s.utf16.allSatisfy { $0 == 0x30 } }

  /// `git worktree list --porcelain -z`; bare and prunable (folder gone) entries are left out.
  public static func parseWorktreeList(_ out: String) -> [GitWorktreeEntry] {
    var entries: [GitWorktreeEntry] = []
    var current: (entry: GitWorktreeEntry, skip: Bool)?
    func flush() {
      if let c = current, !c.skip { entries.append(c.entry) }
      current = nil
    }
    for field in out.jsSplit("\0") {
      if field.isEmpty {
        flush()
        continue
      }
      let space = field.jsIndex(of: " ")
      let key = space.map { field.jsSlice(0, $0) } ?? field
      let value = space.map { field.jsSlice($0 + 1) } ?? ""
      if key == "worktree" {
        flush()
        current = (GitWorktreeEntry(path: value, head: nil, branch: nil), false)
      } else if current == nil {
        continue
      } else if key == "HEAD" {
        current!.entry.head = isZeros(value) ? nil : value
      } else if key == "branch" {
        current!.entry.branch = value.jsDroppingPrefix("refs/heads/")
      } else if key == "bare" || key == "prunable" {
        current!.skip = true
      }
    }
    flush()
    return entries
  }

  /// The default branch: local main / master, else whatever origin/HEAD names, else origin/main / master.
  public static func pickTrunk(_ refs: [GitGraphRef], originHead: String?) -> GitTrunk? {
    for name in ["main", "master"] {
      if let ref = refs.first(where: { $0.kind == .local && $0.name == name }) {
        return GitTrunk(name: ref.name, hash: ref.hash)
      }
    }
    if let originHead, !originHead.isEmpty {
      let short = originHead.jsDroppingPrefix("refs/remotes/")
      let local = refs.first { $0.kind == .local && "origin/\($0.name)".jsEquals(short) }
      let remote = refs.first { $0.kind == .remote && $0.name.jsEquals(short) }
      if let ref = local ?? remote { return GitTrunk(name: ref.name, hash: ref.hash) }
    }
    for name in ["origin/main", "origin/master"] {
      if let ref = refs.first(where: { $0.kind == .remote && $0.name == name }) {
        return GitTrunk(name: ref.name, hash: ref.hash)
      }
    }
    return nil
  }

  /// A branch name git itself would accept (`git check-ref-format --branch` rules), unicode included — and never one
  /// that could be read as an option. Callers still pass them as `refs/heads/<name>` / `refs/remotes/<name>`.
  public static func isValidRefName(_ name: String) -> Bool { GitRef.isValidName(name) }

  /// `.` in a JavaScript regular expression: anything but a line terminator.
  static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }

  /// A full branch ref callers may diff against: `refs/heads/<name>` or `refs/remotes/<name>`.
  public static func isBaseRef(_ ref: String) -> Bool {
    for prefix in ["refs/heads/", "refs/remotes/"] where ref.jsStarts(with: prefix) {
      let name = ref.jsDropFirst(prefix.utf16.count)
      // `(.+)$`: at least one unit, no line terminator.
      return !name.isEmpty && !name.utf16.contains(where: isLineTerminator) && isValidRefName(name)
    }
    return false
  }

  /// A full or abbreviated commit id: what callers accept for a commit card.
  public static func isCommitId(_ value: String) -> Bool { isHexId(value) }

  // MARK: 变更 (F5)

  static func statusOf(_ letter: UInt16) -> GitChangeStatus {
    switch letter {
    case 0x41, 0x43: .added  // A, C
    case 0x44: .deleted
    case 0x55: .unmerged
    case 0x52: .renamed
    default: .modified
    }
  }

  /// One `git diff -M --raw --numstat -z` → files with status and line counts (renames keyed by the new path, `-`
  /// counts = binary). Raw entries come first (`:mode mode sha sha X\0path\0`, two paths for R / C), then numstat
  /// entries.
  public static func parseRawNumstat(_ out: String) -> [GitFileChange] {
    // Keyed by UTF-16 units, as the TS Maps are (an NFC and an NFD spelling of a path are two files).
    var status: [[UInt16]: (path: String, status: GitChangeStatus, oldPath: String?)] = [:]
    var counts: [[UInt16]: (added: Int?, removed: Int?)] = [:]
    func num(_ s: String) -> Int? { s == "-" ? nil : JSNumber.intOrZero(JSNumber.parse(s)) }
    let fields = out.jsSplit("\0")
    func at(_ i: Int) -> String { i < fields.count ? fields[i] : "" }
    var i = 0
    while i < fields.count {
      defer { i += 1 }
      let field = fields[i]
      if field.isEmpty { continue }
      if field.jsStarts(with: ":") {
        let after = field.jsLastIndex(of: 0x20).map { $0 + 1 } ?? 0
        let letter = field.jsSlice(after).jsFirstUnit ?? 0x4D
        if letter == 0x52 || letter == 0x43 {
          i += 1
          let oldPath = at(i)
          i += 1
          let path = at(i)
          if !path.isEmpty { status[path.jsKey] = letter == 0x52 ? (path, .renamed, oldPath) : (path, .added, nil) }
        } else {
          i += 1
          let path = at(i)
          if !path.isEmpty { status[path.jsKey] = (path, statusOf(letter), nil) }
        }
        continue
      }
      let parts = field.jsSplit("\t")
      let added = parts[0]
      let removed = parts.count > 1 ? parts[1] : "0"
      let path = parts.count > 2 ? parts[2] : ""
      if !path.isEmpty {
        counts[path.jsKey] = (num(added), num(removed))
      } else {
        // Rename: the two paths follow as fields of their own.
        i += 2
        let newPath = at(i)
        if !newPath.isEmpty { counts[newPath.jsKey] = (num(added), num(removed)) }
      }
    }
    let changes = status.map { key, entry in
      let count = counts[key] ?? (0, 0)
      return GitFileChange(
        path: entry.path, oldPath: entry.oldPath.flatMap { $0.isEmpty ? nil : $0 }, status: entry.status,
        added: count.added, removed: count.removed)
    }
    return changes.sorted(by: byPath)
  }

  /// The TS `byPath` comparator as an ordering: paths compared in UTF-16 units.
  public static func byPath(_ a: GitFileChange, _ b: GitFileChange) -> Bool { a.path.jsPrecedes(b.path) }

  /// `git rev-list --left-right --count base...HEAD` → behind (left) and ahead (right).
  public static func parseLeftRight(_ out: String) -> GitAheadBehind {
    let words = jsSplitWhitespace(out.jsTrimmed)
    let behind = words.count > 0 ? words[0] : "0"
    let ahead = words.count > 1 ? words[1] : "0"
    return GitAheadBehind(
      ahead: JSNumber.intOrZero(JSNumber.parse(ahead)), behind: JSNumber.intOrZero(JSNumber.parse(behind)))
  }

  /// `split(/\s+/)`.
  static func jsSplitWhitespace(_ s: String) -> [String] {
    let units = Array(s.utf16)
    var pieces: [String] = []
    var start = 0
    var i = 0
    while i < units.count {
      if JSText.isWhitespace(units[i]) {
        pieces.append(JSText.string(units[start..<i]))
        while i < units.count, JSText.isWhitespace(units[i]) { i += 1 }
        start = i
      } else {
        i += 1
      }
    }
    pieces.append(JSText.string(units[start...]))
    return pieces
  }

  // MARK: 悬停卡 (F17 v1.310)

  /// `Name <email>` → name and email; a bare value is a name.
  static func parsePerson(_ value: String) -> GitCoAuthor {
    let trimmed = value.jsTrimmed
    let units = Array(trimmed.utf16)
    // `/^(.*?)\s*<([^<>]*)>\s*$/` on a trimmed value: it ends with `>`, the `<` is the last one, nothing between them
    // is `<` or `>`, and the name before it holds no line terminator.
    if units.last == 0x3E, let open = units.dropLast().lastIndex(of: 0x3C),
      !units[(open + 1)..<(units.count - 1)].contains(0x3E)
    {
      let name = JSText.trim(units[..<open])
      if !name.contains(where: GitLog.isLineTerminator) {
        return GitCoAuthor(
          name: JSText.string(name), email: JSText.string(JSText.trim(units[(open + 1)..<(units.count - 1)])))
      }
    }
    return GitCoAuthor(name: trimmed, email: "")
  }

  /// `/^(\d+|-)$/`.
  static func isCount(_ s: String) -> Bool { s == "-" || JSCheck.matches(s, all: JSCheck.isDigit, min: 1, max: .max) }

  /// `git show --numstat -z -M` entries: `added\tremoved\tpath\0`, a rename `added\tremoved\t\0old\0new\0`; `-` =
  /// binary.
  static func parseNumstatFiles(_ out: String) -> [GitCommitFile] {
    var files: [GitCommitFile] = []
    let fields = out.jsSplit("\0")
    var i = 0
    while i < fields.count {
      defer { i += 1 }
      let field = fields[i]
      if field.isEmpty { continue }
      // Split at the first two tabs only: a path may contain tabs.
      guard let first = field.jsIndex(of: "\t"), let second = field.jsIndex(of: "\t", from: first + 1) else { continue }
      let added = field.jsSlice(0, first)
      let removed = field.jsSlice(first + 1, second)
      guard isCount(added), isCount(removed) else { continue }
      var target = field.jsSlice(second + 1)
      if target.isEmpty {
        i += 2
        target = i < fields.count ? fields[i] : ""
      }
      if target.isEmpty { continue }
      let binary = added == "-" || removed == "-"
      files.append(
        GitCommitFile(
          path: target, added: binary ? 0 : JSNumber.digits(added), removed: binary ? 0 : JSNumber.digits(removed),
          binary: binary))
    }
    return files
  }

  /// `split(/\n{2,}/)`.
  static func splitParagraphs(_ s: String) -> [String] {
    let units = Array(s.utf16)
    var pieces: [String] = []
    var start = 0
    var i = 0
    while i < units.count {
      if units[i] == 0x0A, i + 1 < units.count, units[i + 1] == 0x0A {
        var end = i
        while end < units.count, units[end] == 0x0A { end += 1 }
        pieces.append(JSText.string(units[start..<i]))
        start = end
        i = end
      } else {
        i += 1
      }
    }
    pieces.append(JSText.string(units[start...]))
    return pieces
  }

  /// Output of `git show -m --first-parent -M --numstat -z --format=<detailFormat> <commit>`.
  public static func parseCommitDetail(_ out: String) -> GitCommitDetail {
    let parts = out.jsSplit("\u{1e}")
    func part(_ i: Int) -> String { i < parts.count ? parts[i] : "" }
    var paragraphs = splitParagraphs(part(1).jsTrimmedEnd)
    // The trailer block git reports is the message's last paragraph — never the subject's own.
    if !part(3).jsTrimmed.isEmpty && paragraphs.count > 1 { paragraphs.removeLast() }
    let coAuthors = part(4).jsSplit("\n")
      .filter { !$0.jsTrimmed.isEmpty }
      .map(parsePerson)
      .filter { !$0.name.isEmpty || !$0.email.isEmpty }
    let rest = parts.count > 5 ? parts[5...].joined(separator: "\u{1e}") : ""
    let files = parseNumstatFiles(
      JSText.string(rest.utf16.drop(while: { $0 == 0x0A || $0 == 0x00 })))
    return GitCommitDetail(
      body: paragraphs.dropFirst().joined(separator: "\n\n").jsTrimmed,
      coAuthors: coAuthors,
      parents: part(2).jsSplit(" ").filter { !$0.isEmpty },
      files: Array(files.prefix(commitCardFiles)),
      fileCount: files.count,
      total: GitCommitDetail.Total(
        added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed }))
  }

  /// `[A-Za-z0-9_]`: JavaScript's `\w` without the `u` flag.
  static func isWordUnit(_ unit: UInt16) -> Bool { JSCheck.isAlnum(unit) || unit == 0x5F }

  /// The first `<word> <digits>` in `text` (`/word (\d+)/.exec(text)?.[1]`).
  static func number(after word: String, in text: String) -> Int? {
    let units = Array(text.utf16)
    let needle = Array((word + " ").utf16)
    guard units.count > needle.count else { return nil }
    for start in 0..<(units.count - needle.count) where units[start..<start + needle.count].elementsEqual(needle) {
      var end = start + needle.count
      while end < units.count, JSCheck.isDigit(units[end]) { end += 1 }
      if end > start + needle.count { return JSNumber.digits(JSText.string(units[(start + needle.count)..<end])) }
    }
    return nil
  }

  /// `/\bword\b/.test(text)` for an ASCII word.
  static func containsWord(_ word: String, in text: String) -> Bool {
    let units = Array(text.utf16)
    let needle = Array(word.utf16)
    guard units.count >= needle.count else { return false }
    return (0...(units.count - needle.count)).contains { start in
      units[start..<start + needle.count].elementsEqual(needle)
        && (start == 0 || !isWordUnit(units[start - 1]))
        && (start + needle.count == units.count || !isWordUnit(units[start + needle.count]))
    }
  }

  /// `%(upstream:short)%00%(upstream:track)` of one ref: `[ahead 1, behind 2]`, `[gone]` or empty; nil without an
  /// upstream.
  public static func parseUpstream(_ out: String) -> GitUpstream? {
    let text = out.jsEnds(with: "\n") ? out.jsSlice(0, out.jsLength - 1) : out
    let parts = text.jsSplit("\0")
    let name = parts[0]
    let track = parts.count > 1 ? parts[1] : ""
    if name.isEmpty { return nil }
    return GitUpstream(
      name: name, ahead: number(after: "ahead", in: track) ?? 0, behind: number(after: "behind", in: track) ?? 0,
      gone: containsWord("gone", in: track))
  }
}
