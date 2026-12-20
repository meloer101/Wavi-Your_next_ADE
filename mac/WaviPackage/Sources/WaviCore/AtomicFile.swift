// File writes the way the TS main process does them: the text goes to `<path>.tmp`, then a rename puts it in place, so
// a crash never leaves a truncated file. Reads give `nil` for a missing file and throw for anything else.
import Foundation

public enum AtomicFile {
  /// `writeFileSync(tmp, text)` then `renameSync(tmp, path)`.
  static func write(_ text: String, to path: String) throws {
    let tmp = path + ".tmp"
    try Data(text.utf8).write(to: URL(fileURLWithPath: tmp))
    try rename(from: tmp, to: path)
  }

  /// A file only this user may read: the folder made 0700 first, the text written to a temp file of its own
  /// (`<path>.<pid>.<random>.tmp`, created O_EXCL with mode 0600, so two writes never share one), then renamed into
  /// place; a failed write leaves no temp file.
  public static func writePrivate(_ text: String, to path: String) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let tmp = "\(path).\(getpid()).\(RemoteCrypto.b64u(RemoteCrypto.random(9))).tmp"
    let fd = Darwin.open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do {
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      // The mode before the rename, so once the file is in place nothing more can fail (disk and memory never part).
      guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      try handle.write(contentsOf: Data(text.utf8))
      try handle.close()
      guard Darwin.rename(tmp, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    } catch {
      unlink(tmp)
      throw error
    }
  }

  static func rename(from: String, to: String) throws {
    guard Darwin.rename(from, to) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }

  /// `readFileSync(path, 'utf8')`: invalid UTF-8 reads as U+FFFD; nil when there is no such file.
  public static func read(_ path: String) throws -> String? {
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
