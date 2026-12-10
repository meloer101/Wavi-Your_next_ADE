// A folder's package.json `scripts`, so `npm run check` counts as the typecheck + lint + test it runs (PRD F9 / F4
// 「这一轮跑过哪些检查」). Port of src/main/hooks/package-scripts.ts `packageScriptsReader`: read-only, at most 1 MB, cached
// by modification time for 64 files (the oldest read leaves first; a hit does not refresh it); a folder without one,
// or with a broken one, has none. Safe from any thread.
import Darwin
import Foundation
import Synchronization
import WaviKit

public final class PackageScriptsReader: Sendable {
  private struct Held {
    var mtimeMs: Double
    var scripts: [String: String]?
  }

  private struct Cache {
    var order: [String] = []
    var held: [String: Held] = [:]
  }

  private let cache = Mutex(Cache())

  public init() {}

  /// The scripts of `<dir>/package.json`; nil for a relative `dir`, a missing, oversized or broken file.
  public func scripts(in dir: String) -> [String: String]? {
    guard NodePath.isAbsolute(dir) else { return nil }
    let file = NodePath.join(dir, "package.json")
    // `statSync`: follows a symbolic link.
    var info = stat()
    guard stat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) <= PackageScripts.maxBytes
    else { return nil }
    // Node's `mtimeMs`.
    let mtimeMs = Double(info.st_mtimespec.tv_sec) * 1000 + Double(info.st_mtimespec.tv_nsec) / 1_000_000
    if let held = cache.withLock({ $0.held[file] }), held.mtimeMs == mtimeMs { return held.scripts }
    let scripts = FileManager.default.contents(atPath: file).flatMap { data in
      PackageScripts.parse(String(decoding: data, as: UTF8.self))
    }
    cache.withLock { cache in
      cache.order.removeAll { $0 == file }
      cache.order.append(file)
      cache.held[file] = Held(mtimeMs: mtimeMs, scripts: scripts)
      if cache.order.count > PackageScripts.maxCached { cache.held[cache.order.removeFirst()] = nil }
    }
    return scripts
  }

  /// How many files are cached (tests).
  var cachedCount: Int { cache.withLock { $0.order.count } }
}
