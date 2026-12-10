// `scripts` of a folder's package.json, so `npm run check` counts as the typecheck + lint + test it runs (PRD F9 / F4
// “这一轮跑过哪些检查”). Port of src/main/hooks/package-scripts.ts: read-only, small and cached by mtime; a folder
// without one (or with a broken one) has none. `lookup` is the ScriptsLookup CheckCommands.checkRunsOf takes. The text's
// parsing and the limits are WaviKit's `PackageScripts` (replayed against Vectors/package-scripts.json).
import Darwin
import Foundation
import Synchronization
import WaviKit

public final class PackageScriptsReader: Sendable {
  private struct Entry {
    let file: String
    let mtime: Double
    let scripts: JSRecord<String>?
  }

  /// Oldest insertion first, as the TS Map keeps it: a re-read moves a file to the end, a hit does not.
  private let cache = Mutex<[Entry]>([])

  public init() {}

  /// The lookup to hand to `CheckCommands.checkRunsOf`.
  public var lookup: ScriptsLookup { { [self] dir in scripts(in: dir) } }

  /// The string-valued scripts of `<dir>/package.json`; nil for a relative folder, no regular file, one over 1 MB,
  /// unreadable or not JSON, or no `scripts` object.
  public func scripts(in dir: String) -> JSRecord<String>? {
    guard dir.utf16.first == 0x2F else { return nil }
    let file = NodePath.join(dir, "package.json")
    var info = stat()
    // stat follows symbolic links, as Node's statSync does.
    guard stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= Int64(PackageScripts.maxBytes)
    else {
      return nil
    }
    let mtime = Double(info.st_mtimespec.tv_sec) * 1000 + Double(info.st_mtimespec.tv_nsec) / 1_000_000
    let held = cache.withLock { list in list.first { $0.file.jsEquals(file) } }
    if let held, held.mtime == mtime { return held.scripts }
    let scripts = Self.parse(file)
    cache.withLock { list in
      list.removeAll { $0.file.jsEquals(file) }
      list.append(Entry(file: file, mtime: mtime, scripts: scripts))
      if list.count > PackageScripts.maxCached { list.removeFirst() }
    }
    return scripts
  }

  /// The file read as UTF-8, parsed by `PackageScripts.parse`.
  static func parse(_ file: String) -> JSRecord<String>? {
    FileManager.default.contents(atPath: file).flatMap { PackageScripts.parse(String(decoding: $0, as: UTF8.self)) }
  }
}
