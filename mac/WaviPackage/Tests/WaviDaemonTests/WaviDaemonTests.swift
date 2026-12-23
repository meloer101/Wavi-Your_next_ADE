// The daemon executable over its real socket (spawn → output → snapshot, attach after detach, kill and exit, the hook
// socket and its journal, pipe sessions, the idle exit, wake, disk snapshots, SIGTERM), and its parts directly. The TS daemon is the behaviour standard (src/pty-host/session-host.ts, src/pty-daemon);
// src/main/pty/swift-daemon.test.ts compares the two snapshot for snapshot.
import Darwin
import Foundation
import Testing
import WaviKit

@testable import WaviDaemon

// MARK: - A client on the daemon's socket

final class Client {
  private let fd: Int32
  private var buffer = Data()

  init(path: String) throws {
    fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in Array(path.utf8).enumerated() { raw[i] = byte }
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }

  deinit { close(fd) }

  func send(_ message: ClientMessage) throws {
    let frame = try Wire.frame(message)
    _ = frame.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  }

  func request(_ request: HostRequest) throws { try send(.request(request)) }

  /// Bytes as they are, for frames no ClientMessage encodes.
  func sendRaw(_ data: Data) throws {
    _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  }

  /// The next message `match` accepts (earlier ones are dropped); nil after `timeout` seconds.
  func next(timeout: Double = 10, _ match: (DaemonMessage) -> Bool) throws -> DaemonMessage? {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      while let newline = buffer.firstIndex(of: 0x0A) {
        let line = buffer[buffer.startIndex..<newline]
        buffer.removeSubrange(buffer.startIndex...newline)
        let message = try JSONDecoder().decode(DaemonMessage.self, from: line)
        if match(message) { return message }
      }
      let left = deadline.timeIntervalSinceNow
      guard left > 0 else { return nil }
      var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      guard poll(&poller, 1, Int32(left * 1000)) > 0 else { return nil }
      var chunk = [UInt8](repeating: 0, count: 65536)
      let n = read(fd, &chunk, chunk.count)
      guard n > 0 else { return nil }
      buffer.append(contentsOf: chunk[0..<n])
    }
  }

  func event(timeout: Double = 10, _ match: (HostEvent) -> Bool) throws -> HostEvent? {
    let message = try next(timeout: timeout) { if case .event(let e) = $0 { match(e) } else { false } }
    if case .event(let event) = message { return event }
    return nil
  }
}

final class RunningDaemon {
  let process = Process()
  let dir: String
  let socketPath: String
  let token = String(repeating: "cd", count: 32)

  /// `setup` runs with `dir` before the daemon starts.
  init(environment: [String: String] = [:], setup: (String) throws -> Void = { _ in }) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "wavi-daemon-test-\(UUID().uuidString.prefix(8))")
    dir = root.appending(path: "daemon").path
    try FileManager.default.createDirectory(
      atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try token.write(toFile: dir + "/token", atomically: true, encoding: .utf8)
    socketPath = dir + "/ptyd-v1.sock"
    try setup(dir)
    let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
    process.executableURL = products.appending(path: "WaviDaemon")
    process.arguments = ["--dir", dir, "--socket", socketPath]
    process.standardOutput = FileHandle.nullDevice
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
    try process.run()
    for _ in 0..<200 where !FileManager.default.fileExists(atPath: socketPath) { usleep(25_000) }
  }

  /// The daemon's userData: the parent of `--dir`, where `terminal-snapshots` goes.
  var profile: String { (dir as NSString).deletingLastPathComponent }

  func connect() throws -> Client {
    let client = try Client(path: socketPath)
    try client.send(.hello(token: token, protocol: Wire.protocolVersion))
    return client
  }

  deinit {
    if process.isRunning { process.terminate() }
    kill(process.processIdentifier, SIGKILL)
    // A temp dir's hook socket may be too long for its own folder and go under /tmp instead.
    try? FileManager.default.removeItem(atPath: hookDir(for: dir, uid: getuid()))
    try? FileManager.default.removeItem(atPath: profile)
  }
}

final class Marker {}

func spawn(_ id: String, _ script: String, cols: Int = 40, rows: Int = 8) -> HostRequest {
  .spawn(
    HostSpawnRequest(
      id: id, cwd: "/tmp", command: "/bin/sh", args: ["-c", script], baseEnv: ["PATH": "/usr/bin:/bin"], cols: cols,
      rows: rows))
}

func welcome(_ client: Client) throws -> DaemonWelcome? {
  if case .welcome(let welcome) = try client.next({ if case .welcome = $0 { true } else { false } }) { return welcome }
  return nil
}

/// The `attached` reply to an attach, nil for `attach-miss`.
func attached(_ client: Client, _ id: String) throws -> HostAttached? {
  try client.request(.attach(id: id))
  let reply = try client.event {
    switch $0 {
    case .attached(let a): a.id == id
    case .attachMiss(let missed): missed == id
    default: false
    }
  }
  if case .attached(let a) = try #require(reply) { return a }
  return nil
}

// MARK: - Over the socket

@Test func refusesAWrongToken() throws {
  let daemon = try RunningDaemon()
  let client = try Client(path: daemon.socketPath)
  try client.send(.hello(token: "nope", protocol: 1))
  #expect(try client.next { _ in true } == .refused(reason: "bad hello"))
}

@Test func spawnOutputAndSnapshot() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  let hello = try #require(try welcome(client))
  #expect(hello.protocol == 1 && hello.pid == Int(daemon.process.processIdentifier) && hello.sessions.isEmpty)
  #expect(hello.hooks?.permissionRelayMs == 125_000 && hello.pipes == true)

  try client.request(spawn("a", #"printf '\033]0;title 标题\007hello \033[31m红\033[0m\n'; exec sleep 30"#))
  let spawned = try #require(try client.event { if case .spawned = $0 { true } else { false } })
  guard case .spawned("a", let pid) = spawned else {
    Issue.record("\(spawned)")
    return
  }
  var seq = 0
  var text = ""
  while !text.contains("红") {
    guard
      case .data(_, let data, let s) = try #require(try client.event({ if case .data = $0 { true } else { false } }))
    else { return }
    text += data
    seq = s
  }
  // `seq` counts UTF-16 units, as the app's JS strings do.
  #expect(seq == text.utf16.count)

  let snapshot = try #require(try attached(client, "a"))
  #expect(snapshot.pid == pid && snapshot.seq == seq && snapshot.exit == nil)
  #expect(snapshot.screen.cols == 40 && snapshot.screen.rows == 8)
  #expect(snapshot.screen.title == "title 标题")
  #expect(snapshot.screen.data.hasPrefix("hello \u{1b}[0m\u{1b}[38;5;1m红\u{1b}[0m"))
  #expect(snapshot.hooks == [])

  try client.request(.list)
  #expect(
    try client.event { if case .sessions = $0 { true } else { false } }
      == .sessions([HostSessionInfo(id: "a", pid: pid)]))
}

@Test func attachAfterDetachHasWhatWasPrintedMeanwhile() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(spawn("b", "echo first; read line; echo \"then $line\"; exec sleep 30"))
  _ = try client.event { if case .data(_, let d, _) = $0 { d.contains("first") } else { false } }
  try client.request(.detach(id: "b"))
  // Typed while detached; the reply is printed while no client watches the session.
  try client.request(.write(id: "b", data: "later\r"))
  #expect(try client.event(timeout: 1) { if case .data = $0 { true } else { false } } == nil)

  // A new client takes the session over and gets its screen.
  let next = try daemon.connect()
  #expect(try welcome(next)?.sessions.map(\.id) == ["b"])
  let snapshot = try #require(try attached(next, "b"))
  #expect(snapshot.screen.data.contains("first\r\nlater\r\nthen later"))
  #expect(snapshot.seq == "first\r\nlater\r\nthen later\r\n".utf16.count)
  // Live again: output continues after the snapshot's cut.
  try next.request(.write(id: "b", data: "\u{3}"))
  #expect(try next.event { if case .exit("b", _) = $0 { true } else { false } } != nil)
}

/// The first live chunk after `attached`.
private func firstData(_ client: Client, _ id: String) throws -> String? {
  if case .data(_, let data, _) = try client.event({ if case .data(id, _, _) = $0 { true } else { false } }) {
    return data
  }
  return nil
}

/// What a client's terminal ends up showing: the attach screen as the app writes it, then the live output.
private func replayed(_ attached: HostAttached, _ live: String) throws -> String {
  let terminal = try #require(GhosttyVtTerminal(cols: attached.screen.cols, rows: attached.screen.rows))
  let payload = attached.screen.data + attached.screen.modes + (attached.screen.cut ?? "") + live
  Array(payload.utf8).withUnsafeBytes { terminal.write($0) }
  return terminal.serialize(scrollback: 0)
}

@Test func anAttachInsideAnEscapeSequenceDoesNotShowItsRestAsText() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  // One read ends in the middle of a colour change; the client attaches before the rest comes.
  try client.request(spawn("cut", #"printf 'ok \033[3'; sleep 1.5; printf '1mRED\033[0m\n'; exec sleep 30"#))
  _ = try client.event { if case .data(_, let d, _) = $0 { d.contains("ok") } else { false } }
  try client.request(.detach(id: "cut"))
  let snapshot = try #require(try attached(client, "cut"))
  #expect(snapshot.screen.cut == "\u{1b}[3")
  let live = try #require(try firstData(client, "cut"))
  #expect(live.hasPrefix("1mRED"))
  let screen = try replayed(snapshot, live)
  // Red, and no `1m` among the visible text.
  #expect(screen.contains("\u{1b}[38;5;1mRED"))
  #expect(screen.replacing(/\x1b\[[0-9;?]*[A-Za-z]/, with: "").contains("ok RED"))
}

@Test func anAttachInsideATooLongSequenceDropsItsRest() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(
    spawn(
      "long",
      #"printf 'ok \033]9;%s' "$(head -c 5000 /dev/zero | tr '\0' x)"; sleep 1.5; printf 'yy\007after\n'; exec sleep 30"#
    ))
  _ = try client.event { if case .data(_, let d, _) = $0 { d.contains("ok") } else { false } }
  usleep(300_000)
  try client.request(.detach(id: "long"))
  let snapshot = try #require(try attached(client, "long"))
  #expect(snapshot.screen.cut == nil)
  let live = try #require(try firstData(client, "long"))
  #expect(live == "after\r\n")
  #expect(try !replayed(snapshot, live).contains("yy"))
}

@Test func killAndExit() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)

  try client.request(spawn("k", "exec sleep 30"))
  _ = try client.event { if case .spawned = $0 { true } else { false } }
  try client.request(.kill(id: "k"))
  // node-pty's kill is SIGHUP; the exit reports the signal with exit code 0.
  #expect(
    try client.event { if case .exit = $0 { true } else { false } }
      == .exit(id: "k", exit: HostExit(exitCode: 0, signal: 1)))

  try client.request(spawn("e", "exit 3"))
  #expect(
    try client.event { if case .exit = $0 { true } else { false } } == .exit(id: "e", exit: HostExit(exitCode: 3)))

  // A process that ends while detached is kept with its last screen until a client attaches once.
  try client.request(spawn("d", "echo bye; read x; exit 5"))
  _ = try client.event { if case .data(_, let d, _) = $0 { d.contains("bye") } else { false } }
  try client.request(.detach(id: "d"))
  try client.request(.write(id: "d", data: "\r"))
  usleep(600_000)
  try client.request(.list)
  let listed = try client.event { if case .sessions = $0 { true } else { false } }
  guard case .sessions(let sessions) = listed else {
    Issue.record("no sessions")
    return
  }
  #expect(sessions.first { $0.id == "d" }?.exit == HostExit(exitCode: 5))
  let last = try #require(try attached(client, "d"))
  #expect(last.exit == HostExit(exitCode: 5) && last.screen.data.hasPrefix("bye"))
  #expect(try attached(client, "d") == nil)

  try client.request(.attach(id: "nope"))
  #expect(try client.event { if case .attachMiss = $0 { true } else { false } } == .attachMiss(id: "nope"))

  try client.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
  #expect(daemon.process.terminationStatus == 0)
  #expect(!FileManager.default.fileExists(atPath: daemon.socketPath))
}

/// A kill sent right behind the spawn reaches the process: SIGHUP generated while the forked child still had the
/// daemon's dispositions (SIGHUP ignored) used to be discarded, and `exec sleep 30` lived on (killAndExit under load).
@Test func aKillRightAfterTheSpawnIsNotLost() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  var late: [String] = []
  for n in 0..<20 {
    let id = "r\(n)"
    try client.request(spawn(id, "exec sleep 30"))
    try client.request(.kill(id: id))
    let exit = try client.event(timeout: 5) { if case .exit(id, _) = $0 { true } else { false } }
    if exit == nil { late.append(id) }
  }
  #expect(late.isEmpty, "no exit within 5 s: \(late)")
  try client.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}

@Test func refusesATerminalSizeItCannotMake() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  for (id, cols, rows) in [("zero", 0, 8), ("negative", 40, -1), ("too wide", 70_000, 8)] {
    try client.request(spawn(id, "exit 0", cols: cols, rows: rows))
    let reply = try client.event { if case .spawnError(let failed, _) = $0 { failed == id } else { false } }
    #expect(reply != nil, "\(id)")
  }
  // The daemon is still there and starts a session of a real size.
  try client.request(spawn("ok", "exit 0"))
  #expect(try client.event { if case .spawned = $0 { true } else { false } } != nil)
}

@Test func shutdownDoesNotWaitForAClientThatStoppedReading() throws {
  let daemon = try RunningDaemon()
  let client = try daemon.connect()
  _ = try welcome(client)
  // Output the client never reads: the socket's buffer fills and the rest waits in the daemon.
  try client.request(spawn("flood", "while :; do echo 'output nobody reads'; done", cols: 160, rows: 48))
  usleep(1_000_000)
  try client.send(.shutdown(killSessions: true))
  let started = Date()
  while daemon.process.isRunning, Date().timeIntervalSince(started) < 10 { usleep(50_000) }
  #expect(!daemon.process.isRunning)
  #expect(Date().timeIntervalSince(started) < 5)
}

@Test func waitpidResults() {
  let pid: pid_t = 42
  #expect(waitOutcome(pid, errno: 0, pid: pid, exitSeen: true) == .exited)
  #expect(waitOutcome(-1, errno: EINTR, pid: pid, exitSeen: true) == .again)
  #expect(waitOutcome(-1, errno: ECHILD, pid: pid, exitSeen: true) == .gone)
  // The process source fired before waitpid shows the exit: look again, never give up on it.
  #expect(waitOutcome(0, errno: 0, pid: pid, exitSeen: true) == .later)
  // The first look, before any exit was reported: a running child.
  #expect(waitOutcome(0, errno: 0, pid: pid, exitSeen: false) == .running)
}

@Test func onlyFramesThatAreNoJSONObjectAreMalformed() {
  func error(_ text: String) -> Error? {
    do {
      _ = try JSONDecoder().decode(ClientMessage.self, from: Data(text.utf8))
      return nil
    } catch { return error }
  }
  for text in ["not json", "[1]", "\"hello\"", "null", "{\"type\":"] {
    #expect(error(text).map(isMalformedFrame) == true, "\(text)")
  }
  for text in ["{\"type\":\"nope\"}", "{\"type\":\"hello\"}", "{\"type\":\"spawn\",\"id\":\"a\"}", "{}"] {
    #expect(error(text).map(isMalformedFrame) == false, "\(text)")
  }
}

// MARK: - The mirror

@Test func aMirrorWithoutATerminalIsNoMirror() {
  #expect(HeadlessMirror(cols: 80, rows: 24, makeTerminal: { _, _ in nil }) == nil)
}

@Test func mirrorKeepsTwoThousandRowsOfHistory() throws {
  let mirror = try #require(HeadlessMirror(cols: 160, rows: 48))
  var text = ""
  for i in 1...7000 {
    text += "\u{1b}[3\(i % 8)mline \(i) 中文 \u{1b}[1m\(String(repeating: "x", count: i % 90))\u{1b}[0m\r\n"
  }
  mirror.write(text, utf16Count: text.utf16.count)
  let (seq, screen) = mirror.capture()
  #expect(seq == text.utf16.count)
  let lines = screen.data.components(separatedBy: "\r\n")
  // 7001 rows (the last one empty, under the cursor): 48 on the screen, the newest 2000 of the other 6953 kept, though
  // libghostty prunes whole pages (the margin in GhosttyVtTerminal.swift).
  #expect(lines.first?.contains("line \(7001 - 48 - mirrorScrollback + 1) ") == true)
  #expect(lines.count == mirrorScrollback + 48)
}

@Test func mirrorRestoresTheAlternateScreenAndModes() throws {
  let mirror = try #require(HeadlessMirror(cols: 40, rows: 6))
  let text =
    "history line\r\n\u{1b}[?1049h\u{1b}[2J\u{1b}[Htop bar\u{1b}[4;1Hprompt> "
    + "\u{1b}[?2004h\u{1b}[?1h\u{1b}=\u{1b}[?1004h\u{1b}[?1002h\u{1b}[?1006h\u{1b}[?25l\u{1b}]0;✳ Claude\u{7}"
  mirror.write(text, utf16Count: text.utf16.count)
  let (_, screen) = mirror.capture()
  #expect(screen.title == "✳ Claude")
  #expect(screen.data.hasPrefix("history line"))
  #expect(screen.data.contains("\u{1b}[?1049h\u{1b}[Htop bar"))
  #expect(screen.modes == "\u{1b}[?1h\u{1b}=\u{1b}[?2004h\u{1b}[?1004h\u{1b}[?1002h\u{1b}[?1006h\u{1b}[?25l")
}

@Test func modeSequencesAssumeSGRWhenTheEncodingIsUnknown() {
  #expect(modeSequences(MirrorModes()) == "")
  var modes = MirrorModes()
  modes.mouseTracking = .vt200
  #expect(modeSequences(modes) == "\u{1b}[?1000h\u{1b}[?1006h")
  modes.mouseEncoding = .standard
  #expect(modeSequences(modes) == "\u{1b}[?1000h")
}

@Test func hyperlinksAreLeftOutOfSnapshots() {
  let bytes = Array("a\u{1b}]8;;https://x\u{1b}\\link\u{1b}]8;;\u{7} b".utf8)
  #expect(bytes.withUnsafeBufferPointer { withoutHyperlinks($0) } == "alink b")
}

@Test func utf8SplitAcrossReadsIsDecodedWhole() {
  var stream = UTF8Stream()
  let bytes = Array("中🙂".utf8)
  func decode(_ range: Range<Int>) -> String { bytes[range].withUnsafeBufferPointer { stream.decode($0) } }
  #expect(decode(0..<2) == "")
  #expect(decode(2..<5) == "中")
  #expect(decode(5..<bytes.count) == "🙂")
  #expect(stream.finish() == "")
}

@Test @MainActor func outputRightAfterInputSkipsTheCoalescingInterval() async throws {
  var emitted: [String] = []
  let batcher = OutputBatcher { emitted.append($0) }
  batcher.append("a", utf16Count: 1)
  batcher.flush()
  // Sustained output: the next chunk waits for the interval.
  batcher.append("b", utf16Count: 1)
  #expect(batcher.timerDelayed)
  // Input reached the PTY: its echo goes out on the next turn of the main queue, with what was waiting.
  batcher.inputWritten()
  batcher.append("c", utf16Count: 1)
  #expect(!batcher.timerDelayed)
  for _ in 0..<100 where emitted.count < 2 { try await Task.sleep(for: .milliseconds(1)) }
  #expect(emitted == ["a", "bc"])
  // Once per input: more output in the same window waits for the interval again.
  batcher.append("d", utf16Count: 1)
  batcher.flush()
  batcher.append("e", utf16Count: 1)
  #expect(batcher.timerDelayed)
}

// MARK: - Live upgrade

/// A copy-free path inside an `.app/Contents/MacOS` directory pointing at the test build's daemon (the upgrade path
/// validation requires that layout; the executable itself is the real test binary).
func upgradePath(to executable: String) throws -> (root: String, path: String) {
  let root = FileManager.default.temporaryDirectory.appending(path: "wavi-upgrade-\(UUID().uuidString.prefix(8))")
  let dir = root.appending(path: "WaviTest.app/Contents/MacOS")
  try FileManager.default.createDirectory(atPath: dir.path, withIntermediateDirectories: true)
  let path = dir.appending(path: "WaviDaemon").path
  try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: executable)
  return (root.path, path)
}

func realDaemonExecutable() -> String {
  Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "WaviDaemon").path
}

/// Connects to a daemon that has just exec'd itself: retries the socket until a welcome comes back.
func reconnectAfterUpgrade(
  _ daemon: RunningDaemon, timeout: Double = 8
) throws -> (client: Client, welcome: DaemonWelcome) {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    do {
      let client = try Client(path: daemon.socketPath)
      try client.send(.hello(token: daemon.token, protocol: Wire.protocolVersion))
      if case .welcome(let welcome) = try client.next(timeout: 1.5, { if case .welcome = $0 { true } else { false } }) {
        return (client, welcome)
      }
    } catch {
      // Retry until the deadline; the socket briefly refuses connections while the daemon execve()s.
    }
    usleep(50_000)
  }
  throw POSIXError(.ETIMEDOUT)
}

private func openHookPost(
  _ hooks: HookEndpointInfo, event: String, session: String, agent: String = "claude", body: String = "{}"
) throws -> Int32 {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { throw POSIXError(.EIO) }
  var on: Int32 = 1
  _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { raw in
    for (i, byte) in Array(hooks.socketPath.utf8).enumerated() { raw[i] = byte }
  }
  let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard connected == 0 else {
    close(fd)
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  let bytes = Array(body.utf8)
  let head =
    "POST /hook/\(event)?session=\(session)&agent=\(agent) HTTP/1.1\r\nHost: tr\r\nX-TR-Token: \(hooks.token)\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\n\r\n"
  let all = Array(head.utf8) + bytes
  _ = all.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
  return fd
}

private func readHookStatus(_ fd: Int32, timeout: Double = 5) -> Int? {
  var received = Data()
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&poller, 1, 50) > 0 else { continue }
    var chunk = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &chunk, chunk.count)
    if n <= 0 { break }
    received.append(contentsOf: chunk[0..<n])
  }
  let text = String(decoding: received, as: UTF8.self)
  let line = text.split(separator: "\r\n").first ?? ""
  return Int(line.split(separator: " ").dropFirst().first ?? "")
}

private func pipeScript(_ id: String, _ script: String, home: String) -> HostRequest {
  .pipeSpawn(
    HostPipeSpawnRequest(
      id: id, cwd: "/tmp", agent: "claude", command: "/bin/sh", args: ["-c", script],
      baseEnv: ["PATH": "/usr/bin:/bin", "HOME": home, "SHELL": "/bin/sh"]))
}

private func waitForData(_ client: Client, id: String, containing text: String, timeout: Double = 8) throws -> Bool {
  try client.event(timeout: timeout) {
    if case .data(id, let data, _) = $0 { data.contains(text) } else { false }
  } != nil
}

@Test func liveUpgradeKeepsSessionsAndPid() throws {
  let daemon = try RunningDaemon()
  let link = try upgradePath(to: realDaemonExecutable())
  defer { try? FileManager.default.removeItem(atPath: link.root) }
  let client = try daemon.connect()
  let first = try #require(try welcome(client))
  #expect(first.features == ["upgrade"])
  let pid = daemon.process.processIdentifier
  #expect(first.pid == Int(pid))

  // A counter every 100 ms, a process that exits with code 7 after 2 s, and a GUI pipe session.
  try client.request(spawn("counter", #"i=0; while :; do i=$((i+1)); echo "tick$i"; sleep 0.1; done"#))
  guard case .spawned("counter", let counterPid) = try client.event({ if case .spawned = $0 { true } else { false } })
  else {
    Issue.record("counter did not spawn")
    return
  }
  #expect(try waitForData(client, id: "counter", containing: "tick"))

  try client.request(
    pipeScript("gui", "echo first; while IFS= read -r line; do echo \"got:$line\"; done", home: daemon.profile))
  guard case .pipeSpawned("gui", let pipePid) = try client.event({ if case .pipeSpawned = $0 { true } else { false } })
  else {
    Issue.record("pipe session did not spawn")
    return
  }
  #expect(try client.event { if case .pipeLine("gui", let line, _) = $0 { line == "first" } else { false } } != nil)

  try client.request(spawn("sleep", "sleep 2; exit 7"))
  _ = try client.event { if case .spawned("sleep", _) = $0 { true } else { false } }

  // Upgrade to the same build (the path is an .app/Contents/MacOS/WaviDaemon link to the test binary).
  try client.send(.upgrade(path: link.path))

  let (next, resumed) = try reconnectAfterUpgrade(daemon)
  #expect(resumed.pid == Int(pid))
  #expect(daemon.process.isRunning)
  #expect(!FileManager.default.fileExists(atPath: daemon.dir + "/" + liveUpgradeCheckpointFile))
  #expect(resumed.features == ["upgrade"])
  #expect(resumed.sessions.first { $0.id == "counter" }?.pid == counterPid)
  #expect(
    resumed.sessions.first { $0.id == "gui" }?.pid == pipePid && resumed.sessions.first { $0.id == "gui" }?.pipe == true
  )

  // The counter keeps running; its screen comes back from the checkpoint's output tail and output continues.
  let counterScreen = try #require(try attached(next, "counter"))
  #expect(counterScreen.pid == counterPid && counterScreen.exit == nil)
  #expect(counterScreen.screen.data.contains("tick"))
  #expect(try waitForData(next, id: "counter", containing: "tick"))

  // Input written after the upgrade reaches the session (the PTY echoes it back on the same master descriptor).
  try next.request(.write(id: "counter", data: "after-upgrade\r"))
  #expect(try waitForData(next, id: "counter", containing: "after-upgrade"))

  // The sleep session's exit code 7 is reported after the upgrade.
  try next.request(.attach(id: "sleep"))
  let sleepReply = try next.event(timeout: 8) {
    switch $0 {
    case .attached(let a): a.id == "sleep" && a.exit != nil
    case .exit("sleep", _): true
    case .attachMiss("sleep"): true
    default: false
    }
  }
  let sleepEvent = try #require(sleepReply)
  switch sleepEvent {
  case .attached(let a):
    #expect(a.exit?.exitCode == 7)
  case .exit(_, let exit):
    #expect(exit.exitCode == 7)
  default:
    Issue.record("sleep session vanished: \(sleepEvent)")
  }

  // The GUI pipe session survived with its process and kept lines; input and output still flow.
  try next.request(.pipeAttach(id: "gui"))
  let pipeAttached = try #require(
    try next.event { if case .pipeAttached(let a) = $0 { a.id == "gui" } else { false } })
  guard case .pipeAttached(let pipe) = pipeAttached else { return }
  #expect(pipe.pid == pipePid && pipe.lines.contains("first") && pipe.exit == nil)
  try next.request(.pipeWrite(id: "gui", line: "after"))
  #expect(
    try next.event { if case .pipeLine("gui", let line, _) = $0 { line == "got:after" } else { false } } != nil)

  // A session started after the resume sees no daemon descriptors (only stdio and the listing's own directory fd).
  try next.request(
    spawn(
      "fdleak",
      #"/usr/bin/python3 -c 'import os; print("FDS:" + " ".join(sorted(os.listdir("/dev/fd"))) + ":END")'"#))
  _ = try next.event { if case .spawned("fdleak", _) = $0 { true } else { false } }
  var fdText = ""
  let fdDeadline = Date().addingTimeInterval(8)
  while !fdText.contains(":END"), Date() < fdDeadline {
    if case .data("fdleak", let data, _) = try next.event(
      timeout: 2,
      {
        if case .data("fdleak", _, _) = $0 { true } else { false }
      })
    {
      fdText += data
    }
  }
  let start = try #require(fdText.range(of: "FDS:"))
  let end = try #require(fdText.range(of: ":END"))
  let body = fdText[start.upperBound..<end.lowerBound]
  let fds = body.matches(of: /[0-9]+/).compactMap { Int($0.output) }
  #expect(fds.contains(0) && fds.contains(1) && fds.contains(2))
  #expect(fds.allSatisfy { $0 <= 3 }, "leaked descriptors: \(fds)")

  // The hook socket came across the exec: a hook posted after the upgrade is relayed to the app.
  let hooks = try #require(resumed.hooks)
  #expect(hooks.token == first.hooks?.token && hooks.socketPath == first.hooks?.socketPath)
  let hookFD = try openHookPost(hooks, event: "Stop", session: "counter")
  defer { close(hookFD) }
  let hookMessage = try #require(try next.next { if case .hook = $0 { true } else { false } })
  guard case .hook(let rid, let sessionId, let event, _, _) = hookMessage else { return }
  #expect(sessionId == "counter" && event == "Stop")
  try next.send(.hookReply(rid: rid, status: 200, body: #"{"ok":true}"#))
  #expect(readHookStatus(hookFD) == 200)

  try next.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
  #expect(daemon.process.terminationStatus == 0)
}

@Test func liveUpgradeRefusesABadExecutableAndKeepsSessions() throws {
  let daemon = try RunningDaemon()
  let root = FileManager.default.temporaryDirectory.appending(path: "wavi-upgrade-bad-\(UUID().uuidString.prefix(8))")
  defer { try? FileManager.default.removeItem(atPath: root.path) }
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(spawn("keep", "echo ready; cat"))
  guard case .spawned("keep", let keepPid) = try client.event({ if case .spawned = $0 { true } else { false } })
  else {
    Issue.record("not spawned")
    return
  }
  #expect(try waitForData(client, id: "keep", containing: "ready"))
  let pid = daemon.process.processIdentifier

  // A file named WaviDaemon inside an app bundle that is not executable.
  let badDir = root.appending(path: "Bad.app/Contents/MacOS")
  try FileManager.default.createDirectory(atPath: badDir.path, withIntermediateDirectories: true)
  let badPath = badDir.appending(path: "WaviDaemon").path
  try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: badPath))
  try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: badPath)
  try client.send(.upgrade(path: badPath))
  guard case .refused(let badReason) = try client.next({ if case .refused = $0 { true } else { false } }) else {
    Issue.record("no refusal for a non-executable file")
    return
  }
  #expect(badReason.contains("not executable"))

  // An executable that exits 1 when asked to check the checkpoint.
  let bogusDir = root.appending(path: "Bogus.app/Contents/MacOS")
  try FileManager.default.createDirectory(atPath: bogusDir.path, withIntermediateDirectories: true)
  let bogusPath = bogusDir.appending(path: "WaviDaemon").path
  try Data("#!/bin/sh\necho bogus build >&2\nexit 1\n".utf8).write(to: URL(fileURLWithPath: bogusPath))
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bogusPath)
  try client.send(.upgrade(path: bogusPath))
  guard case .refused(let bogusReason) = try client.next({ if case .refused = $0 { true } else { false } }) else {
    Issue.record("no refusal for a bogus executable")
    return
  }
  #expect(bogusReason.contains("bogus build"))

  // A path outside an .app/Contents/MacOS directory.
  let bare = root.appending(path: "WaviDaemon").path
  try FileManager.default.copyItem(atPath: bogusPath, toPath: bare)
  try client.send(.upgrade(path: bare))
  guard case .refused(let pathReason) = try client.next({ if case .refused = $0 { true } else { false } }) else {
    Issue.record("no refusal for a path outside an app bundle")
    return
  }
  #expect(pathReason.contains(".app/Contents/MacOS"))

  // Same process, same connection, sessions untouched.
  #expect(daemon.process.processIdentifier == pid)
  try client.request(.list)
  let listed = try #require(try client.event { if case .sessions = $0 { true } else { false } })
  guard case .sessions(let sessions) = listed else { return }
  #expect(sessions.first { $0.id == "keep" }?.pid == keepPid)
  try client.request(.write(id: "keep", data: "still-here\r"))
  #expect(try waitForData(client, id: "keep", containing: "still-here"))
  #expect(!FileManager.default.fileExists(atPath: daemon.dir + "/" + liveUpgradeCheckpointFile))

  try client.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}

@Test func oldWelcomeWithoutFeaturesDecodesAsNoFeatures() throws {
  let old =
    #"{"type":"welcome","protocol":1,"pid":42,"buildId":"b","sessions":[],"hooks":null,"pipes":true,"spawnHelper":null,"kind":"swift"}"#
  let message = try JSONDecoder().decode(DaemonMessage.self, from: Data(old.utf8))
  guard case .welcome(let welcome) = message else {
    Issue.record("not a welcome")
    return
  }
  #expect(welcome.features == [])
  // A welcome with no features stays in the old shape (no `features` key).
  let encoded = try Wire.frame(DaemonMessage.welcome(welcome))
  let object = try #require(try JSONSerialization.jsonObject(with: encoded.dropLast()) as? [String: Any])
  #expect(object["features"] == nil)
}

@Test func liveUpgradeDeliversQueuedInput() throws {
  let daemon = try RunningDaemon()
  let link = try upgradePath(to: realDaemonExecutable())
  defer { try? FileManager.default.removeItem(atPath: link.root) }
  let client = try daemon.connect()
  _ = try welcome(client)

  // A PTY child that sleeps while 16 KB of complete lines pile up in the terminal's input queue (which fills at
  // ~1 KB), so most of the daemon's outgoing buffer is still queued when the upgrade starts.
  try client.request(spawn("ptyInput", "echo ready; sleep 1.5; cat"))
  guard case .spawned("ptyInput", _) = try client.event({ if case .spawned = $0 { true } else { false } })
  else {
    Issue.record("pty input session did not spawn")
    return
  }
  #expect(try waitForData(client, id: "ptyInput", containing: "ready"))

  // A GUI pipe child that sleeps while a 100 KB stdin line exceeds the 64 KB pipe buffer, so part of it stays in
  // the daemon's outgoing queue too.
  try client.request(
    pipeScript(
      "pipeInput", "sleep 1.5; while IFS= read -r line; do echo \"got:$line\"; done", home: daemon.profile))
  guard case .pipeSpawned("pipeInput", _) = try client.event({ if case .pipeSpawned = $0 { true } else { false } })
  else {
    Issue.record("pipe input session did not spawn")
    return
  }

  let lines = String(repeating: String(repeating: "x", count: 80) + "\n", count: 200)
  try client.request(.write(id: "ptyInput", data: lines + "PTY-INPUT-END\n"))
  let pipeLine = String(repeating: "p", count: 100_000) + "PIPE-INPUT-END"
  try client.request(.pipeWrite(id: "pipeInput", line: pipeLine))
  try client.send(.upgrade(path: link.path))

  let (next, resumed) = try reconnectAfterUpgrade(daemon)
  #expect(resumed.sessions.contains { $0.id == "ptyInput" })
  #expect(resumed.sessions.contains { $0.id == "pipeInput" })
  // On a slow machine either child has answered before the attach: its text is then in what the attach returns.
  let pty = try #require(try attached(next, "ptyInput"))
  if !pty.screen.data.contains("PTY-INPUT-END") {
    #expect(try waitForData(next, id: "ptyInput", containing: "PTY-INPUT-END", timeout: 10))
  }

  try next.request(.pipeAttach(id: "pipeInput"))
  guard case .pipeAttached(let attachedPipe) = try next.event({ if case .pipeAttached = $0 { true } else { false } })
  else {
    Issue.record("pipe input session did not attach")
    return
  }
  #expect(attachedPipe.pid > 0)
  var gotPipeMarker = attachedPipe.lines.contains { $0.contains("PIPE-INPUT-END") }
  let deadline = Date().addingTimeInterval(10)
  while !gotPipeMarker, Date() < deadline {
    if case .pipeLine("pipeInput", let line, _) = try next.event(
      timeout: 2,
      {
        if case .pipeLine("pipeInput", _, _) = $0 { true } else { false }
      })
    {
      gotPipeMarker = line.contains("PIPE-INPUT-END")
    }
  }
  #expect(gotPipeMarker)

  try next.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}

@Test func liveUpgradeRestoresOtherSessionsWhenOneFdIsBogus() throws {
  let daemon = try RunningDaemon()
  let real = realDaemonExecutable()
  let root = FileManager.default.temporaryDirectory.appending(path: "wavi-upgrade-wrap-\(UUID().uuidString.prefix(8))")
  defer { try? FileManager.default.removeItem(atPath: root.path) }
  let binDir = root.appending(path: "Wrap.app/Contents/MacOS")
  try FileManager.default.createDirectory(atPath: binDir.path, withIntermediateDirectories: true)
  let wrapper = binDir.appending(path: "WaviDaemon").path
  let quotedReal = "'" + real.replacingOccurrences(of: "'", with: "'\\''") + "'"
  let script = """
    #!/bin/sh
    REAL=\(quotedReal)
    if [ "$1" = "--check-checkpoint" ]; then
      /usr/bin/env python3 - "$2" <<'PY'
    import json, sys
    path = sys.argv[1]
    with open(path) as f:
      data = json.load(f)
    for t in data.get("terminals", []):
      if t.get("exit") is None and int(t.get("fd", -1)) >= 0:
        t["fd"] = 98765
        break
    with open(path, "w") as f:
      json.dump(data, f)
    PY
      exec "$REAL" "$@"
    fi
    exec "$REAL" "$@"
    """
  try Data(script.utf8).write(to: URL(fileURLWithPath: wrapper))
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)

  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(spawn("bad", "exec sleep 5"))
  guard case .spawned("bad", let badPid) = try client.event({ if case .spawned = $0 { true } else { false } })
  else {
    Issue.record("bad session did not spawn")
    return
  }
  try client.request(spawn("good", #"i=0; while :; do i=$((i+1)); echo "good$i"; sleep 0.1; done"#))
  guard case .spawned("good", let goodPid) = try client.event({ if case .spawned = $0 { true } else { false } })
  else {
    Issue.record("good session did not spawn")
    return
  }
  #expect(try waitForData(client, id: "good", containing: "good"))
  let pid = daemon.process.processIdentifier
  try client.send(.upgrade(path: wrapper))

  let (next, resumed) = try reconnectAfterUpgrade(daemon)
  #expect(resumed.pid == Int(pid))
  #expect(resumed.sessions.contains { $0.id == "good" && $0.pid == goodPid })
  #expect(!resumed.sessions.contains { $0.id == "bad" })
  let snapshot = try #require(try attached(next, "good"))
  #expect(snapshot.screen.data.contains("good"))
  #expect(try waitForData(next, id: "good", containing: "good"))

  kill(pid_t(badPid), SIGKILL)
  try next.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}

/// Two upgrades in a row keep a terminal's history and the modes it set long before (its last output is far longer than
/// what any tail would hold), and a GUI process that ended while a child of its own still held its output keeps its
/// exit code.
@Test func liveUpgradesKeepScreenModesAndAReapedExitCode() throws {
  let daemon = try RunningDaemon()
  let link = try upgradePath(to: realDaemonExecutable())
  defer { try? FileManager.default.removeItem(atPath: link.root) }
  let client = try daemon.connect()
  _ = try welcome(client)
  try client.request(
    spawn(
      "modes",
      #"printf '\033[?2004h\033]2;kept title\007'; /usr/bin/seq -f 'line%g-padding-padding-padding-padding' 1 9000; echo DONE; exec sleep 60"#
    ))
  _ = try client.event { if case .spawned("modes", _) = $0 { true } else { false } }
  #expect(try waitForData(client, id: "modes", containing: "DONE"))
  try client.request(pipeScript("ended", "echo up; sleep 6 & exit 3", home: daemon.profile))
  #expect(try client.event { if case .pipeLine("ended", "up", _) = $0 { true } else { false } } != nil)
  usleep(500_000)

  var current = client
  for _ in 0..<2 {
    try current.send(.upgrade(path: link.path))
    current = try reconnectAfterUpgrade(daemon).client
    let screen = try #require(try attached(current, "modes")).screen
    #expect(screen.modes.contains("\u{1b}[?2004h"))
    #expect(screen.title == "kept title")
    #expect(screen.data.contains("line8000-") && screen.data.contains("DONE"))
  }

  try current.request(.pipeAttach(id: "ended"))
  let end = try current.event(timeout: 12) {
    switch $0 {
    case .pipeExit("ended", _): true
    case .pipeAttached(let a): a.id == "ended" && a.exit != nil
    default: false
    }
  }
  switch try #require(end) {
  case .pipeExit(_, let exit): #expect(exit.exitCode == 3)
  case .pipeAttached(let a): #expect(a.exit?.exitCode == 3)
  default: break
  }
  try current.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}

/// A terminal reaped by the previous daemon, its PTY still open, reports that status and not a lost one.
@Test @MainActor func anAdoptedTerminalKeepsTheStatusItWasReapedWith() async throws {
  var master: Int32 = -1
  var other: Int32 = -1
  try #require(openpty(&master, &other, nil, nil, nil) == 0)
  defer { close(other) }
  // No child of this process has pid 1: asking waitpid again would lose the status.
  let process = PtyProcess(
    adopting: 1, master: master, cwd: "/tmp", cols: 80, rows: 24, reaped: ReapedStatus(code: 3, signal: nil))
  var exit: Int?
  process.onExit = { code, _ in exit = code }
  #expect(process.reaped == ReapedStatus(code: 3, signal: nil))
  process.resumeReaping()
  for _ in 0..<100 where exit == nil { try await Task.sleep(for: .milliseconds(20)) }
  #expect(exit == 3)
}

@Test func normalStartRemovesAStaleUpgradeCheckpoint() throws {
  let daemon = try RunningDaemon(setup: { dir in
    try Data("stale".utf8).write(to: URL(fileURLWithPath: dir + "/" + liveUpgradeCheckpointFile))
  })
  let client = try daemon.connect()
  _ = try welcome(client)
  #expect(!FileManager.default.fileExists(atPath: daemon.dir + "/" + liveUpgradeCheckpointFile))
  try client.send(.shutdown(killSessions: true))
  daemon.process.waitUntilExit()
}
