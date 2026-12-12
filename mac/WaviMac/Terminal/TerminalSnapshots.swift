// The terminals' last screens on disk, `<profile>/terminal-snapshots/<id>.json` (src/main/terminal-snapshots.ts, PRD
// §6.8): the pty daemon writes them (when the app goes, when it exits, and while a session runs detached); a view that
// starts a session the daemon no longer holds paints its file first (after a reboot, or a daemon that died). Files of
// closed sessions are deleted, and files untouched for 30 days at launch.
import Foundation
import WaviCore
import WaviKit

@MainActor
enum TerminalSnapshots {
  static let dir = (AppProfile.dir as NSString).appendingPathComponent("terminal-snapshots")
  private static let files = TerminalSnapshotFiles(dir: dir)

  /// Sessions whose screen was painted from disk in this run.
  private static var painted: Set<String> = []

  /// The session's last screen, read now, once per run: a view made again later in the run (重新启动) shows its own
  /// process, not a screen from before the reboot. Nil without one.
  static func load(_ id: String) -> TerminalSnapshot? {
    guard painted.insert(id).inserted else { return nil }
    return TerminalSnapshotFiles.read(dir: dir, id)
  }

  /// A closed session's screen is not shown again.
  static func remove(_ id: String) {
    Task { try? await files.remove(id) }
  }

  /// Once per launch: files older than `TerminalSnapshot.maxAgeMs` go.
  static func prune() {
    Task { await files.pruneOlderThan(TerminalSnapshot.maxAgeMs) }
  }
}
