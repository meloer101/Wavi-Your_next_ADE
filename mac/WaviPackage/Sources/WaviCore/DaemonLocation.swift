// Where a profile's pty daemon lives (src/main/pty/daemon-client.ts `daemonLocation`, src/pty-daemon/wire.ts
// `socketPathFor`): `<dir>` holds the token, the pid record and the log; the socket is `<dir>/ptyd-v<N>.sock`, or a
// fixed-length folder under /tmp when that path is too long for a Unix socket.
import CryptoKit
import Foundation
import Security
import WaviKit

public struct DaemonLocation: Equatable, Sendable {
  /// 0700: token, `daemon.json`, `daemon.log`.
  public var dir: String
  public var socketPath: String

  public init(dir: String, socketPath: String) {
    self.dir = dir
    self.socketPath = socketPath
  }

  /// `<profile>/daemon` and its socket.
  public init(profile: String, uid: uid_t = getuid()) {
    let dir = (profile as NSString).appendingPathComponent("daemon")
    self.init(dir: dir, socketPath: Self.socketPath(dir: dir, uid: uid))
  }

  public static let logFile = "daemon.log"

  /// sockaddr_un.sun_path is 104 bytes including the NUL terminator on macOS.
  static let maxSocketPathBytes = 103

  public static func socketName(protocol version: Int = Wire.protocolVersion) -> String { "ptyd-v\(version).sock" }

  public static func socketPath(dir: String, uid: uid_t, protocol version: Int = Wire.protocolVersion) -> String {
    let preferred = (dir as NSString).appendingPathComponent(socketName(protocol: version))
    if preferred.utf8.count <= maxSocketPathBytes { return preferred }
    let hash = SHA256.hash(data: Data(dir.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12)
    return "/tmp/tr-\(uid)-ptyd-\(hash)/\(socketName(protocol: version))"
  }

  /// Creates `path` 0700, or refuses one that is not a plain directory owned by this user (never repaired, never
  /// followed).
  static func ensurePrivateDir(_ path: String) throws {
    try FileManager.default.createDirectory(
      atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
      throw DaemonError.notPrivate(path)
    }
    if info.st_mode & 0o077 != 0 { chmod(path, 0o700) }
  }

  /// The 64-hex-digit token the daemon checks in `hello`; written once, 0600.
  static func readOrCreateToken(dir: String) throws -> String {
    let path = (dir as NSString).appendingPathComponent(Wire.tokenFile)
    if let text = try? String(contentsOfFile: path, encoding: .utf8) {
      let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if token.count == 64, token.allSatisfy(\.isHexDigit), token == token.lowercased() { return token }
    }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      throw DaemonError.noRandom
    }
    let token = bytes.map { String(format: "%02x", $0) }.joined()
    let tmp = "\(path).\(getpid()).tmp"
    let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
    guard FileManager.default.createFile(atPath: tmp, contents: Data(token.utf8), attributes: owner)
    else { throw DaemonError.io("could not write \(tmp)") }
    guard rename(tmp, path) == 0 else { throw DaemonError.io("could not rename \(tmp): \(errno)") }
    return token
  }
}

public enum DaemonError: Error, Equatable, CustomStringConvertible {
  case notPrivate(String)
  case noRandom
  case io(String)
  /// Nobody is behind the socket (ENOENT / ECONNREFUSED): a daemon may be launched.
  case nobodyThere(Int32)
  /// The socket exists but could not be reached for a reason that proves nothing (timeout, EPERM).
  case unreachable(Int32)
  case refused(String)
  case handshake(String)
  case didNotStart(String)
  case closed

  public var description: String {
    switch self {
    case .notPrivate(let path): "\(path) is not a private directory of this user"
    case .noRandom: "no random bytes for the daemon token"
    case .io(let message): message
    case .nobodyThere(let code): "nobody serves the pty daemon socket (errno \(code))"
    case .unreachable(let code): "the pty daemon socket could not be reached (errno \(code))"
    case .refused(let reason): "the pty daemon refused us: \(reason)"
    case .handshake(let message): message
    case .didNotStart(let message): "the pty daemon did not come up: \(message)"
    case .closed: "the pty daemon connection is closed"
    }
  }
}
