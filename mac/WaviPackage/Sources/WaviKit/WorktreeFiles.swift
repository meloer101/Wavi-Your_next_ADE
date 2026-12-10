// The right panel's 文件 view (PRD F17): the pure parsing of the git output behind a worktree's file tree. Port of
// src/shared/worktree-files.ts; Tests/WaviKitTests/Vectors/worktree-files.json holds its outputs. Paths are always
// POSIX, relative to the worktree root ('' = the root itself), and read in UTF-16 units as the TS does.
import Foundation

/// Git state of one path as the tree shows it: M modified · A added · D deleted · U untracked.
public enum GitLetter: String, Hashable, Sendable {
  case modified = "M"
  case added = "A"
  case deleted = "D"
  case untracked = "U"
}

public struct DirEntry: Hashable, Sendable {
  public var name: String
  public var dir: Bool

  public init(name: String, dir: Bool) {
    self.name = name
    self.dir = dir
  }
}

/// `git status` of a worktree. Keys ending in '/' cover a whole directory (an untracked or ignored folder).
public struct GitStatusSnapshot: Hashable, Sendable {
  public var changes: [String: GitLetter]
  public var ignored: [String]

  public init(changes: [String: GitLetter], ignored: [String]) {
    self.changes = changes
    self.ignored = ignored
  }
}

public enum LineMark: String, Hashable, Sendable {
  case add, mod
}

/// Lines `from`…`to` (1-based, inclusive) of the working file differ from HEAD.
public struct LineMarkRange: Hashable, Sendable {
  public var from: Int
  public var to: Int
  public var kind: LineMark
}

/// Lookups over a status snapshot for drawing the tree.
/// Paths are looked up by their UTF-16 units, as the TS object and Sets do.
public struct StatusIndex: Sendable {
  let changes: [[UInt16]: GitLetter]
  let ignoredExact: Set<[UInt16]>
  let ignoredFolders: [String]
  let changedFolders: Set<[UInt16]>
  let untrackedFolders: [String]
  /// Number of changed entries ("有改动 N").
  public let count: Int

  /// Letter of a path, including files inside an untracked folder.
  public func letter(_ path: String) -> GitLetter? {
    changes[path.jsKey] ?? changes[(path + "/").jsKey]
      ?? (WorktreeFiles.underAny(path, untrackedFolders) ? .untracked : nil)
  }

  /// A folder that contains changes (shown as "•").
  public func hasChanges(_ dir: String) -> Bool {
    changedFolders.contains(dir.jsKey) || WorktreeFiles.underAny(dir, untrackedFolders)
  }

  public func ignored(_ path: String) -> Bool {
    ignoredExact.contains(path.jsKey) || WorktreeFiles.underAny(path, ignoredFolders)
  }
}

public enum WorktreeFiles {
  /// Preview reads stop here; bigger files open in the default editor instead.
  public static let maxPreviewBytes = 1024 * 1024
  /// A directory listing returns at most this many entries.
  public static let maxDirEntries = 5000
  /// The filter searches at most this many paths.
  public static let maxListedFiles = 50_000
  /// Paths resolveLinks checks in one call (the terminal's and the chat's links ask in batches of this).
  public static let maxLinkPaths = 64

  static let english = Locale(identifier: "en")

  /// Folders first, then names in natural, case-insensitive order (Figma 13D): JavaScript's `localeCompare(…, 'en',
  /// { sensitivity: 'base', numeric: true })`, ties broken by UTF-16 order. Negative, 0 or positive.
  public static func compareEntries(_ a: DirEntry, _ b: DirEntry) -> Int {
    if a.dir != b.dir { return a.dir ? -1 : 1 }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive, .numeric]
    switch a.name.compare(b.name, options: options, range: nil, locale: english) {
    case .orderedAscending: return -1
    case .orderedDescending: return 1
    case .orderedSame: return a.name.jsPrecedes(b.name) ? -1 : b.name.jsPrecedes(a.name) ? 1 : 0
    }
  }

  /// Letter for a porcelain v2 `XY` pair (index, worktree). Deletions win, then additions; a rename, copy or
  /// conflict counts as a modification.
  public static func letterForXY(_ xy: String) -> GitLetter {
    if xy.utf16.contains(0x44) { return .deleted }
    if xy.jsFirstUnit == 0x41 { return .added }
    return .modified
  }

  /// Parses `git status --porcelain=v2 -z --ignored`. Porcelain paths are relative to the repository root; `prefix`
  /// (`git rev-parse --show-prefix`, e.g. 'packages/web/') is where the worktree root sits inside it. Entries outside
  /// the prefix are dropped, the rest are made relative to the worktree root.
  public static func parseGitStatus(_ output: String, prefix: String = "") -> GitStatusSnapshot {
    var changes: [String: GitLetter] = [:]
    var ignored: [String] = []
    let fields = output.jsSplit("\0")
    func local(_ path: String) -> String? {
      guard !path.isEmpty, path.jsStarts(with: prefix) else { return nil }
      let rest = path.jsDropFirst(prefix.utf16.count)
      return rest.isEmpty ? nil : rest
    }
    var i = 0
    while i < fields.count {
      defer { i += 1 }
      let entry = fields[i]
      if entry.isEmpty { continue }
      let kind = entry.jsFirstUnit
      if kind == 0x31 || kind == 0x32 || kind == 0x75 {  // '1' '2' 'u'
        // '1 XY sub mH mI mW hH hI path' · '2 … Xscore path\0orig' · 'u XY sub m1 m2 m3 mW h1 h2 h3 path'
        let parts = entry.jsSplit(" ")
        let skip = kind == 0x31 ? 8 : kind == 0x32 ? 9 : 10
        if let path = local(parts.dropFirst(skip).joined(separator: " ")) {
          changes[path] = kind == 0x75 ? .modified : letterForXY(parts.count > 1 ? parts[1] : "")
        }
        if kind == 0x32 { i += 1 }  // the rename's original path
      } else if kind == 0x3F {  // '?'
        if let path = local(entry.jsSlice(2)) { changes[path] = .untracked }
      } else if kind == 0x21 {  // '!'
        if let path = local(entry.jsSlice(2)) { ignored.append(path) }
      }
    }
    return GitStatusSnapshot(changes: changes, ignored: ignored)
  }

  /// `^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@`: removed (nil when absent), start and added (nil when absent).
  static func hunk(_ line: String) -> (removed: Int?, start: Int, added: Int?)? {
    let u = Array(line.utf16)
    var i = 0
    func literal(_ text: String) -> Bool {
      let t = Array(text.utf16)
      guard i + t.count <= u.count, u[i..<i + t.count].elementsEqual(t) else { return false }
      i += t.count
      return true
    }
    func digits() -> Int? {
      let from = i
      while i < u.count, JSCheck.isDigit(u[i]) { i += 1 }
      return i > from ? JSNumber.digits(JSText.string(u[from..<i])) : nil
    }
    func countAfterComma() -> Int? {
      guard i + 1 < u.count, u[i] == 0x2C, JSCheck.isDigit(u[i + 1]) else { return nil }
      i += 1
      return digits()
    }
    guard literal("@@ -"), digits() != nil else { return nil }
    let removed = countAfterComma()
    guard literal(" +"), let start = digits() else { return nil }
    let added = countAfterComma()
    guard literal(" @@") else { return nil }
    return (removed, start, added)
  }

  /// Changed line ranges of the working file from `git diff -U0 HEAD -- <file>`. Pure deletions leave no mark.
  public static func parseLineMarks(_ diff: String) -> [LineMarkRange] {
    var ranges: [LineMarkRange] = []
    for line in diff.jsSplit("\n") {
      guard let match = hunk(line) else { continue }
      let removed = match.removed ?? 1
      let added = match.added ?? 1
      if added == 0 { continue }
      ranges.append(
        LineMarkRange(from: match.start, to: match.start + added - 1, kind: removed == 0 ? .add : .mod))
    }
    return ranges
  }

  /// Whether `data` looks like a binary file: a NUL byte in its first 8 KB.
  public static func looksBinary(_ data: some Collection<UInt8>) -> Bool { data.prefix(8192).contains(0) }

  /// Every ancestor folder of a path: 'a/b/c.ts' → ['a', 'a/b'].
  public static func ancestors(_ path: String) -> [String] {
    let parts = path.jsSplit("/")
    return (1..<max(parts.count, 1)).map { parts[0..<$0].joined(separator: "/") }
  }

  /// Folders listed with a trailing '/', and whether `path` is one of them or inside one.
  static func underAny(_ path: String, _ folders: [String]) -> Bool {
    folders.contains { folder in path.jsEquals(folder.jsSlice(0, -1)) || path.jsStarts(with: folder) }
  }

  public static func indexStatus(_ snapshot: GitStatusSnapshot?) -> StatusIndex {
    let changes = snapshot?.changes ?? [:]
    var ignoredExact = Set<[UInt16]>()
    var ignoredFolders: [String] = []
    for path in snapshot?.ignored ?? [] {
      if path.jsEnds(with: "/") { ignoredFolders.append(path) } else { ignoredExact.insert(path.jsKey) }
    }
    var changedFolders = Set<[UInt16]>()
    var untrackedFolders: [String] = []
    for path in changes.keys {
      let folder = path.jsEnds(with: "/")
      if folder { untrackedFolders.append(path) }
      for dir in ancestors(folder ? path.jsSlice(0, -1) : path) { changedFolders.insert(dir.jsKey) }
    }
    return StatusIndex(
      changes: Dictionary(changes.map { ($0.key.jsKey, $0.value) }, uniquingKeysWith: { first, _ in first }),
      ignoredExact: ignoredExact, ignoredFolders: ignoredFolders, changedFolders: changedFolders,
      untrackedFolders: untrackedFolders, count: changes.count)
  }
}
