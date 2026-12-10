// Removes the hook folders the Electron app's own hook server left behind (port of src/main/hooks/hook-dir.ts
// `sweepStaleHookDirs`): `<profile>/hooks/<pid>`, the legacy `$TMPDIR/tr-hooks-*` and `/tmp/tr-<uid>-<8 hex>`. The
// native app serves no hooks itself (the pty daemon does, from a stable folder), so it creates none of these; the sweep
// clears what Electron runs leave in a profile the app takes over. A folder is stale when no server answers on its
// socket; live ones (a running Electron app) and fresh ones are kept. `createHookDir` / `socketFits` are not needed: the
// daemon picks its socket folder (WaviDaemon `hookDir(for:)`, DaemonLocation's 103-byte limit).
import Darwin
import Foundation
import WaviKit

public enum HookDirSweep {
  public struct Options: Sendable {
    /// The profile whose `hooks/` folder is swept (Electron's `userData`).
    public var profile: String
    /// The folder in use right now; never removed.
    public var keep: String?
    public var uid: uid_t
    /// Where legacy `tr-hooks-*` folders were created (`os.tmpdir()`).
    public var legacyRoot: String
    public var fallbackRoot: String
    /// Epoch ms.
    public var now: Double
    public var minAgeMs: Double
    /// Whether a live server answers on this socket.
    public var isLive: @Sendable (String) -> Bool

    public init(
      profile: String, keep: String? = nil, uid: uid_t = getuid(),
      legacyRoot: String = HookDirSweep.nodeTmpdir(ProcessInfo.processInfo.environment), fallbackRoot: String = "/tmp",
      now: Double = Date().timeIntervalSince1970 * 1000, minAgeMs: Double = StaleHookDirs.minSweepAgeMs,
      isLive: @escaping @Sendable (String) -> Bool = { HookLauncher.socketAnswers($0) }
    ) {
      self.profile = profile
      self.keep = keep
      self.uid = uid
      self.legacyRoot = legacyRoot
      self.fallbackRoot = fallbackRoot
      self.now = now
      self.minAgeMs = minAgeMs
      self.isLive = isLive
    }
  }

  /// Node's `os.tmpdir()` on macOS: TMPDIR, TMP or TEMP, without a trailing slash; else /tmp.
  public static func nodeTmpdir(_ environment: [String: String]) -> String {
    var path = ["TMPDIR", "TMP", "TEMP"].lazy.compactMap { environment[$0] }.first { !$0.isEmpty } ?? "/tmp"
    if path.utf8.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// The folders that may be ours, root by root, each root's names in byte order (as Node's `readdirSync` lists them).
  static func candidates(_ options: Options) -> [String] {
    let roots: [(StaleHookDirs.Root, String)] = [
      (.profile, NodePath.join(options.profile, "hooks")), (.legacy, options.legacyRoot),
      (.fallback, options.fallbackRoot),
    ]
    return roots.flatMap { root, dir -> [String] in
      let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
      return names.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        .filter { StaleHookDirs.accepts(root, name: $0, uid: options.uid) }
        .map { NodePath.join(dir, $0) }
    }
  }

  /// Removes the stale folders and returns them. Never throws; a folder that cannot be removed is logged and skipped.
  /// Blocking file work: run it off the main thread.
  @discardableResult
  public static func sweep(_ options: Options) -> [String] {
    var removed: [String] = []
    for dir in candidates(options) where dir != options.keep {
      var info = stat()
      // Only plain folders we own: never follow a symbolic link someone planted in /tmp.
      guard lstat(dir, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == options.uid else { continue }
      let mtimeMs = Double(info.st_mtimespec.tv_sec) * 1000 + Double(info.st_mtimespec.tv_nsec) / 1_000_000
      if options.now - mtimeMs < options.minAgeMs { continue }
      if options.isLive(NodePath.join(dir, StaleHookDirs.socketName)) { continue }
      do {
        try FileManager.default.removeItem(atPath: dir)
        removed.append(dir)
      } catch {
        print("[hooks] could not sweep", dir, error)
      }
    }
    return removed
  }
}
