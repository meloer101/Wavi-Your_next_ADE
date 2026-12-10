// The two watchers of the right panel (PRD §6.21): the 文件 view's (worktree-files.ts `startWatch`: a worktree's files,
// 250 ms) and the Worktree view's (git-worktrees.ts `startWatch`: the repository's common dir, 500 ms). Node's
// `fs.watch` on macOS is FSEvents with file events (libuv), a non-recursive watch keeping only the root's own entries;
// so are these. Each change path is made relative to the watched folder and classified as the TS does; the first
// change of a quiet spell starts the debounce, and the callback gets what gathered meanwhile. The app keeps one per
// window and root and stops it with the window.
import CoreServices
import Foundation
import Synchronization
import WaviKit

/// A value shared between the event queue and the debounce timer.
final class Shared<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func with<R>(_ body: (inout Value) -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}

/// An FSEvents stream on one folder that hands each changed path, relative to it, to `onPath` on its own queue.
final class FileEventStream: @unchecked Sendable {
  private let root: String
  private let recursive: Bool
  private let onPath: (String) -> Void
  private let queue = DispatchQueue(label: "app.wavi.file-events")
  private var stream: FSEventStreamRef?

  init?(root: String, recursive: Bool, onPath: @escaping (String) -> Void) {
    self.root = root
    self.recursive = recursive
    self.onPath = onPath
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
      guard let info else { return }
      let me = Unmanaged<FileEventStream>.fromOpaque(info).takeUnretainedValue()
      let list = unsafeBitCast(paths, to: NSArray.self)
      for index in 0..<count { if let path = list[index] as? String { me.received(path) } }
    }
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
    guard
      let stream = FSEventStreamCreate(
        nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, flags)
    else { return nil }
    self.stream = stream
    FSEventStreamSetDispatchQueue(stream, queue)
    if !FSEventStreamStart(stream) {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
      return nil
    }
  }

  private func received(_ path: String) {
    let prefix = root.hasSuffix("/") ? root : root + "/"
    guard path.jsStarts(with: prefix) else { return }
    let relative = path.jsDropFirst(prefix.utf16.count)
    if relative.isEmpty { return }
    // A non-recursive watch reports the root's own entries only (libuv drops deeper paths).
    if !recursive && relative.jsIncludes("/") { return }
    onPath(relative)
  }

  /// Stops the stream; no callback runs after it returns.
  func stop() {
    queue.sync {
      guard let stream else { return }
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
    }
  }

  deinit { stop() }
}

/// Watches a worktree's files for the 文件 view: folders whose listing changed, git's index / HEAD / refs, and whether
/// anything outside dependency and build-cache folders changed, debounced 250 ms.
public final class WorktreeFileWatcher: Sendable {
  private struct Gathered {
    var dirs: [String] = []
    var git = false
    var code = false
    var pending = false
  }

  private let state = Shared(Gathered())
  private let stream = Shared<FileEventStream?>(nil)

  /// Starts watching `root` (as the caller names it; reported back in each change), resolved and recursive unless
  /// protected folders lie inside it. Throws when the root is not a directory or cannot be watched.
  public init(root: String, protectedFolders: [String], onChange: @escaping @Sendable (WorktreeChange) -> Void) throws {
    let realRoot = try WorktreeFileService.resolveRoot(root)
    let recursive = WorktreeFiles.watchesRecursively(
      guarded: WorktreeFiles.protectedInside(realRoot, folders: protectedFolders))
    let state = self.state
    let events = FileEventStream(root: realRoot, recursive: recursive) { path in
      guard let change = WorktreeFiles.classifyChange(path) else { return }
      let start = state.with { gathered -> Bool in
        if change.git {
          gathered.git = true
        } else if !gathered.dirs.contains(where: { $0.jsEquals(change.dir) }) {
          gathered.dirs.append(change.dir)
        }
        if change.code { gathered.code = true }
        if gathered.pending { return false }
        gathered.pending = true
        return true
      }
      guard start else { return }
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(WorktreeFiles.watchDebounceMs)) {
        let payload = state.with { gathered -> WorktreeChange in
          defer { gathered = Gathered() }
          return WorktreeChange(root: root, dirs: gathered.dirs, git: gathered.git, code: gathered.code)
        }
        onChange(payload)
      }
    }
    guard let events else { throw GitRequestError("could not watch \(realRoot)") }
    stream.with { $0 = events }
  }

  /// Stops watching; a debounced change already scheduled may still arrive.
  public func stop() { stream.with { $0?.stop() } }
}

/// Watches a repository's common dir for worktrees, branch refs and HEADs moving (`affectsWorktreeList`), debounced
/// 500 ms, for the Worktree view.
public final class WorktreeListWatcher: Sendable {
  private let pending = Shared(false)
  private let stream = Shared<FileEventStream?>(nil)

  /// Starts watching the common dir of the repository at `root` (a project root the caller accepted; reported back to
  /// `onChange`). Throws when it is no repository or cannot be watched.
  public init(root: String, runner: GitRunner, onChange: @escaping @Sendable (String) -> Void) async throws {
    let service = GitWorktreeService(runner: runner)
    let realRoot = try service.projectRoot(root)
    let commonDir = NodePath.resolve(
      [realRoot, (try await service.git(realRoot, ["rev-parse", "--git-common-dir"])).jsTrimmed])
    // FSEvents reports real paths.
    let watched = FileSystem.realOrSelf(commonDir)
    let pending = self.pending
    let events = FileEventStream(root: watched, recursive: true) { path in
      guard GitWorktrees.affectsWorktreeList(path) else { return }
      let start = pending.with { waiting -> Bool in
        if waiting { return false }
        waiting = true
        return true
      }
      guard start else { return }
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(GitWorktrees.watchDebounceMs)) {
        pending.with { $0 = false }
        onChange(root)
      }
    }
    guard let events else { throw GitRequestError("could not watch \(watched)") }
    stream.with { $0 = events }
  }

  public func stop() { stream.with { $0?.stop() } }
}
