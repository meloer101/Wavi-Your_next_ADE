// File writes the way the TS main process does them: the text goes to `<path>.tmp`, then a rename puts it in place, so
// a crash never leaves a truncated file. Reads give `nil` for a missing file and throw for anything else.
import Foundation

enum AtomicFile {
  /// `writeFileSync(tmp, text)` then `renameSync(tmp, path)`.
  static func write(_ text: String, to path: String) throws {
    let tmp = path + ".tmp"
    try Data(text.utf8).write(to: URL(fileURLWithPath: tmp))
    try rename(from: tmp, to: path)
  }

  static func rename(from: String, to: String) throws {
    guard Darwin.rename(from, to) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }

  /// `readFileSync(path, 'utf8')`: invalid UTF-8 reads as U+FFFD; nil when there is no such file.
  static func read(_ path: String) throws -> String? {
    do {
      return String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
  }

  static func makeParent(of path: String) throws {
    try FileManager.default.createDirectory(
      at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
  }
}

public enum WallClock {
  /// `Date.now()`: whole epoch milliseconds, what the files' timestamps and `.bad-<ms>` names use.
  public static func milliseconds() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }
}
