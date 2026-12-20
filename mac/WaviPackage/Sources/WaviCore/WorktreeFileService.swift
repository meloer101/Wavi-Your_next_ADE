// The right panel's 文件 view and the phone's file chips (src/main/worktree-files.ts, PRD F17, F22 v1.230; PRD §6.21):
// directory listings, read-only previews, git status letters, changed-line marks and the file list for a session's
// worktree. Every relative path is checked to stay inside the root, symlinks included. git runs with the TS's
// arguments, no optional locks, a 10 s timeout and a 64 MiB stdout limit.
//
// The caller has already checked that `root` is one of the workspace's folders (`workspaceFolder` / `isWorkspaceDir`
// stay in the app) and names the protected folders (`protectedFolders()`: the home directory's Desktop, Documents and
// Downloads, also under its real path); opening entries with their default app stays in the app too.
import Foundation
import WaviKit

public struct WorktreeFileService: Sendable {
  public var runner: GitRunner

  public init(runner: GitRunner) { self.runner = runner }

  /// protected-folders.ts `protectedFolders()`: Desktop, Documents and Downloads under the home directory (`$HOME`,
  /// else the account's), also under its real path.
  public static func protectedFolders(
    environment: [String: String] = AppEnvironment.current()
  ) -> [String] {
    let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    return WorktreeFiles.protectedFolders(home: home, realHome: FileSystem.realPath)
  }

  /// git for the file view (worktree-files.ts `git`): stdout, or a `GitCommandError` with what git printed on stderr.
  public func git(_ cwd: String, _ args: [String]) async throws -> String {
    try await runner.gitText(
      cwd, args, message: { $0.stderr.jsTrimmed }, timeoutMs: GitWorktrees.gitTimeoutMs, env: noOptionalLocks,
      maxStdout: GitWorktrees.maxBuffer)
  }

  /// Absolute, existing directory, symlinks resolved; throws otherwise.
  public static func resolveRoot(_ root: String) throws -> String {
    if root.utf16.count > WorktreeFiles.maxPath || root.utf16.contains(0) || !NodePath.isAbsolute(root) {
      throw GitRequestError("invalid worktree root")
    }
    let real = try FileSystem.realPath(root)
    if !FileSystem.isDirectory(try FileSystem.stat(real)) { throw GitRequestError("worktree root is not a directory") }
    return real
  }

  /// Real absolute path of `path` under the root; throws when it does not exist or leaves the root (via `..` or a
  /// symlink).
  public static func resolveInside(_ realRoot: String, _ path: String) throws -> (rel: String, abs: String) {
    guard let rel = WorktreeFiles.normalizeRelative(path) else { throw GitRequestError("invalid path") }
    let abs = try FileSystem.realPath(NodePath.join(realRoot, rel))
    if !WorktreeFiles.isInside(realRoot, abs) { throw GitRequestError("path outside the worktree") }
    return (rel, abs)
  }

  /// Which of the paths printed in a session's terminal are files inside the worktree: each becomes its relative POSIX
  /// path, or nil. A root that contains protected folders never looks inside them.
  public func resolveFileLinks(_ root: String, paths: [String], protectedFolders: [String]) throws -> [String?] {
    if paths.count > WorktreeFiles.maxLinkPaths { throw GitRequestError("invalid paths") }
    let realRoot = try Self.resolveRoot(root)
    let guarded = WorktreeFiles.protectedInside(realRoot, folders: protectedFolders)
    return paths.map { Self.resolveFileLink(root, realRoot, $0, guarded) }
  }

  static func resolveFileLink(_ root: String, _ realRoot: String, _ path: String, _ guarded: [String]) -> String? {
    let rel: String?
    switch WorktreeFiles.linkCandidate(root: root, realRoot: realRoot, path: path) {
    case .none: return nil
    case .relative(let named): rel = named
    case .needsRealPath:
      guard let real = try? FileSystem.realPath(path) else { return nil }
      rel = WorktreeFiles.relativeInside(realRoot: realRoot, real: real)
    }
    guard let rel, !rel.isEmpty, !WorktreeFiles.isGuarded(NodePath.join(realRoot, rel), guarded),
      let inside = try? resolveInside(realRoot, rel)
    else { return nil }
    return FileSystem.isFile(inside.abs) ? rel : nil
  }

  /// One folder's entries (`.git` left out), folders first: a symlink counts as a folder only when it points at one
  /// inside the worktree. At most `maxDirEntries`.
  public func listDir(_ root: String, dir: String) throws -> [DirEntry] {
    let realRoot = try Self.resolveRoot(root)
    let abs = try Self.resolveInside(realRoot, dir).abs
    var entries: [DirEntry] = []
    for dirent in try FileSystem.readDirectory(abs) {
      if dirent.name == ".git" { continue }
      var isDir = dirent.kind == .directory
      if dirent.kind == .symlink {
        if let target = try? FileSystem.realPath(NodePath.join(abs, dirent.name)) {
          isDir = WorktreeFiles.isInside(realRoot, target) && FileSystem.isDirectory(target)
        } else {
          isDir = false
        }
      }
      entries.append(DirEntry(name: dirent.name, dir: isDir))
      if entries.count >= WorktreeFiles.maxDirEntries { break }
    }
    return entries.enumerated().sorted { a, b in
      let order = WorktreeFiles.compareEntries(a.element, b.element)
      return order < 0 || (order == 0 && a.offset < b.offset)
    }.map(\.element)
  }

  /// A folder of a session's folder as the phone browses it (… · 文件): `listDir` without the protected folders of a
  /// home-directory session, which `readSessionFile` refuses too.
  public func listSessionDir(_ root: String, dir: String, protectedFolders: [String]) throws -> [DirEntry] {
    let realRoot = try Self.resolveRoot(root)
    let guarded = WorktreeFiles.protectedInside(realRoot, folders: protectedFolders)
    // Where the folder really is: a link inside the session folder must not lead into a protected one.
    let base = dir.isEmpty ? realRoot : try Self.resolveInside(realRoot, dir).abs
    if WorktreeFiles.isGuarded(base, guarded) { return [] }
    return try listDir(root, dir: dir).filter { entry in
      let path = NodePath.join(base, entry.name)
      let real = (try? FileSystem.realPath(path)) ?? path
      return !WorktreeFiles.isGuarded(path, guarded) && !WorktreeFiles.isGuarded(real, guarded)
    }
  }

  /// The errors that mean "not a file the phone may read".
  static let unreadableCodes: Set<String> = ["ENOENT", "ENOTDIR", "EISDIR", "EACCES", "EPERM", "ELOOP"]
  static let unreadableMessages: Set<String> = ["path outside the worktree", "not a file"]

  /// The file a phone's chip names: `path` relative to the session folder or absolute and inside it. Outside, in a
  /// protected folder of a home-directory session, a folder, missing, no permission or a symlink leading out is
  /// `missing`; any other failure is thrown.
  public func readSessionFile(_ root: String, path: String, protectedFolders: [String]) throws -> FilePreview {
    let realRoot = try Self.resolveRoot(root)
    let guarded = WorktreeFiles.protectedInside(realRoot, folders: protectedFolders)
    guard let rel = WorktreeFiles.sessionFilePath(root: root, realRoot: realRoot, path: path, guarded: guarded) else {
      return .missing
    }
    do {
      return try readPreview(root, path: rel)
    } catch let error as FileSystemError where Self.unreadableCodes.contains(error.code) {
      return .missing
    } catch let error as GitRequestError where Self.unreadableMessages.contains(error.message) {
      return .missing
    }
  }

  /// A read-only preview of a file in the worktree: text, binary, too large, or missing.
  public func readPreview(_ root: String, path: String) throws -> FilePreview {
    let realRoot = try Self.resolveRoot(root)
    let abs: String
    do {
      abs = try Self.resolveInside(realRoot, path).abs
    } catch let error as FileSystemError where error.code == "ENOENT" {
      return .missing
    }
    let info = try FileSystem.stat(abs)
    if !FileSystem.isFile(info) { throw GitRequestError("not a file") }
    if Int(info.st_size) > WorktreeFiles.maxPreviewBytes { return .tooLarge }
    return WorktreeFiles.preview(try FileSystem.read(abs, size: Int(info.st_size)))
  }

  /// `git status` of the worktree as the tree shows it; nil when it is no repository.
  public func gitStatus(_ root: String) async throws -> GitStatusSnapshot? {
    let realRoot = try Self.resolveRoot(root)
    guard let prefix = try? await git(realRoot, ["rev-parse", "--show-prefix"]).jsTrimmed else { return nil }
    let out = try await git(
      realRoot, ["status", "--porcelain=v2", "-z", "--untracked-files=normal", "--ignored=traditional"])
    return WorktreeFiles.parseGitStatus(out, prefix: prefix)
  }

  /// Changed line ranges of one file against HEAD; none when git cannot tell (no repo, no commit yet).
  public func lineMarks(_ root: String, path: String) async throws -> [LineMarkRange] {
    let realRoot = try Self.resolveRoot(root)
    guard let rel = WorktreeFiles.normalizeRelative(path), !rel.isEmpty else { throw GitRequestError("invalid path") }
    guard let diff = try? await git(realRoot, ["diff", "--no-color", "--no-ext-diff", "-U0", "HEAD", "--", rel]) else {
      return []
    }
    return WorktreeFiles.parseLineMarks(diff)
  }

  /// Not a git checkout: walk the tree breadth first, skipping `.git`, `node_modules` and the protected folders inside
  /// `realRoot`, until `maxListedFiles`.
  public static func walkFiles(_ realRoot: String, protectedFolders: [String]) -> [String] {
    let guarded = WorktreeFiles.protectedInside(realRoot, folders: protectedFolders)
    var out: [String] = []
    var queue = [""]
    var next = 0
    while next < queue.count && out.count < WorktreeFiles.maxListedFiles {
      let dir = queue[next]
      next += 1
      guard let dirents = try? FileSystem.readDirectory(NodePath.join(realRoot, dir)) else { continue }
      for dirent in dirents {
        let rel = dir.isEmpty ? dirent.name : "\(dir)/\(dirent.name)"
        if dirent.kind == .directory {
          if dirent.name != ".git" && dirent.name != "node_modules"
            && !WorktreeFiles.isGuarded(NodePath.join(realRoot, rel), guarded)
          {
            queue.append(rel)
          }
        } else if dirent.kind == .file {
          out.append(rel)
        }
      }
    }
    return Array(out.prefix(WorktreeFiles.maxListedFiles))
  }

  /// Every file of the worktree for the filter: git's tracked and untracked-not-ignored files, else a walk.
  public func listFiles(_ root: String, protectedFolders: [String]) async throws -> [String] {
    let realRoot = try Self.resolveRoot(root)
    guard let out = try? await git(realRoot, ["ls-files", "--cached", "--others", "--exclude-standard", "-z"]) else {
      return Self.walkFiles(realRoot, protectedFolders: protectedFolders)
    }
    return WorktreeFiles.listedFiles(out)
  }
}
