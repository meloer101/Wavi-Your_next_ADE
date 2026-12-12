// One authenticated connection to the pty daemon (src/main/pty/daemon-client.ts `DaemonConnection`): `hello` with the
// profile's token, `welcome` with the sessions the daemon holds, then host requests out and host events in, as
// newline-delimited JSON (WaviKit's Wire.swift / Protocol.swift). Runs on the main queue. A frame this client cannot
// decode (a message type added after it was built) is skipped, not fatal.
import Darwin
import Foundation
import WaviKit

@MainActor
public final class DaemonConnection {
  public private(set) var welcome: DaemonWelcome?
  /// A host event; set before the handshake ends, so nothing sent right after `welcome` is missed.
  public var onEvent: ((HostEvent) -> Void)?
  /// The daemon went away without `close()` (it died or dropped us).
  public var onLost: (() -> Void)?
  /// A hook the daemon relays from an agent of an attached session (`HookRelay.handle`); the reply goes back once.
  /// Unset, every hook is answered 200 with an empty body, which lets the agent go on.
  public var onHook: ((RelayedHook, @escaping HookReply) -> Void)?

  private let fd: Int32
  private let readSource: DispatchSourceRead
  private let writeSource: DispatchSourceWrite
  private var reader = LineReader()
  /// One read buffer for the connection's life: reads run on the main queue one at a time.
  private let buffer = ReadBuffer()
  private let decoder = JSONDecoder()
  private var outgoing: [Data] = []
  private var writing = false
  private var closed = false
  private var closedByUs = false
  private var greeting: CheckedContinuation<DaemonWelcome, any Error>?
  private var closeWaiters: [CheckedContinuation<Void, Never>] = []

  static let helloTimeout: Duration = .seconds(2)

  /// Connects to `socketPath`. `DaemonError.nobodyThere` means a daemon may be launched in its place.
  public static func connect(to socketPath: String) throws -> DaemonConnection {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw DaemonError.unreachable(errno) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socketPath.utf8)
    guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
      Darwin.close(fd)
      throw DaemonError.unreachable(ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in path.enumerated() { raw[i] = byte }
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0 else {
      let code = errno
      Darwin.close(fd)
      throw code == ENOENT || code == ECONNREFUSED ? DaemonError.nobodyThere(code) : DaemonError.unreachable(code)
    }
    return DaemonConnection(fd: fd)
  }

  private init(fd: Int32) {
    self.fd = fd
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var on: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
    let pending = SourcePair { Darwin.close(fd) }
    readSource.setCancelHandler { pending.cancelled() }
    writeSource.setCancelHandler { pending.cancelled() }
    readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
    writeSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    readSource.resume()
  }

  /// Sends `hello` and waits for `welcome`; throws on `refused`, another protocol, a first frame that is neither, or
  /// silence.
  public func handshake(token: String) async throws -> DaemonWelcome {
    let timeout = Task { [weak self] in
      try await Task.sleep(for: Self.helloTimeout)
      self?.failHandshake(DaemonError.handshake("the pty daemon did not answer hello"))
    }
    defer { timeout.cancel() }
    return try await withCheckedThrowingContinuation { continuation in
      greeting = continuation
      send(.hello(token: token, protocol: Wire.protocolVersion))
    }
  }

  public func post(_ request: HostRequest) { send(.request(request)) }

  /// PRD F24: the daemon opens `app` (a bundle path) in the background at `at` (epoch ms) if no app is connected then;
  /// nil clears it (src/main/pty/index.ts `setDaemonWake`).
  public func wake(at: Double?, app: String?) { send(.wake(at: at, app: app)) }

  /// A logout, restart or shutdown is under way (src/main/pty/index.ts `notifySystemShutdown`): the daemon writes its
  /// screens now and ends its sessions on the SIGTERM that follows instead of keeping them.
  public func systemShutdown() { send(.systemShutdown) }

  /// Disconnects; the daemon keeps every session running, detached.
  public func close() {
    guard !closed else { return }
    closedByUs = true
    end()
  }

  /// Asks the daemon to exit (ending its sessions when `killSessions`) and waits until it hung up.
  public func shutdown(killSessions: Bool) async {
    guard !closed else { return }
    closedByUs = true
    send(.shutdown(killSessions: killSessions))
    await withCheckedContinuation { closeWaiters.append($0) }
  }

  // MARK: - Frames

  private func send(_ message: ClientMessage) {
    guard !closed, let data = try? Wire.frame(message) else { return }
    outgoing.append(data)
    flush()
  }

  private func readAvailable() {
    let n = Darwin.read(fd, buffer.bytes.baseAddress, buffer.bytes.count)
    if n > 0 {
      let frames: [Data]
      do {
        frames = try reader.push(UnsafeRawBufferPointer(rebasing: buffer.bytes[0..<n]))
      } catch {
        destroy()
        return
      }
      for frame in frames where !closed { receive(frame) }
    } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
      destroy()
    }
  }

  private func receive(_ frame: Data) {
    guard let message = try? decoder.decode(DaemonMessage.self, from: frame) else { return }
    if let greeting {
      switch message {
      case .welcome(let welcome) where welcome.protocol == Wire.protocolVersion:
        self.welcome = welcome
        self.greeting = nil
        greeting.resume(returning: welcome)
      case .welcome(let welcome):
        failHandshake(DaemonError.handshake("the pty daemon speaks protocol \(welcome.protocol)"))
      case .refused(let reason):
        failHandshake(DaemonError.refused(reason))
      default:
        failHandshake(DaemonError.handshake("unexpected first frame from the pty daemon"))
      }
      return
    }
    switch message {
    case .event(let event): onEvent?(event)
    case .hook(let rid, let sessionId, let event, let agent, let payload):
      guard let onHook else {
        send(.hookReply(rid: rid, status: 200, body: ""))
        return
      }
      let hook = RelayedHook(sessionId: sessionId, event: event, agent: agent, payload: payload)
      onHook(hook) { [weak self] status, body in self?.send(.hookReply(rid: rid, status: status, body: body)) }
    case .welcome, .refused: break
    }
  }

  private func failHandshake(_ error: any Error) {
    guard let greeting else { return }
    self.greeting = nil
    closedByUs = true
    destroy()
    greeting.resume(throwing: error)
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
    let wantsWrite = !outgoing.isEmpty
    if wantsWrite != writing {
      writing = wantsWrite
      if wantsWrite { writeSource.resume() } else { writeSource.suspend() }
    }
  }

  /// Sends what is queued, then hangs up.
  private func end() {
    flush()
    if !outgoing.isEmpty {
      // A short blocking write for the rest, at most 1 s a write as the daemon's flushBlocking: a stuck or suspended
      // daemon with a full socket buffer must not hang the app on quit (a timed-out write fails with EAGAIN, which ends
      // the flush).
      var timeout = timeval(tv_sec: 1, tv_usec: 0)
      _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
      flush()
    }
    destroy()
  }

  private func destroy() {
    guard !closed else { return }
    closed = true
    outgoing.removeAll()
    readSource.cancel()
    if !writing { writeSource.resume() }
    writeSource.cancel()
    for waiter in closeWaiters { waiter.resume() }
    closeWaiters.removeAll()
    if let greeting {
      self.greeting = nil
      greeting.resume(throwing: DaemonError.closed)
    }
    if !closedByUs { onLost?() }
    onEvent = nil
    onLost = nil
    onHook = nil
  }
}

/// The connection's one read buffer, freed with it.
private final class ReadBuffer {
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 1)
  deinit { bytes.deallocate() }
}

/// Closes the descriptor once both dispatch sources are cancelled (their cancel handlers run on the main queue).
private final class SourcePair: @unchecked Sendable {
  private var count = 0
  private let done: () -> Void
  init(_ done: @escaping () -> Void) { self.done = done }
  func cancelled() {
    count += 1
    if count == 2 { done() }
  }
}
