// Where `wavi` and the app talk (src/main/dispatch/requests.ts, PRD F21 接口): files, not a socket — Codex's default
// sandbox blocks unix sockets but may write to /private/tmp (§6.14 v1.104). One folder per session under a per-user,
// per-profile root (0700): `wavi` writes `req/<id>.json` (a temp file renamed into place), the app reads and deletes
// it, checks the session's token, and writes the answer to `res/<id>.json` (temp file + rename, 0600), which `wavi`
// reads and deletes. Byte-compatible with the TS app, so the same `wavi` script talks to either. An FSEvents stream
// on the root picks up a request at once; a sweep every second catches what it misses.
import CoreServices
import Foundation
import Synchronization
import WaviKit

/// One checked `wavi` request.
public struct WaviCall: Hashable, Sendable {
  public let sessionId: String
  public let command: WaviCommand
  /// Claude's cross-session inbox, from the calling agent's environment.
  public let inbox: ClaudeInbox?

  public init(sessionId: String, command: WaviCommand, inbox: ClaudeInbox? = nil) {
    self.sessionId = sessionId
    self.command = command
    self.inbox = inbox
  }
}

public final class WaviRequestServer: Sendable {
  public typealias Handler = @Sendable (WaviCall) async -> WaviResult

  public let root: String
  private let secret: String
  private let handle: Handler
  private let sweepInterval: Duration

  /// The stream is only started, stopped and released under the state's lock.
  private struct Stream: @unchecked Sendable {
    let ref: FSEventStreamRef
  }
  private struct State {
    var stream: Stream?
    var sweep: Task<Void, Never>?
    var scheduled = false
    var inFlight: Set<String> = []
  }
  private let state = Mutex(State())
  private let queue = DispatchQueue(label: "app.wavi.dispatch.requests")

  /// A request file's name: `<hex id>.json`, 8–32 hex digits.
  static func isRequestName(_ name: String) -> Bool {
    let units = Array(name.utf16)
    guard units.count >= 13, name.hasSuffix(".json") else { return false }
    let id = units.dropLast(5)
    return (8...32).contains(id.count) && id.allSatisfy(isLowerHex)
  }

  /// `[a-f0-9]`.
  static func isLowerHex(_ unit: UInt16) -> Bool {
    (0x30...0x39).contains(unit) || (0x61...0x66).contains(unit)
  }

  static let maxRequest = 128 * 1024

  public init(root: String, secret: String, sweepInterval: Duration = .seconds(1), handle: @escaping Handler) {
    self.root = root
    self.secret = secret
    self.sweepInterval = sweepInterval
    self.handle = handle
  }

  deinit { stop() }

  /// A session's folder name: its id, which never starts with a dot (so never `.` or `..`).
  static func folder(of sessionId: String) -> String? {
    Dispatch.isSessionIdText(sessionId) && !sessionId.hasPrefix(".") ? sessionId : nil
  }

  /// The session's folder (made if missing) and its token; nil for an id that cannot name one.
  public func ensureSession(_ sessionId: String) throws -> (dir: String, token: String)? {
    guard let folder = Self.folder(of: sessionId) else { return nil }
    let dir = root + "/" + folder
    for sub in ["", "/req", "/res"] {
      try FileManager.default.createDirectory(
        atPath: dir + sub, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    return (dir, Dispatch.waviToken(secret: secret, sessionId: sessionId))
  }

  public func start() throws {
    try FileManager.default.createDirectory(
      atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Made by an earlier run with a looser umask, or by someone else: keep it ours only.
    guard chmod(root, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
    let stream = makeStream().map(Stream.init)
    let interval = sweepInterval
    let sweep = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        self?.schedule()
      }
    }
    state.withLock {
      $0.stream = stream
      $0.sweep = sweep
    }
    schedule()
  }

  public func stop() {
    let (stream, sweep) = state.withLock { s in
      defer {
        s.stream = nil
        s.sweep = nil
      }
      return (s.stream, s.sweep)
    }
    sweep?.cancel()
    if let stream {
      FSEventStreamStop(stream.ref)
      FSEventStreamInvalidate(stream.ref)
      FSEventStreamRelease(stream.ref)
    }
  }

  private func makeStream() -> FSEventStreamRef? {
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
      guard let info else { return }
      Unmanaged<WaviRequestServer>.fromOpaque(info).takeUnretainedValue().schedule()
    }
    guard
      let stream = FSEventStreamCreate(
        nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.01,
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
    else { return nil }
    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      return nil
    }
    return stream
  }

  /// Coalesces a burst of events into one scan 10 ms later.
  private func schedule() {
    let first = state.withLock { s in
      defer { s.scheduled = true }
      return !s.scheduled
    }
    guard first else { return }
    queue.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak self] in
      guard let self else { return }
      self.state.withLock { $0.scheduled = false }
      self.scan()
    }
  }

  /// Takes every waiting request of every session.
  public func scan() {
    let fm = FileManager.default
    for folder in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where Self.folder(of: folder) != nil {
      let names = (try? fm.contentsOfDirectory(atPath: root + "/" + folder + "/req")) ?? []
      for name in names where Self.isRequestName(name) { take(sessionId: folder, name: name) }
    }
  }

  private func take(sessionId: String, name: String) {
    let key = sessionId + "/" + name
    let fresh = state.withLock { $0.inFlight.insert(key).inserted }
    guard fresh else { return }
    let dir = root + "/" + sessionId
    let file = dir + "/req/" + name
    // Gone: `wavi` gave up, or another scan took it.
    guard let data = FileManager.default.contents(atPath: file), unlink(file) == 0 else {
      state.withLock { _ = $0.inFlight.remove(key) }
      return
    }
    Task {
      defer { state.withLock { _ = $0.inFlight.remove(key) } }
      let raw = String(decoding: data, as: UTF8.self)
      let result: WaviResult? =
        raw.utf16.count > Self.maxRequest
        ? .fail(.invalidRequest, "The request is too large.") : await answer(sessionId: sessionId, raw: raw)
      // Not this session's token: no answer at all.
      guard let result else { return }
      let out = dir + "/res/" + name
      do {
        try Self.writePrivate(result.json.stringify(), to: out + ".tmp")
        try AtomicFile.rename(from: out + ".tmp", to: out)
      } catch {
        FileHandle.standardError.write(Data("[dispatch] could not answer a wavi request: \(error)\n".utf8))
      }
    }
  }

  private func answer(sessionId: String, raw: String) async -> WaviResult? {
    guard case .object(let body)? = OrderedJSON.parse(raw) else {
      // `JSON.parse` of an array or a primitive succeeds in TS; its token check then fails silently.
      return OrderedJSON.parse(raw) == nil ? .fail(.invalidRequest, "The request is not JSON.") : nil
    }
    let token = body["token"]?.string ?? ""
    guard Self.constantTimeEqual(token, Dispatch.waviToken(secret: secret, sessionId: sessionId)) else { return nil }
    switch Dispatch.parseWaviCommand(body["command"]) {
    case .error(let error):
      return .fail(.invalidRequest, error)
    case .ok(let command):
      return await handle(WaviCall(sessionId: sessionId, command: command, inbox: ClaudeInbox.parse(body["inbox"])))
    }
  }

  static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8)
    let y = Array(b.utf8)
    guard x.count == y.count else { return false }
    return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
  }

  /// A new file readable by this user only (`writeFile(path, text, { mode: 0o600 })`).
  static func writePrivate(_ text: String, to path: String) throws {
    let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    let bytes = Array(text.utf8)
    var written = 0
    while written < bytes.count {
      let n = bytes[written...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
      guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      written += n
    }
  }
}
