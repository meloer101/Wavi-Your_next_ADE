// One file watch per worktree folder, shared by the views that show it (src/main/worktree-files.ts `watch` /
// `unwatch`, counted per root): the Git graph's change list and the Files view refresh from the same events
// (WorktreeChange: listings that may have changed, `.git` touched, code touched). Events arrive on the main actor.
import Foundation
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class WorktreeWatches {
  /// Cancels its subscription when cancelled or released.
  @MainActor
  final class Token {
    fileprivate var cancel: (() -> Void)?
    func stop() {
      cancel?()
      cancel = nil
    }
    isolated deinit { stop() }
  }

  private struct Watch {
    var watcher: WorktreeFileWatcher
    var handlers: [ObjectIdentifier: (WorktreeChange) -> Void]
  }

  @ObservationIgnored private var watches: [String: Watch] = [:]

  /// Calls `handler` with each change under `root` until the token stops; nil when the folder cannot be watched.
  func subscribe(_ root: String, _ handler: @escaping @MainActor (WorktreeChange) -> Void) -> Token? {
    let token = Token()
    let key = ObjectIdentifier(token)
    if watches[root] == nil {
      let watcher: WorktreeFileWatcher
      do {
        watcher = try WorktreeFileWatcher(root: root, protectedFolders: ProtectedFolders.list) { change in
          Task { @MainActor [weak self] in self?.deliver(root, change) }
        }
      } catch {
        print("[watch] cannot watch \(root):", error)
        return nil
      }
      watches[root] = Watch(watcher: watcher, handlers: [:])
    }
    watches[root]?.handlers[key] = handler
    token.cancel = { [weak self] in self?.unsubscribe(root, key) }
    return token
  }

  private func deliver(_ root: String, _ change: WorktreeChange) {
    guard let handlers = watches[root]?.handlers.values else { return }
    for handler in handlers { handler(change) }
  }

  private func unsubscribe(_ root: String, _ key: ObjectIdentifier) {
    watches[root]?.handlers[key] = nil
    guard let watch = watches[root], watch.handlers.isEmpty else { return }
    watch.watcher.stop()
    watches[root] = nil
  }
}
