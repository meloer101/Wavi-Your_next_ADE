// The file-system calls the git and file modules make, as Node's `fs.promises` makes them (PRD §6.21): realpath(3),
// stat / lstat, readdir with entry types in the order the system returns them, reads of a known size, links. A failure
// is a `FileSystemError` with Node's code (`ENOENT`, …), which the callers branch on as the TS does.
import Darwin
import Foundation

/// A failed file-system call: Node's `code`, `syscall` and `message` ("ENOENT: no such file or directory, realpath
/// '/x'").
public struct FileSystemError: Error, Hashable, Sendable, CustomStringConvertible {
  public var code: String
  public var errno: Int32
  public var syscall: String
  public var path: String

  public var message: String { "\(code): \(Self.text(errno)), \(syscall) '\(path)'" }
  public var description: String { message }

  init(errno: Int32, syscall: String, path: String) {
    self.code = Self.name(errno)
    self.errno = errno
    self.syscall = syscall
    self.path = path
  }

  /// libuv's names for the errors these calls give.
  static func name(_ errno: Int32) -> String {
    switch errno {
    case ENOENT: "ENOENT"
    case ENOTDIR: "ENOTDIR"
    case EISDIR: "EISDIR"
    case EACCES: "EACCES"
    case EPERM: "EPERM"
    case ELOOP: "ELOOP"
    case EEXIST: "EEXIST"
    case ENAMETOOLONG: "ENAMETOOLONG"
    case EIO: "EIO"
    case EMFILE: "EMFILE"
    case ENFILE: "ENFILE"
    case EINVAL: "EINVAL"
    case ENOTEMPTY: "ENOTEMPTY"
    case EBUSY: "EBUSY"
    case EROFS: "EROFS"
    default: "E\(errno)"
    }
  }

  /// libuv's texts (`uv_strerror`), lower case as Node prints them.
  static func text(_ errno: Int32) -> String {
    switch errno {
    case ENOENT: "no such file or directory"
    case ENOTDIR: "not a directory"
    case EISDIR: "illegal operation on a directory"
    case EACCES: "permission denied"
    case EPERM: "operation not permitted"
    case ELOOP: "too many symbolic links encountered"
    case EEXIST: "file already exists"
    default: String(cString: strerror(errno)).lowercased()
    }
  }
}

/// A directory entry's kind as `readdir` reports it (Node's Dirent).
public enum DirentKind: Sendable {
  case file, directory, symlink, other
}

public enum FileSystem {
  static func fail(_ syscall: String, _ path: String) -> FileSystemError {
    FileSystemError(errno: errno, syscall: syscall, path: path)
  }

  /// `fs.promises.realpath`.
  public static func realPath(_ path: String) throws -> String {
    guard let resolved = Darwin.realpath(path, nil) else { throw fail("realpath", path) }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  /// The real path, or the path itself when it cannot be resolved.
  public static func realOrSelf(_ path: String) -> String { (try? realPath(path)) ?? path }

  public static func stat(_ path: String) throws -> Darwin.stat {
    var info = Darwin.stat()
    guard statFile(path, &info) == 0 else { throw fail("stat", path) }
    return info
  }

  public static func lstat(_ path: String) throws -> Darwin.stat {
    var info = Darwin.stat()
    guard lstatFile(path, &info) == 0 else { throw fail("lstat", path) }
    return info
  }

  static func kind(_ info: Darwin.stat) -> DirentKind {
    switch info.st_mode & S_IFMT {
    case S_IFREG: .file
    case S_IFDIR: .directory
    case S_IFLNK: .symlink
    default: .other
    }
  }

  /// A directory (following links); false when it cannot be read.
  public static func isDirectory(_ path: String) -> Bool { (try? stat(path)).map { kind($0) == .directory } ?? false }

  /// A regular file (following links); false when it cannot be read.
  public static func isFile(_ path: String) -> Bool { (try? stat(path)).map { kind($0) == .file } ?? false }

  public static func isDirectory(_ info: Darwin.stat) -> Bool { kind(info) == .directory }
  public static func isFile(_ info: Darwin.stat) -> Bool { kind(info) == .file }
  public static func isSymlink(_ info: Darwin.stat) -> Bool { kind(info) == .symlink }

  /// `readdir(path, { withFileTypes: true })`: names in byte order (as Node lists them), `.` and `..` left out.
  public static func readDirectory(_ path: String) throws -> [(name: String, kind: DirentKind)] {
    guard let dir = opendir(path) else { throw fail("scandir", path) }
    defer { closedir(dir) }
    var entries: [(bytes: [UInt8], name: String, kind: DirentKind)] = []
    while let entry = readdir(dir) {
      let bytes = withUnsafeBytes(of: entry.pointee.d_name) { raw in [UInt8](raw.prefix(Int(entry.pointee.d_namlen))) }
      let name = String(decoding: bytes, as: UTF8.self)
      if name == "." || name == ".." { continue }
      let kind: DirentKind =
        switch Int32(entry.pointee.d_type) {
        case DT_REG: .file
        case DT_DIR: .directory
        case DT_LNK: .symlink
        case DT_UNKNOWN: (try? lstat(path + "/" + name)).map(Self.kind) ?? .other
        default: .other
        }
      entries.append((bytes, name, kind))
    }
    // libuv's scandir sorts by strcmp, so Node lists a directory in byte order of the names.
    return entries.sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }.map { ($0.name, $0.kind) }
  }

  /// The names in a directory.
  public static func names(_ path: String) throws -> [String] { try readDirectory(path).map(\.name) }

  /// Up to `size` bytes from the start of a file (`handle.read(buffer, 0, size, 0)`).
  public static func read(_ path: String, size: Int) throws -> [UInt8] {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { throw fail("open", path) }
    defer { close(fd) }
    var bytes = [UInt8](repeating: 0, count: size)
    var total = 0
    while total < size {
      let count = bytes.withUnsafeMutableBytes { Darwin.pread(fd, $0.baseAddress! + total, size - total, off_t(total)) }
      if count < 0 && errno == EINTR { continue }
      if count < 0 { throw fail("read", path) }
      if count == 0 { break }
      total += count
    }
    return Array(bytes.prefix(total))
  }

  /// `readFile(path, 'utf8')`.
  public static func readText(_ path: String) throws -> String {
    let info = try stat(path)
    if kind(info) == .directory { throw FileSystemError(errno: EISDIR, syscall: "read", path: path) }
    return String(decoding: try read(path, size: Int(info.st_size)), as: UTF8.self)
  }

  /// `readlink`: where a link points, as stored.
  public static func readLink(_ path: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let count = Darwin.readlink(path, &buffer, buffer.count - 1)
    guard count >= 0 else { throw fail("readlink", path) }
    return String(decoding: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  public static func unlink(_ path: String) throws {
    guard Darwin.unlink(path) == 0 else { throw fail("unlink", path) }
  }

  public static func symlink(_ target: String, _ path: String) throws {
    guard Darwin.symlink(target, path) == 0 else { throw fail("symlink", path) }
  }

  /// `access(path, X_OK)`.
  public static func isExecutable(_ path: String) -> Bool { access(path, X_OK) == 0 }
}

/// stat(2) and lstat(2) by name: inside `FileSystem`, `stat` is the struct and the method.
private func statFile(_ path: String, _ info: inout stat) -> Int32 { stat(path, &info) }
private func lstatFile(_ path: String, _ info: inout stat) -> Int32 { lstat(path, &info) }
