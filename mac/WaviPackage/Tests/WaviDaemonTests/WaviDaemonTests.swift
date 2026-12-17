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
