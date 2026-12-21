// `<userData>/workspace.json`, as src/main/workspace-file-store.ts keeps it: sanitized on read and on every save,
// saves debounced (300 ms) and written atomically, an unreadable file or one from an unknown version copied to
// `workspace.json.bad-<ms>` before the next save can replace it. From src/main/workspace-store.ts: what
// `isProjectRoot` / `projectRootOf` / `isWorkspaceDir` read (`projectRoots`, `projectRoot(of:)`, `workspaceDirs`) and
// the flush before quitting; its IPC, the extra folder sources (`addWorkspaceDirSource`: git's worktrees) and
// `workspaceQuitting` (each later save flushed at once) are the app's.
import Foundation
import WaviKit

public actor WorkspaceFileStore {
  public static let saveDebounce: Duration = .milliseconds(300)

  public let path: String
  private let debounce: Duration
  private let now: @Sendable () -> Double
  private let log: @Sendable (String, (any Error)?) -> Void
  /// Told the first failure of a run of failed writes, as SettingsStore does.
  private let onError: @Sendable (any Error) -> Void
  private var failing = false
  /// The file is there but could not be read (permissions, I/O): nothing is saved over it this run, since what the
  /// app holds then is an empty workspace, not the user's.
  private var readFailed = false
  private var pending: WorkspaceFile?
  /// The last workspace loaded or accepted for saving.
  private var latest: WorkspaceFile?
  private var timer: Task<Void, Never>?
  /// Which timer is current: a timer that already passed its cancellation check acts only if it is still this one.
  /// (Internal for tests.)
  private(set) var timerGeneration = 0

  public init(
    path: String, debounce: Duration = saveDebounce, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[workspace] \(message)", error.map { "\($0)" } ?? "")
    },
    onError: @escaping @Sendable (any Error) -> Void = { _ in }
  ) {
    self.path = path
    self.debounce = debounce
    self.now = now
    self.log = log
    self.onError = onError
  }

  /// The file read synchronously, sanitized as `load()` does, without touching any pending save or backing anything
  /// up: the daemon's read-only view (it never writes workspace.json).
  public nonisolated static func read(
    path: String, now: Double = WallClock.milliseconds()
  ) -> WorkspaceFile? {
    guard let text = try? AtomicFile.read(path), let raw = OrderedJSON.parse(text) else { return nil }
    return WorkspaceFile.sanitize(raw, now: now)
  }

  /// The stored workspace, or nil when there is none (first run) or it cannot be used. A save still waiting for the
  /// debounce is written first, so a load right after a change gets that change back.
  public func load() -> WorkspaceFile? {
    flush()
    let text: String
    do {
      guard let read = try AtomicFile.read(path) else { return nil }
      text = read
    } catch {
      log("could not read workspace.json; it is left as it is and not saved over until the next launch", error)
      readFailed = true
      return nil
    }
    readFailed = false
    let file = WorkspaceFile.sanitize(OrderedJSON.parse(text) ?? .null, now: now())
    // Unreadable or from an unknown version: keep a copy before the next save replaces it.
    if file == nil { backup() }
    latest = file
    return file
  }

  /// Validates `raw` (untrusted) and schedules a write; saves inside the window coalesce into one write of the latest.
  /// Payloads that are not a workspace are ignored.
  public func save(_ raw: OrderedJSON, migrateMain: Bool = true) {
    guard let file = WorkspaceFile.sanitize(raw, now: now(), migrateMain: migrateMain) else { return }
    latest = file
    pending = file
    guard timer == nil else { return }
    let debounce = self.debounce
    timerGeneration += 1
    let generation = timerGeneration
    timer = Task { [weak self] in
      try? await Task.sleep(for: debounce)
      guard !Task.isCancelled else { return }
      await self?.timerFired(generation)
    }
  }

  /// A workspace built in Swift goes through the same sanitizer as one from anywhere else, keeping the row order the
  /// app has now (a project's main checkout may have been dragged from the front, PRD v1.378).
  public func save(_ file: WorkspaceFile) { save(file.json, migrateMain: false) }

  /// Internal for tests: they fire a stale timer directly, since the timer task runs on this actor and the race
  /// cannot be timed from outside.
  func timerFired(_ generation: Int) {
    guard generation == timerGeneration else { return }
    timer = nil
    flush()
  }

  /// One project's root folder.
  public func projectRoot(of projectId: String) -> String? {
    latest?.projects.first { $0.id == projectId }?.rootPath
  }

  /// Root folders of the workspace's projects (git only acts on these).
  public func projectRoots() -> [String] { latest?.projects.map(\.rootPath) ?? [] }

  /// Every folder of the workspace: its projects' roots and the worktrees it lists.
  public func workspaceDirs() -> [String] {
    guard let latest else { return [] }
    return latest.projects.map(\.rootPath) + latest.worktrees.map(\.path)
  }

  /// Writes any pending data now (also on quit).
  public func flush() {
    timer?.cancel()
    timer = nil
    guard let file = pending else { return }
    pending = nil
    guard !readFailed else { return }
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(file.fileText, to: path)
      failing = false
    } catch {
      log("could not write workspace.json", error)
      if !failing { onError(error) }
      failing = true
    }
  }

  private func backup() {
    let to = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
    do {
      // copyFileSync replaces an existing target; copyItem would throw instead.
      if FileManager.default.fileExists(atPath: to) { try FileManager.default.removeItem(atPath: to) }
      try FileManager.default.copyItem(atPath: path, toPath: to)
    } catch {
      log("could not back up an unreadable workspace.json", error)
    }
  }
}
