// `<userData>/workspace.json`, as src/main/workspace-file-store.ts keeps it: sanitized on read and on every save,
// saves debounced (300 ms) and written atomically, an unreadable file or one from an unknown version copied to
// `workspace.json.bad-<ms>` before the next save can replace it.
import Foundation
import WaviKit

public actor WorkspaceFileStore {
  public static let saveDebounce: Duration = .milliseconds(300)

  public let path: String
  private let debounce: Duration
  private let now: @Sendable () -> Double
  private let log: @Sendable (String, (any Error)?) -> Void
  private var pending: WorkspaceFile?
  /// The last workspace loaded or accepted for saving.
  private var latest: WorkspaceFile?
  private var timer: Task<Void, Never>?

  public init(
    path: String, debounce: Duration = saveDebounce, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[workspace] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    self.path = path
    self.debounce = debounce
    self.now = now
    self.log = log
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
      return nil
    }
    let file = WorkspaceFile.sanitize(OrderedJSON.parse(text) ?? .null, now: now())
    // Unreadable or from an unknown version: keep a copy before the next save replaces it.
    if file == nil { backup() }
    latest = file
    return file
  }

  /// Validates `raw` (untrusted) and schedules a write; saves inside the window coalesce into one write of the latest.
  /// Payloads that are not a workspace are ignored.
  public func save(_ raw: OrderedJSON) {
    guard let file = WorkspaceFile.sanitize(raw, now: now()) else { return }
    latest = file
    pending = file
    guard timer == nil else { return }
    let debounce = self.debounce
    timer = Task { [weak self] in
      try? await Task.sleep(for: debounce)
      guard !Task.isCancelled else { return }
      await self?.timerFired()
    }
  }

  /// A workspace built in Swift goes through the same sanitizer as one from anywhere else.
  public func save(_ file: WorkspaceFile) { save(file.json) }

  private func timerFired() {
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
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(file.fileText, to: path)
    } catch {
      log("could not write workspace.json", error)
    }
  }

  private func backup() {
    let to = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
    do {
      try FileManager.default.copyItem(atPath: path, toPath: to)
    } catch {
      log("could not back up an unreadable workspace.json", error)
    }
  }
}
