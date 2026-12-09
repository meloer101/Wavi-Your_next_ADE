// The pty daemon (PRD §6.8, §6.21 N1), ported from src/pty-daemon/index.ts: it owns every PTY, so agents keep running
// when the app quits and a relaunch reattaches to them. One app connects at a time over a token-checked Unix socket
// (WaviKit's Wire.swift).
//
// Not here yet (N1 unit 2): the hook socket and its journal (`welcome.hooks` is null, so the app's agents report through
// titles only), pipe sessions (`welcome.pipes` is left out, so the app runs GUI sessions itself), the idle exit, disk
// snapshots of detached sessions, and `wake` (ignored, as by daemons built before PRD F24).
import CryptoKit
import Darwin
import Foundation
import WaviKit

private let helloTimeoutMs = 5_000
/// A logout can be cancelled (an app refuses to quit); a report older than this no longer counts (sigterm.ts).
private let systemShutdownWindowNs: UInt64 = 5 * 60 * 1_000_000_000

@MainActor
final class Daemon {
  private let dir: String
  private let socketPath: String
  private let token: Data
  private let buildId: String
  private let decoder = JSONDecoder()
  /// `TR_DAEMON_ATTACH_DELAY_MS` (inherited from the app): e2e makes `attached` replies late, like a daemon too busy.
  private let attachDelayMs: Int
  private var host: SessionHost!
  private var server: Int32 = -1
  private var serverSource: DispatchSourceRead?
  /// The listening socket's identity, so shutdown removes only our own file.
  private var socketIdentity: (dev: dev_t, ino: ino_t)?
  private var active: Client?
  private var shuttingDown = false
  private var systemShutdownAt: UInt64?
  private var signalSources: [DispatchSourceSignal] = []

  private final class Client {
    let connection: Connection
    /// Spoke a compatible protocol: may drive sessions. An older/newer app may only ask for `shutdown`.
    var compatible = false
    var greeted = false
    init(connection: Connection) { self.connection = connection }
  }

  init(dir: String, socketPath: String) throws {
    self.dir = dir
    self.socketPath = socketPath
    let tokenText = try String(
      contentsOfFile: (dir as NSString).appendingPathComponent(Wire.tokenFile), encoding: .utf8)
    token = Data(tokenText.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    buildId = Daemon.computeBuildId()
    attachDelayMs =
      Int(ProcessInfo.processInfo.environment["TR_DAEMON_ATTACH_DELAY_MS"] ?? "").flatMap { $0 > 0 ? $0 : nil } ?? 0
    host = SessionHost(emit: { [unowned self] event in emit(event) }, log: { log($0) })
  }

  /// The executable's hash, as the TS daemon hashes its script.
  private static func computeBuildId() -> String {
    guard let path = Bundle.main.executablePath, let data = FileManager.default.contents(atPath: path) else {
      return "unknown"
    }
    return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(12).description
  }

  // MARK: - Start

  func start() throws {
    installSignals()
    do {
      try listen()
    } catch let error as POSIXError where error.code == .EADDRINUSE {
      if probe(socketPath) {
        log("another daemon serves \(socketPath) - exiting")
        exit(0)
      }
      unlink(socketPath)
      try listen()
    }
    chmod(socketPath, 0o600)
    let record = try JSONEncoder().encode(DaemonRecord(pid: Int(getpid())))
    let recordPath = (dir as NSString).appendingPathComponent(Wire.recordFile)
    FileManager.default.createFile(atPath: recordPath, contents: record, attributes: [.posixPermissions: 0o600])
    log("listening on \(socketPath) build \(buildId)")
  }

  private func listen() throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socketPath.utf8)
    guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
      close(fd)
      throw POSIXError(.ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in path.enumerated() { raw[i] = byte }
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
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
    var info = stat()
    if stat(socketPath, &info) == 0 { socketIdentity = (info.st_dev, info.st_ino) }
    server = fd
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setEventHandler { [unowned self] in MainActor.assumeIsolated { acceptAll() } }
    source.resume()
    serverSource = source
  }

  /// Something already answers on the socket: another daemon of this profile is alive.
  private func probe(_ path: String) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in Array(path.utf8).prefix(raw.count - 1).enumerated() { raw[i] = byte }
    }
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    } == 0
  }

  private func installSignals() {
    // Detached from the app's terminal session: a hang-up or the app's process group being signalled is not for us.
    signal(SIGHUP, SIG_IGN)
    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    // Most SIGTERMs are not a logout (sigterm.ts): keep the sessions unless main reported one.
    term.setEventHandler { [unowned self] in
      MainActor.assumeIsolated {
        if systemShutdownInProgress() {
          shutdown("SIGTERM during logout or shutdown", killSessions: true)
        } else {
          log("SIGTERM outside a logout or shutdown: keeping \(host.liveCount) running sessions")
        }
      }
    }
    term.resume()
    signalSources.append(term)
  }

  private func systemShutdownInProgress() -> Bool {
    guard let at = systemShutdownAt else { return false }
    return DispatchTime.now().uptimeNanoseconds - at <= systemShutdownWindowNs
  }

  // MARK: - Clients

  private func acceptAll() {
    while true {
      let fd = accept(server, nil, nil)
      if fd < 0 { return }
      let client = Client(connection: Connection(fd: fd))
      let timer = DispatchWorkItem { [weak client] in
        MainActor.assumeIsolated { if let client, !client.greeted { client.connection.destroy() } }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(helloTimeoutMs), execute: timer)
      client.connection.onFrame = { [unowned self, unowned client] frame in receive(client, frame) }
      client.connection.onError = { message in log("dropping a connection: \(message)") }
      client.connection.onClose = { [unowned self] in
        timer.cancel()
        closed(client)
      }
      client.connection.start()
    }
  }

  private func receive(_ client: Client, _ frame: Data) {
    let message: ClientMessage?
    do {
      message = try decoder.decode(ClientMessage.self, from: frame)
    } catch {
      guard !isMalformedFrame(error) else {
        // Not a JSON object: as the TS LineReader, which drops a connection on a malformed frame.
        log("dropping a connection: malformed frame")
        client.connection.destroy()
        return
      }
      message = nil
    }
    if !client.greeted {
      guard case .hello(let given, let version) = message, tokenMatches(given) else {
        client.connection.end(try? Wire.frame(DaemonMessage.refused(reason: "bad hello")))
        return
      }
      client.greeted = true
      client.compatible = version == Wire.protocolVersion
      if client.compatible { adopt(client) }
      send(client, .welcome(welcome()))
      return
    }
    guard let message else {
      log("ignoring an invalid request \(requestType(frame))")
      return
    }
    handle(client, message)
  }

  private func welcome() -> DaemonWelcome {
    // spawnHelper is null: this daemon execs nothing of its own for a new terminal, so nothing can go missing that
    // would make the app retire it.
    DaemonWelcome(
      protocol: Wire.protocolVersion, pid: Int(getpid()), buildId: buildId, sessions: host.list(), hooks: nil,
      spawnHelper: .some(nil))
  }

  private func tokenMatches(_ given: String) -> Bool {
    let candidate = Data(given.utf8)
    guard candidate.count == token.count else { return false }
    var difference: UInt8 = 0
    for (a, b) in zip(candidate, token) { difference |= a ^ b }
    return difference == 0
  }

  /// A newly connected app takes over from any earlier one (e.g. one that hung while quitting).
  private func adopt(_ client: Client) {
    let previous = active
    active = client
    if let previous {
      host.detachAll()
      previous.connection.destroy()
    }
    log("app connected; sessions: \(host.list().count)")
  }

  private func closed(_ client: Client) {
    guard active === client else { return }
    active = nil
    host.detachAll()
    log("app disconnected; sessions keep running: \(host.liveCount)")
  }

  private func handle(_ client: Client, _ message: ClientMessage) {
    if case .shutdown(let killSessions) = message {
      shutdown("requested", killSessions: killSessions)
      return
    }
    guard client.compatible, active === client else { return }
    switch message {
    case .systemShutdown:
      systemShutdownAt = DispatchTime.now().uptimeNanoseconds
      log("the system is logging out, restarting or shutting down")
    case .wake, .hookReply:
      // No scheduled wake and no relayed hooks in this daemon yet (N1 unit 2): ignored, as by older daemons.
      break
    case .request(let request):
      if let id = request.id, id.isEmpty || id.utf16.count > 128 {
        log("ignoring an invalid request \(request.type)")
        return
      }
      host.handle(request)
    case .hello, .shutdown:
      break
    }
  }

  private func requestType(_ frame: Data) -> String {
    ((try? JSONSerialization.jsonObject(with: frame)) as? [String: Any])?["type"].map { "\($0)" } ?? "undefined"
  }

  // MARK: - Events

  private func emit(_ event: HostEvent) {
    var out = event
    // A reattaching app gets the hook events it missed with the screen: none are journaled here yet.
    if case .attached(var attached) = event {
      attached.hooks = []
      out = .attached(attached)
    }
    guard let client = active else { return }
    if attachDelayMs > 0, case .attached = out {
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(attachDelayMs)) { [self] in
        MainActor.assumeIsolated { send(client, .event(out)) }
      }
    } else {
      send(client, .event(out))
    }
  }

  private func send(_ client: Client, _ message: DaemonMessage) {
    guard !client.connection.closed else { return }
    do {
      client.connection.send(try Wire.frame(message))
    } catch {
      log("could not encode \(message): \(error)")
    }
  }

  // MARK: - Shutdown

  private func shutdown(_ reason: String, killSessions: Bool) {
    guard !shuttingDown else { return }
    shuttingDown = true
    log("shutting down: \(reason)\(killSessions ? " (ending sessions)" : "")")
    if killSessions { host.killAll() }
    unlink((dir as NSString).appendingPathComponent(Wire.recordFile))
    // Only our own socket: never remove a name another daemon may have published meanwhile.
    var info = stat()
    if let identity = socketIdentity, stat(socketPath, &info) == 0, info.st_dev == identity.dev,
      info.st_ino == identity.ino
    {
      unlink(socketPath)
    }
    serverSource?.cancel()
    if let client = active {
      client.connection.flushBlocking()
      client.connection.destroy()
    }
    exit(0)
  }
}

/// Whether decoding failed because the frame is no JSON object at all, rather than an object that is no message this
/// daemon knows (unknown type, missing or wrong fields: their errors name a key).
func isMalformedFrame(_ error: Error) -> Bool {
  switch error {
  case DecodingError.dataCorrupted(let context): context.codingPath.isEmpty
  case DecodingError.typeMismatch(_, let context): context.codingPath.isEmpty
  case DecodingError.valueNotFound(_, let context): context.codingPath.isEmpty
  default: false
  }
}

/// One line to stdout (the launcher sends it to daemon.log), as the TS daemon logs.
func log(_ message: String) {
  let line =
    "\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))) [ptyd] \(message)\n"
  FileHandle.standardOutput.write(Data(line.utf8))
}
