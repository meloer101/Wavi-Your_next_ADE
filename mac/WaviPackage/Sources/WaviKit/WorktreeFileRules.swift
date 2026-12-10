// The pure half of src/main/worktree-files.ts (PRD F17 文件, F22 v1.230 the phone's file chips; PRD §6.21): which
// relative paths are accepted, what is inside a root, how a watched change is classified, and the result types the
// file view's calls carry. WaviCore's WorktreeFileService does the file-system and git work;
// Tests/WaviKitTests/Vectors/worktree-files-main.json holds the TS outputs.

/// What a preview read found (`FilePreview` in the TS).
public enum FilePreview: Hashable, Sendable {
  case text(String)
  case binary
  case tooLarge
  case missing

  /// The TS `kind`.
  public var kind: String {
    switch self {
    case .text: "text"
    case .binary: "binary"
    case .tooLarge: "too-large"
    case .missing: "missing"
    }
  }
}

/// Files under the worktree changed on disk (the watcher, debounced).
public struct WorktreeChange: Hashable, Sendable {
  public var root: String
  /// Directories whose listing may have changed ('' = root).
  public var dirs: [String]
  /// Something under .git changed (commit, checkout, stage): only the status needs a refresh.
  public var git: Bool
  /// A file outside dependency and build-cache folders changed: only then can git's status or the file list differ.
  public var code: Bool

  public init(root: String, dirs: [String], git: Bool, code: Bool) {
    self.root = root
    self.dirs = dirs
    self.git = git
    self.code = code
  }
}

/// How one changed path affects the file view (`classifyChange`).
public struct ChangeClass: Hashable, Sendable {
  public var dir: String
  public var git: Bool
  public var code: Bool
}

/// What a printed path names before the file system is asked (the first half of `resolveFileLink`).
public enum LinkCandidate: Hashable, Sendable {
  /// Not a file link.
  case none
  /// This path relative to the root.
  case relative(String)
  /// An absolute path outside the root as given: its real path decides.
  case needsRealPath
}

extension WorktreeFiles {
  /// Longest path a call accepts (`MAX_PATH`).
  public static let maxPath = 4096
  /// The watcher's debounce.
  public static let watchDebounceMs = 250

  /// The relative path as a normalized POSIX path inside the root ('' = the root), or nil when it is not a plain
  /// relative path or climbs out of the root.
  public static func normalizeRelative(_ path: String) -> String? {
    if path.utf16.count > maxPath || path.utf16.contains(0) || path.jsStarts(with: "/") { return nil }
    let normalized = NodePath.normalize(path.isEmpty ? "." : path)
    if normalized == "." { return "" }
    if normalized == ".." || normalized.jsStarts(with: "../") { return nil }
    // `replace(/\/+$/, '')`.
    let units = Array(normalized.utf16)
    var end = units.count
    while end > 0 && units[end - 1] == 0x2F { end -= 1 }
    return JSText.string(units[..<end])
  }

  /// Whether `target` is `root` itself or inside it (both already resolved). git-worktrees.ts spells the same rule as
  /// `rel !== '..' && !rel.startsWith('../')`.
  public static func isInside(_ root: String, _ target: String) -> Bool {
    let rel = NodePath.relative(root, target)
    return rel.isEmpty || (!NodePath.isAbsolute(rel) && rel.jsSplit("/")[0] != "..")
  }

  /// Whether `path` is one of `guarded` (absolute folders a walk or a lookup stays out of) or inside one: the TS
  /// `isGuarded` over the list `protectedInside` gave, which the caller computes.
  public static func isGuarded(_ path: String, _ guarded: [String]) -> Bool {
    guarded.contains { isInside($0, path) }
  }

  /// Folders git ignores in practice wherever they are: installs and caches write thousands of files into them.
  static let generatedAnywhere: Set<String> = [
    "node_modules", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
  ]
  /// The same, but only at the top of the worktree, where the names are unambiguous (a `src/target/` is source).
  static let generatedAtRoot: Set<String> = [
    ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".cache", ".venv", ".gradle", "target",
  ]

  /// Inside a dependency or build-cache folder (WorktreeChange.code). Folder names compare in UTF-16 units.
  public static func inGeneratedFolder(_ path: String) -> Bool {
    let parts = path.jsSplit("/")
    func has(_ set: Set<String>, _ name: String) -> Bool { set.contains { $0.jsEquals(name) } }
    if parts.count > 1 && has(generatedAtRoot, parts[0]) { return true }
    return parts.dropLast().contains { has(generatedAnywhere, $0) }
  }

  /// Folders whose listing a change to `file` (relative to the watched root) affects, whether it is git's own
  /// bookkeeping, and whether it is code; nil for git internals that change nothing shown.
  public static func classifyChange(_ file: String) -> ChangeClass? {
    let path = file
    if path == ".git" || path.jsStarts(with: ".git/") {
      // index, HEAD and refs move on stage / commit / checkout; objects and logs never change what we show.
      let shown = [".git/index", ".git/HEAD", ".git/refs/"].contains { path.jsStarts(with: $0) }
      return shown ? ChangeClass(dir: "", git: true, code: false) : nil
    }
    let slash = path.jsLastIndex(of: 0x2F)
    return ChangeClass(dir: slash.map { path.jsSlice(0, $0) } ?? "", git: false, code: !inGeneratedFolder(path))
  }

  /// A recursive watch enters every folder below the root; a root with protected folders inside (`guarded`, the home
  /// directory's Desktop / Documents / Downloads) is watched for its own entries only.
  public static func watchesRecursively(guarded: [String]) -> Bool { guarded.isEmpty }

  /// A file's preview from its bytes (`readPreview` after the size check): binary when it looks binary, else UTF-8
  /// text with malformed bytes as U+FFFD.
  public static func preview(_ data: [UInt8]) -> FilePreview {
    looksBinary(data) ? .binary : .text(String(decoding: data, as: UTF8.self))
  }

  /// `ls-files -z` output as the filter's list: unique paths in order, at most `maxListedFiles`.
  public static func listedFiles(_ lsFilesZ: String) -> [String] {
    var seen = Set<[UInt16]>()
    var out: [String] = []
    for path in lsFilesZ.jsSplit("\0") where !path.isEmpty && seen.insert(path.jsKey).inserted {
      out.append(path)
      if out.count == maxListedFiles { break }
    }
    return out
  }

  /// The first half of `resolveFileLink`: what a path printed in a session's terminal names relative to the root
  /// (`root` as given, `realRoot` resolved). The file system then checks the candidate (`resolveInside`, a file).
  public static func linkCandidate(root: String, realRoot: String, path: String) -> LinkCandidate {
    if path.isEmpty || path.utf16.count > maxPath || path.utf16.contains(0) { return .none }
    func named(_ rel: String?) -> LinkCandidate { rel.map { $0.isEmpty ? .none : .relative($0) } ?? .none }
    if !NodePath.isAbsolute(path) { return named(normalizeRelative(path)) }
    var rel: String?
    // As printed when it is under the root as given or as resolved; otherwise (an alias of it) via the real path.
    for base in [root, realRoot] {
      let candidate = NodePath.relative(base, path)
      if !NodePath.isAbsolute(candidate) && rel == nil { rel = normalizeRelative(candidate) }
    }
    return rel == nil ? .needsRealPath : named(rel)
  }

  /// The path relative to `realRoot` of a real path inside it (the real-path branch of `resolveFileLink`), else nil.
  public static func relativeInside(realRoot: String, real: String) -> String? {
    isInside(realRoot, real) ? NodePath.relative(realRoot, real) : nil
  }

  /// The pure half of `readSessionFile`: the normalized relative path a phone chip's `path` names (relative to the
  /// session folder, or absolute and inside `root` or `realRoot`), or nil for `missing` (outside, climbing with `..`,
  /// or in one of `guarded`).
  public static func sessionFilePath(root: String, realRoot: String, path: String, guarded: [String]) -> String? {
    var rel = path
    if NodePath.isAbsolute(path) {
      let inside = [root, realRoot].map { NodePath.relative($0, path) }.first { r in
        !r.isEmpty && !NodePath.isAbsolute(r) && r.jsSplit("/")[0] != ".."
      }
      guard let inside else { return nil }
      rel = inside
    }
    guard let normalized = normalizeRelative(rel), !normalized.isEmpty, !rel.jsSplit("/").contains("..") else {
      return nil
    }
    if isGuarded(NodePath.join(realRoot, normalized), guarded) { return nil }
    return normalized
  }
}

extension WorktreeFiles {
  /// The folders under the home directory macOS asks about the first time a process reads inside them.
  public static let protectedFolderNames = ["Desktop", "Documents", "Downloads"]

  /// `protectedFolders`: the three folders under `home`, under its real path too when that differs (a symlinked home);
  /// `realHome` throws when the home directory is unreadable, and then the plain path still names them.
  public static func protectedFolders(home: String, realHome: (String) throws -> String) -> [String] {
    let real = (try? realHome(home)) ?? home
    var seen = Set<[UInt16]>()
    return [home, real].flatMap { base in protectedFolderNames.map { NodePath.join(base, $0) } }.filter {
      seen.insert($0.jsKey).inserted
    }
  }

  /// The protected folders (`folders`: the home directory's Desktop / Documents / Downloads, which the caller names)
  /// that lie strictly inside `root`: the ones a walk or a recursive watch of `root` would enter without being asked
  /// (protected-folders.ts `protectedInside`).
  public static func protectedInside(_ root: String, folders: [String]) -> [String] {
    folders.filter { !$0.jsEquals(root) && isInside(root, $0) }
  }
}
