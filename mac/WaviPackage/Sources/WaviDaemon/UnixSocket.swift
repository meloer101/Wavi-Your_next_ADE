// Listening on and probing a Unix stream socket: the daemon's own socket and its hook socket (Node's `net` does both for
// the TS daemon).
import Darwin
import Foundation

/// `path` as a sockaddr_un; nil when it does not fit (sun_path is 104 bytes with its NUL on macOS).
private func unixAddress(_ path: String) -> sockaddr_un? {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8)
  guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
  withUnsafeMutableBytes(of: &address.sun_path) { raw in
    for (i, byte) in bytes.enumerated() { raw[i] = byte }
  }
  address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
  return address
}

/// A listening, non-blocking socket at `path`. Throws EADDRINUSE when the name exists.
func listenUnix(_ path: String) throws -> Int32 {
  guard var address = unixAddress(path) else { throw POSIXError(.ENAMETOOLONG) }
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
  }
  guard bound == 0, Darwin.listen(fd, 64) == 0 else {
    let code = errno
    close(fd)
    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
  }
  _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
  _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
  return fd
}

/// Something accepts connections at `path`.
func probeUnix(_ path: String) -> Bool {
  guard var address = unixAddress(path) else { return false }
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  return withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  } == 0
}

/// The file's device and inode, so a close removes only the name it published itself.
func fileIdentity(_ path: String) -> (dev: dev_t, ino: ino_t)? {
  var info = stat()
  return stat(path, &info) == 0 ? (info.st_dev, info.st_ino) : nil
}

/// Removes `path` if it is still the file `identity` names.
func unlinkIfSame(_ path: String, _ identity: (dev: dev_t, ino: ino_t)?) {
  guard let identity, let now = fileIdentity(path), now.dev == identity.dev, now.ino == identity.ino else { return }
  unlink(path)
}
