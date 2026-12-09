// A Unix stream socket served on the main queue: frames in through a LineReader (or raw bytes, for the hook socket's
// HTTP), bytes out through a queue that waits for the peer when it reads slowly (Node's socket buffers the same way).
import Darwin
import Foundation
import WaviKit

@MainActor
final class Connection {
  private let fd: Int32
  private let readSource: DispatchSourceRead
  private let writeSource: DispatchSourceWrite
  private var reader = LineReader()
  private let buffer = ReadBuffer()
  private var outgoing: [Data] = []
  private var writing = false
  private var ending = false
  private(set) var closed = false

  /// One frame (a line, not parsed).
  var onFrame: ((Data) -> Void)?
  /// Set instead of `onFrame`: every read as it came, valid only during the call.
  var onBytes: ((UnsafeRawBufferPointer) -> Void)?
  /// The frame was too large; the connection is closed after this.
  var onError: ((String) -> Void)?
  var onClose: (() -> Void)?

  init(fd: Int32) {
    self.fd = fd
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var on: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
    let sources = CancelCount { close(fd) }
    readSource.setCancelHandler { sources.cancelled() }
    writeSource.setCancelHandler { sources.cancelled() }
    readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
    writeSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
  }

  func start() { readSource.resume() }

  func send(_ data: Data) {
    guard !closed, !ending else { return }
    outgoing.append(data)
    flush()
  }

  /// Sends what is queued, then closes (Node's `socket.end()`).
  func end(_ last: Data? = nil) {
    guard !closed else { return }
    if let last { outgoing.append(last) }
    ending = true
    flush()
  }

  /// Closes at once (Node's `socket.destroy()`).
  func destroy() {
    guard !closed else { return }
    closed = true
    outgoing.removeAll()
    readSource.cancel()
    if !writing { writeSource.resume() }
    writeSource.cancel()
    let onClose = self.onClose
    self.onClose = nil
    onFrame = nil
    onBytes = nil
    onClose?()
  }

  /// Writes what is queued without waiting for the main queue (the daemon is about to exit). A peer that reads nothing
  /// (an app the system suspended) would block it for good: each write gives up after `timeout`, and what is left is
  /// dropped.
  func flushBlocking(timeout: timeval = timeval(tv_sec: 1, tv_usec: 0)) {
    guard !closed else { return }
    var timeout = timeout
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
    flush()
    outgoing.removeAll()
  }

  private func readAvailable() {
    let n = buffer.read(from: fd)
    if n > 0, let onBytes {
      onBytes(UnsafeRawBufferPointer(buffer.prefix(n)))
    } else if n > 0 {
      let frames: [Data]
      do {
        frames = try reader.push(UnsafeRawBufferPointer(buffer.prefix(n)))
      } catch {
        onError?("frame too large")
        destroy()
        return
      }
      for frame in frames {
        guard !closed else { return }
        onFrame?(frame)
      }
    } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
      destroy()
    }
  }

  private func flush() {
    while let first = outgoing.first, !closed {
      let n = first.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
      if n < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN { break }
        destroy()
        return
      }
      if n == first.count { outgoing.removeFirst() } else { outgoing[0] = Data(first.dropFirst(n)) }
    }
    if closed { return }
    if outgoing.isEmpty && ending {
      destroy()
      return
    }
    let wantsWrite = !outgoing.isEmpty
    if wantsWrite != writing {
      writing = wantsWrite
      if wantsWrite { writeSource.resume() } else { writeSource.suspend() }
    }
  }
}

/// One read buffer for the life of a descriptor: reads run on the main queue one at a time, and what is read is decoded
/// or copied out before the next read.
final class ReadBuffer {
  private let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 64 * 1024)
  deinit { bytes.deallocate() }

  /// read(2) into the buffer: the byte count, 0 at end of file, -1 with errno set.
  func read(from fd: Int32) -> Int { Darwin.read(fd, bytes.baseAddress, bytes.count) }

  /// The first `count` bytes of the last read.
  func prefix(_ count: Int) -> UnsafeBufferPointer<UInt8> { UnsafeBufferPointer(rebasing: bytes[0..<count]) }
}

/// Runs `done` once two dispatch sources are cancelled (their cancel handlers run on the main queue).
final class CancelCount: @unchecked Sendable {
  private var count = 0
  private let done: () -> Void
  init(_ done: @escaping () -> Void) { self.done = done }
  func cancelled() {
    count += 1
    if count == 2 { done() }
  }
}
