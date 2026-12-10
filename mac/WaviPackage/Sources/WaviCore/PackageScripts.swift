// `scripts` of a folder's package.json, so `npm run check` counts as the typecheck + lint + test it runs (PRD F9 / F4
// “这一轮跑过哪些检查”). Port of src/main/hooks/package-scripts.ts: read-only, small and cached by mtime; a folder
// without one (or with a broken one) has none. `lookup` is the ScriptsLookup CheckCommands.checkRunsOf takes.
import Darwin
import Foundation
import Synchronization
import WaviKit

public final class PackageScriptsReader: Sendable {
  static let maxBytes = 1_000_000
  static let maxCached = 64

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
    let file = Self.join(dir, "package.json")
    var info = stat()
    // stat follows symbolic links, as Node's statSync does.
    guard stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= Int64(Self.maxBytes) else {
      return nil
    }
    let mtime = Double(info.st_mtimespec.tv_sec) * 1000 + Double(info.st_mtimespec.tv_nsec) / 1_000_000
    let held = cache.withLock { list in list.first { $0.file.utf16.elementsEqual(file.utf16) } }
    if let held, held.mtime == mtime { return held.scripts }
    let scripts = Self.parse(file)
    cache.withLock { list in
      list.removeAll { $0.file.utf16.elementsEqual(file.utf16) }
      list.append(Entry(file: file, mtime: mtime, scripts: scripts))
      if list.count > Self.maxCached { list.removeFirst() }
    }
    return scripts
  }

  /// Node's `path.join(dir, name)` for an absolute folder: `.` and empty segments dropped, `..` taken back.
  static func join(_ dir: String, _ name: String) -> String {
    var parts: [String] = []
    // NSString's split compares UTF-16 units: a `/` followed by a combining mark still separates, as in JavaScript.
    for part in (dir + "/" + name).components(separatedBy: "/") {
      if part.isEmpty || part == "." { continue }
      if part == ".." {
        _ = parts.popLast()
      } else {
        parts.append(part)
      }
    }
    return "/" + parts.joined(separator: "/")
  }

  /// `JSON.parse` of the file read as UTF-8; `Object.entries(scripts)` keeping the strings (an array's entries are its
  /// indexes, as in JavaScript).
  static func parse(_ file: String) -> JSRecord<String>? {
    guard let data = FileManager.default.contents(atPath: file),
      let parsed = OrderedJSON.parse(String(decoding: data, as: UTF8.self))
    else { return nil }
    guard case .object(let root) = parsed else { return nil }
    var out = JSRecord<String>()
    switch root["scripts"] {
    case .object(let scripts)?:
      for (key, value) in scripts.entries { if let body = value.string { out[key] = body } }
    case .array(let items)?:
      for (index, value) in items.enumerated() { if let body = value.string { out[String(index)] = body } }
    default:
      return nil
    }
    return out
  }
}
