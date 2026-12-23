// The daemon client against the real WaviDaemon (built next to this test bundle), launched by DaemonLauncher in a
// temporary profile, never the user's: spawn → output, detach / reconnect → attach with the snapshot, resize, write →
// echo, kill → exit, flow control (acks cover exactly the live output, a hidden session pauses at the hidden watermark).
// Each test shuts its daemon down with its sessions.
import Darwin
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private final class Marker {}

@MainActor
private final class TestDaemon {
  let root: String
  let location: DaemonLocation
  let executable: String
  var connection: DaemonConnection!
  var terminals: DaemonTerminals!

  init() throws {
    let name = "wavi-ptyd-\(UUID().uuidString.prefix(8))"
    root = FileManager.default.temporaryDirectory.appendingPathComponent(name).path
    location = DaemonLocation(profile: root)
    let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
    executable = products.appendingPathComponent("WaviDaemon").path
  }

  func connect() async throws {
    connection = try await DaemonLauncher.open(location, executable: executable, log: { _ in })
    terminals = DaemonTerminals(connection: connection)
  }

  /// Connects through `tap`, which records what the client sends.
  func connect(through tap: WireTap) async throws {
    let token = try DaemonLocation.readOrCreateToken(dir: location.dir)
    connection = try DaemonConnection.connect(to: tap.path)
    _ = try await connection.handshake(token: token)
    terminals = DaemonTerminals(connection: connection)
  }

  /// Hangs up as the app does when it quits; the sessions keep running.
  func disconnect() {
    connection.close()
    connection = nil
    terminals = nil
  }

  func stop() async {
    if connection == nil { try? await connect() }
    await connection?.shutdown(killSessions: true)
    try? FileManager.default.removeItem(atPath: root)
    let socketDir = (location.socketPath as NSString).deletingLastPathComponent
    if socketDir != location.dir { try? FileManager.default.removeItem(atPath: socketDir) }
  }
}

/// A socket in front of the daemon's that passes bytes both ways and keeps what the client sent.
private final class WireTap: @unchecked Sendable {
  let path: String
  private let upstream: String
  private let listener: Int32
  private let lock = NSLock()
  private var sent = Data()

  init(upstream: String, dir: String) throws {
    self.upstream = upstream
    path = (dir as NSString).appendingPathComponent("tap.sock")
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = Self.address(path)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard listener >= 0, bound == 0, listen(listener, 4) == 0 else {
      throw DaemonError.io("tap: \(String(cString: strerror(errno)))")
    }
    Thread.detachNewThread { [self] in acceptLoop() }
  }

  deinit { Darwin.close(listener) }

  /// The frames of `type` the client sent, parsed.
  func frames(_ type: String) -> [[String: Any]] {
    lock.lock()
    let data = sent
    lock.unlock()
    return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
      guard let frame = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        frame["type"] as? String == type
      else { return nil }
      return frame
    }
  }

  /// The units the client acknowledged for `id`.
  func acked(_ id: String) -> Int {
    lock.lock()
    let data = sent
    lock.unlock()
    return data.split(separator: UInt8(ascii: "\n")).reduce(0) { sum, line in
      guard let frame = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        frame["type"] as? String == "ack", frame["id"] as? String == id, let count = frame["count"] as? Int
      else { return sum }
      return sum + count
    }
  }

  private static func address(_ path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      path.utf8CString.withUnsafeBytes {
        buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(buffer.count)))
      }
    }
    return address
  }

  private func acceptLoop() {
    while true {
      let client = accept(listener, nil, nil)
      guard client >= 0 else { return }
      let server = socket(AF_UNIX, SOCK_STREAM, 0)
      var address = Self.address(upstream)
      let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          connect(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard connected == 0 else {
        Darwin.close(client)
        continue
      }
      Thread.detachNewThread { [self] in pump(from: client, to: server, keep: true) }
      Thread.detachNewThread { [self] in pump(from: server, to: client, keep: false) }
    }
  }

  private func pump(from source: Int32, to sink: Int32, keep: Bool) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = read(source, &buffer, buffer.count)
      guard count > 0 else { break }
      if keep {
        lock.lock()
        sent.append(contentsOf: buffer[0..<count])
        lock.unlock()
      }
      var offset = 0
      while offset < count {
        let written = buffer[offset..<count].withUnsafeBytes { write(sink, $0.baseAddress, $0.count) }
        guard written > 0 else { break }
        offset += written
      }
    }
    Darwin.shutdown(sink, SHUT_WR)
  }
}

/// Runs `body` against a fresh daemon and always shuts it down.
@MainActor
private func withDaemon(_ body: (TestDaemon) async throws -> Void) async throws {
  let daemon = try TestDaemon()
  do {
    try #require(FileManager.default.isExecutableFile(atPath: daemon.executable), "WaviDaemon is not built")
    try await daemon.connect()
    try await body(daemon)
  } catch {
    await daemon.stop()
    throw error
  }
  await daemon.stop()
}

/// What a terminal printed, acknowledged as a view would.
@MainActor
private final class Screen {
  var text = ""
  init(_ terminal: DaemonTerminal) {
    terminal.onOutput = { [unowned self, unowned terminal] data in
      text += data
      terminal.parsed(data.utf16.count)
    }
  }
}

@MainActor
private func waitFor(_ what: String, timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
  let start = ContinuousClock.now
  while !condition() {
    if ContinuousClock.now - start > timeout {
      Issue.record("timed out waiting for \(what)")
      return
    }
    try await Task.sleep(for: .milliseconds(20))
  }
}

private func script(_ id: String, _ body: String, cols: Int = 40, rows: Int = 8) -> HostSpawnRequest {
  HostSpawnRequest(id: id, cwd: "/tmp", command: "/bin/sh", args: ["-c", body], cols: cols, rows: rows)
}

@MainActor
@Test func spawnPrintsItsOutput() async throws {
  try await withDaemon { daemon in
    let terminal = daemon.terminals.terminal("print")
    let screen = Screen(terminal)
    terminal.start(script("print", "printf 'hello from the pty\\n'; sleep 30"), held: false)
    try await waitFor("output") { screen.text.contains("hello from the pty") }
    guard case .running(let pid) = terminal.state else {
      Issue.record("not running: \(terminal.state)")
      return
    }
    #expect(pid > 0)
  }
}

@MainActor
@Test func detachThenAttachShowsTheSnapshot() async throws {
  try await withDaemon { daemon in
    let request = script("keep", "printf 'before detach\\n'; read x; printf 'after %s\\n' \"$x\"; sleep 30")
    let first = daemon.terminals.terminal("keep")
    let firstScreen = Screen(first)
    first.start(request, held: false)
    try await waitFor("first output") { firstScreen.text.contains("before detach") }

    // Detach on the same connection: attaching again replays the screen.
    first.detach()
    #expect(first.state == .idle)
    let replay = Screen(first)
    first.start(request, held: true)
    try await waitFor("attach after detach") { replay.text.contains("before detach") }
    #expect(replay.text.hasPrefix(DaemonTerminal.cleanSlate))

    // As after the app quit: a new connection holds the session and its screen.
    daemon.disconnect()
    try await daemon.connect()
    #expect(daemon.terminals.held.map(\.id) == ["keep"])
    let second = daemon.terminals.terminal("keep")
    let secondScreen = Screen(second)
    second.start(request, held: true)
    try await waitFor("snapshot") { secondScreen.text.contains("before detach") }
    guard case .running = second.state else {
      Issue.record("not running after attach: \(second.state)")
      return
    }
    second.write("again\r")
    try await waitFor("live output after the snapshot") { secondScreen.text.contains("after again") }
  }
}

/// A relaunch shows a held session before its launch is prepared: the attach needs only its id, and an attach that
/// misses (the session is gone after all) waits for the prepared launch instead of spawning the bare request.
@MainActor
@Test func anUnpreparedAttachRunsAtOnceAndAMissWaitsForTheLaunch() async throws {
  try await withDaemon { daemon in
    let request = script("kept", "printf 'kept alive\\n'; sleep 30")
    let first = daemon.terminals.terminal("kept")
    let firstScreen = Screen(first)
    first.start(request, held: false)
    try await waitFor("first output") { firstScreen.text.contains("kept alive") }
    daemon.disconnect()
    try await daemon.connect()
    let bare = HostSpawnRequest(id: "kept", cwd: "/tmp", cols: 40, rows: 8)
    let kept = daemon.terminals.terminal("kept")
    let keptScreen = Screen(kept)
    kept.start(bare, held: true, prepared: false)
    try await waitFor("attached without its launch") { keptScreen.text.contains("kept alive") }
    guard case .running = kept.state else {
      Issue.record("not running after an unprepared attach: \(kept.state)")
      return
    }

    // Not held after all: the miss waits, then the prepared launch starts.
    let gone = daemon.terminals.terminal("gone")
    let goneScreen = Screen(gone)
    gone.start(HostSpawnRequest(id: "gone", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    try await Task.sleep(for: .milliseconds(500))
    #expect(gone.state == .attaching, "an unprepared miss spawns nothing: \(gone.state)")
    gone.launchPrepared(script("gone", "printf 'prepared launch\\n'; sleep 30"))
    try await waitFor("the prepared launch after the miss") { goneScreen.text.contains("prepared launch") }
  }
}

/// An attach that hits keeps its process: the launch prepared after it starts nothing.
@MainActor
@Test func anAttachThatHitsNeverSpawnsOnTheLaunch() async throws {
  try await withDaemon { daemon in
    let first = daemon.terminals.terminal("hit")
    let firstScreen = Screen(first)
    first.start(script("hit", "printf 'the first process\\n'; sleep 30"), held: false)
    try await waitFor("first output") { firstScreen.text.contains("the first process") }
    guard case .running(let pid) = first.state else {
      Issue.record("not running: \(first.state)")
      return
    }
    daemon.disconnect()
    try await daemon.connect()
    let hit = daemon.terminals.terminal("hit")
    let screen = Screen(hit)
    hit.start(HostSpawnRequest(id: "hit", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    try await waitFor("attached") { screen.text.contains("the first process") }
    hit.launchPrepared(script("hit", "printf 'a second process\\n'; sleep 30"))
    try await Task.sleep(for: .milliseconds(500))
    #expect(!screen.text.contains("a second process"))
    #expect(hit.state == .running(pid: pid), "\(hit.state)")
  }
}

/// No launch comes (its preparation gave up): a missed attach goes back to idle and says so, spawning nothing, whether
/// the miss came before or after.
@MainActor
@Test func aMissWithNoLaunchComingEndsIdle() async throws {
  try await withDaemon { daemon in
    let early = daemon.terminals.terminal("early")
    early.start(HostSpawnRequest(id: "early", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    var endedEarly = 0
    early.launchFailed { endedEarly += 1 }
    try await waitFor("the miss ends it") { endedEarly == 1 }
    #expect(early.state == .idle)

    let late = daemon.terminals.terminal("late")
    late.start(HostSpawnRequest(id: "late", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    try await Task.sleep(for: .milliseconds(500))
    #expect(late.state == .attaching)
    var endedLate = 0
    late.launchFailed { endedLate += 1 }
    #expect(endedLate == 1 && late.state == .idle, "\(late.state)")
    try await Task.sleep(for: .milliseconds(300))
    #expect(endedEarly == 1 && endedLate == 1)
  }
}

/// After a live upgrade every live terminal is attached again. One the new daemon could not take over has lost its
/// process and says so: its launch, which may carry a first prompt already sent, is not started again. One that was
/// still attaching hears two misses and is started once.
@MainActor
@Test func aMissAfterAnUpgradeNeverStartsALaunchTwice() async throws {
  try await withDaemon { daemon in
    var seen: [String: [DaemonTerminals.Lifecycle]] = [:]
    daemon.terminals.onLifecycle = { id, event in seen[id, default: []].append(event) }
    let running = daemon.terminals.terminal("running")
    running.start(script("running", "sleep 30"), held: false)
    try await waitFor("running") { if case .running = running.state { true } else { false } }
    daemon.connection.onEvent?(.attachMiss(id: "running"))
    #expect(running.state == .exited(HostExit(exitCode: -1)))
    try await Task.sleep(for: .milliseconds(300))
    #expect(seen["running"] == [.spawned, .exited(HostExit(exitCode: -1))])

    let attaching = daemon.terminals.terminal("attaching")
    attaching.start(script("attaching", "sleep 30"), held: true)
    daemon.connection.post(.attach(id: "attaching"))
    try await waitFor("spawned") { if case .running = attaching.state { true } else { false } }
    try await Task.sleep(for: .milliseconds(500))
    #expect(seen["attaching"] == [.spawned])
  }
}

/// The launch gives up before the attach starts (the pane's preparation gave up before its view had a size): the miss
/// that follows goes back to idle and says so, spawning nothing; a hit keeps its process and never says so, as a hit
/// does when the launch gives up after the attach started.
@MainActor
@Test func aLaunchThatGaveUpBeforeTheAttachEndsOnlyAMiss() async throws {
  try await withDaemon { daemon in
    let missed = daemon.terminals.terminal("missed")
    var endedMissed = 0
    missed.launchFailed { endedMissed += 1 }
    #expect(endedMissed == 0 && missed.state == .idle)
    missed.start(HostSpawnRequest(id: "missed", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    try await waitFor("the miss ends it") { endedMissed == 1 }
    try await Task.sleep(for: .milliseconds(300))
    #expect(endedMissed == 1 && missed.state == .idle, "\(missed.state)")

    var pids: [String: Int] = [:]
    for id in ["before", "after"] {
      let first = daemon.terminals.terminal(id)
      let screen = Screen(first)
      first.start(script(id, "printf 'the \(id) process\\n'; sleep 30"), held: false)
      try await waitFor("\(id) output") { screen.text.contains("the \(id) process") }
      if case .running(let pid) = first.state { pids[id] = pid }
    }
    daemon.disconnect()
    try await daemon.connect()

    let before = daemon.terminals.terminal("before")
    let beforeScreen = Screen(before)
    var endedBefore = 0
    before.launchFailed { endedBefore += 1 }
    before.start(HostSpawnRequest(id: "before", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    try await waitFor("before attached") { beforeScreen.text.contains("the before process") }

    let after = daemon.terminals.terminal("after")
    let afterScreen = Screen(after)
    after.start(HostSpawnRequest(id: "after", cwd: "/tmp", cols: 40, rows: 8), held: true, prepared: false)
    try await waitFor("after attached") { afterScreen.text.contains("the after process") }
    var endedAfter = 0
    after.launchFailed { endedAfter += 1 }

    try await Task.sleep(for: .milliseconds(300))
    #expect(endedBefore == 0 && endedAfter == 0)
    #expect(pids["before"] != nil && before.state == .running(pid: pids["before"] ?? 0), "\(before.state)")
    #expect(pids["after"] != nil && after.state == .running(pid: pids["after"] ?? 0), "\(after.state)")
  }
}

/// A reattaching view at another size hears the size the screen was captured at before the screen itself, so it can
/// take the picture as it was drawn (xterm-surface.ts `reattach`), and the process then gets the view's size.
@MainActor
@Test func attachAnnouncesTheScreenSizeBeforeTheScreen() async throws {
  try await withDaemon { daemon in
    let request = script("sized", "printf 'drawn at 40x8\\n'; read x; stty size; sleep 30", cols: 40, rows: 8)
    let first = daemon.terminals.terminal("sized")
    let firstScreen = Screen(first)
    first.start(request, held: false)
    try await waitFor("first output") { firstScreen.text.contains("drawn at 40x8") }

    daemon.disconnect()
    try await daemon.connect()
    let second = daemon.terminals.terminal("sized")
    var events: [String] = []
    second.onScreenSize = { cols, rows in events.append("size \(cols)x\(rows)") }
    second.onOutput = { [unowned second] data in
      events.append(data.contains("drawn at 40x8") ? "screen" : "output")
      second.parsed(data.utf16.count)
    }
    var bigger = request
    bigger.cols = 60
    bigger.rows = 12
    second.start(bigger, held: true)
    try await waitFor("screen") { events.contains("screen") }
    #expect(events.prefix(2) == ["size 40x8", "screen"])
    second.write("go\r")
    var text = ""
    second.onOutput = { [unowned second] data in
      text += data
      second.parsed(data.utf16.count)
    }
    try await waitFor("the view's size reaches the process") { text.contains("12 60") }
  }
}

@MainActor
@Test func resizeReachesTheProcess() async throws {
  try await withDaemon { daemon in
    let terminal = daemon.terminals.terminal("size")
    let screen = Screen(terminal)
    terminal.start(script("size", "stty size; read x; stty size; sleep 30", cols: 40, rows: 8), held: false)
    try await waitFor("first size") { screen.text.contains("8 40") }
    terminal.resize(cols: 100, rows: 30)
    terminal.write("\r")
    try await waitFor("new size") { screen.text.contains("30 100") }
  }
}

/// A phone may show a session while its process is still being spawned: the size it asks for then is not lost.
@MainActor
@Test func aResizeWhileItIsSpawnedReachesTheProcess() async throws {
  try await withDaemon { daemon in
    let terminal = daemon.terminals.terminal("early")
    let screen = Screen(terminal)
    terminal.start(script("early", "sleep 1; stty size; sleep 30", cols: 40, rows: 8), held: false)
    terminal.resize(cols: 51, rows: 42)
    try await waitFor("the size asked for meanwhile") { screen.text.contains("42 51") }
  }
}

@MainActor
@Test func writeIsEchoed() async throws {
  try await withDaemon { daemon in
    let terminal = daemon.terminals.terminal("echo")
    let screen = Screen(terminal)
    terminal.start(script("echo", "read line; printf 'got <%s>\\n' \"$line\"; sleep 30"), held: false)
    // Typed before the process is up: queued until it is.
    terminal.write("中文 ok\r")
    try await waitFor("echo") { screen.text.contains("got <中文 ok>") }
  }
}

@MainActor
@Test func killEndsTheProcess() async throws {
  try await withDaemon { daemon in
    let terminal = daemon.terminals.terminal("end")
    _ = Screen(terminal)
    terminal.start(script("end", "sleep 30"), held: false)
    try await waitFor("running") { if case .running = terminal.state { true } else { false } }
    terminal.kill()
    try await waitFor("exit") { if case .exited = terminal.state { true } else { false } }
    guard case .exited(let exit) = terminal.state else { return }
    #expect(exit.signal != nil || exit.exitCode != 0)
    // An ended session's terminal is forgotten: asking again gives a new one.
    #expect(daemon.terminals.terminal("end") !== terminal)
  }
}

@MainActor
@Test func theRunningListFollowsTheProcessesAndSaysWhenItChanged() async throws {
  try await withDaemon { daemon in
    var changes = 0
    daemon.terminals.onRunningChanged = { changes += 1 }
    #expect(daemon.terminals.running.isEmpty)
    let terminal = daemon.terminals.terminal("listed")
    _ = Screen(terminal)
    // A terminal made but not started is not running.
    _ = daemon.terminals.terminal("idle")
    terminal.start(script("listed", "sleep 30"), held: false)
    try await waitFor("running") { if case .running = terminal.state { true } else { false } }
    guard case .running(let pid) = terminal.state else { return }
    #expect(daemon.terminals.running.map(\.id) == ["listed"])
    #expect(daemon.terminals.running.first?.pid == pid)
    #expect(changes == 1)
    terminal.kill()
    try await waitFor("exit") { if case .exited = terminal.state { true } else { false } }
    #expect(daemon.terminals.running.isEmpty)
    #expect(changes == 2)
  }
}

@MainActor
@Test func acksCoverTheLiveOutputButNotTheAttachScreen() async throws {
  try await withDaemon { daemon in
    // 3 000 short lines leave a screen with scrollback (under one ack batch); each line read prints 40 000 more units.
    let body = "seq 1 3000; while read x; do head -c 40000 /dev/zero | tr '\\0' y; printf '\\ndone %s\\n' \"$x\"; done"
    let request = script("acks", body, cols: 80, rows: 24)
    let first = daemon.terminals.terminal("acks")
    let firstScreen = Screen(first)
    first.start(request, held: false)
    try await waitFor("the lines") { firstScreen.text.contains("3000") }

    // Reattach through the tap, as after the app quit.
    daemon.disconnect()
    let tap = try WireTap(upstream: daemon.location.socketPath, dir: daemon.root)
    try await daemon.connect(through: tap)
    let terminal = daemon.terminals.terminal("acks")
    var chunks: [Int] = []
    var text = ""
    terminal.onOutput = { [unowned terminal] data in
      chunks.append(data.utf16.count)
      text += data
      terminal.parsed(data.utf16.count)
    }
    terminal.start(request, held: true)
    try await waitFor("the screen") { text.contains("3000") }
    terminal.write("one\r")
    try await waitFor("the live output") { text.contains("done one") }
    // The last partial batch goes after 50 ms.
    try await Task.sleep(for: .milliseconds(200))
    let live = chunks.dropFirst().reduce(0, +)
    #expect(live > 40_000)
    #expect(tap.acked("acks") == live, "the attach screen (\(chunks.first ?? 0) units) is not acknowledged")
  }
}

@MainActor
@Test func visibilityFromBeforeTheProcessRunsReachesTheDaemon() async throws {
  try await withDaemon { daemon in
    let request = script("hidden", "read x; head -c 400000 /dev/zero | tr '\\0' z; printf '\\nend\\n'; sleep 30")
    let terminal = daemon.terminals.terminal("hidden")
    var received = 0
    var text = ""
    // A view that never acknowledges, so only the watermarks limit what arrives.
    terminal.onOutput = { data in
      received += data.utf16.count
      text += data
    }
    terminal.start(request, held: false)
    terminal.setVisible(false)
    terminal.write("go\r")
    try await waitFor("the hidden watermark") { received > 128_000 }
    try await Task.sleep(for: .milliseconds(300))
    #expect(received < 300_000, "a hidden session pauses near 128 000 unacknowledged units, got \(received)")
    #expect(!text.contains("end"))
    terminal.setVisible(true)
    try await waitFor("the rest once visible") { text.contains("end") }
  }
}

@MainActor
@Test func wakeReachesTheDaemon() async throws {
  try await withDaemon { daemon in
    daemon.disconnect()
    let tap = try WireTap(upstream: daemon.location.socketPath, dir: daemon.root)
    try await daemon.connect(through: tap)
    daemon.connection.wake(at: 1_800_000_000_000, app: "/Applications/Wavi.app")
    daemon.connection.wake(at: nil, app: nil)
    try await waitFor("both wake frames") { tap.frames("wake").count == 2 }
    let frames = tap.frames("wake")
    #expect(frames[0]["at"] as? Double == 1_800_000_000_000)
    #expect(frames[0]["app"] as? String == "/Applications/Wavi.app")
    #expect(frames[1]["at"] == nil || frames[1]["at"] is NSNull)
  }
}

@Test func uncoveredKeepsOnlyWhatTheScreenDoesNotShow() {
  #expect(DaemonTerminal.uncovered("abc", seq: 10, covered: 10) == "")
  #expect(DaemonTerminal.uncovered("abc", seq: 13, covered: 10) == "abc")
  #expect(DaemonTerminal.uncovered("abcdef", seq: 16, covered: 13) == "def")
  #expect(DaemonTerminal.uncovered("中文ab", seq: 4, covered: 1) == "文ab")
}

@Test func reattachPayloadCleansFirstAndDropsControlsFromTheTitle() {
  let screen = HostScreen(data: "$ ls\r\n", cols: 80, rows: 24, modes: "\u{1b}[?2004h", title: "zsh\u{07}x")
  let expected = DaemonTerminal.cleanSlate + "$ ls\r\n\u{1b}[?2004h\u{1b}]2;zshx\u{07}"
  #expect(DaemonTerminal.reattachPayload(screen) == expected)
}

@Test func socketPathFallsBackUnderTmpWhenTooLong() {
  let short = DaemonLocation(profile: "/Users/a/Library/Application Support/app.wavi.mac.dev", uid: 501)
  #expect(short.socketPath == "/Users/a/Library/Application Support/app.wavi.mac.dev/daemon/ptyd-v1.sock")
  let long = DaemonLocation(profile: "/" + String(repeating: "x", count: 120), uid: 501)
  #expect(long.socketPath.hasPrefix("/tmp/tr-501-ptyd-"))
  #expect(long.socketPath.hasSuffix("/ptyd-v1.sock"))
}

/// End to end (PRD §6.8): resources/hooks/tr-hook.sh posts a PermissionRequest to the daemon's hook socket, the daemon
/// relays it to this connection, HookRelay holds it and the app's answer comes back as the hook's stdout.
@MainActor
@Test func aRelayedPermissionRequestIsHeldAndTheAppsAnswerIsTheHooksOutput() async throws {
  try await withDaemon { daemon in
    let endpoint = try #require(daemon.connection.welcome?.hooks)
    let relay = HookRelay(endpoint: endpoint, lang: .en)
    relay.holdPermissions = { _, _ in true }
    var prompts = 0
    relay.onSignal = { signal in
      guard case .prompt(.permission(let prompt)) = signal else { return }
      prompts += 1
      relay.respond(prompt.id, .allowOnce)
    }
    daemon.connection.onHook = { relay.handle($0, reply: $1) }
    relay.attach("hook")
    let hookScript = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("resources/hooks/tr-hook.sh").path
    let payload = #"{"tool_name":"Bash","tool_input":{"command":"ls"}}"#
    let terminal = daemon.terminals.terminal("hook")
    let screen = Screen(terminal)
    var request = script(
      "hook",
      "printf '%s' '\(payload)' | /bin/sh '\(hookScript)' PermissionRequest claude; printf '\\n[done]\\n'; sleep 30",
      cols: 200)
    request.env = ["TR_SESSION_ID": "hook", "TR_HOOK_SOCK": endpoint.socketPath, "TR_HOOK_TOKEN": endpoint.token]
    terminal.start(request, held: false)
    try await waitFor("the hook's output") { screen.text.contains("[done]") }
    #expect(prompts == 1)
    #expect(
      screen.text.contains(
        #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#))
  }
}

@MainActor
@Test func lifecycleReportsSpawnTheJournaledHooksOnReattachAndExit() async throws {
  try await withDaemon { daemon in
    var seen: [DaemonTerminals.Lifecycle] = []
    daemon.terminals.onLifecycle = { id, event in if id == "life" { seen.append(event) } }
    let endpoint = try #require(daemon.connection.welcome?.hooks)
    let hookScript = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("resources/hooks/tr-hook.sh").path
    // The hook fires once the app has hung up: the daemon journals it for the next attach.
    var request = script(
      "life", "sleep 1; printf '{}' | /bin/sh '\(hookScript)' Stop claude; printf '[sent]\\n'; sleep 30", cols: 200)
    request.env = ["TR_SESSION_ID": "life", "TR_HOOK_SOCK": endpoint.socketPath, "TR_HOOK_TOKEN": endpoint.token]
    let first = daemon.terminals.terminal("life")
    _ = Screen(first)
    first.start(request, held: false)
    try await waitFor("spawned") { seen == [.spawned] }
    daemon.disconnect()
    try await Task.sleep(for: .seconds(2))
    try await daemon.connect()
    var after: [DaemonTerminals.Lifecycle] = []
    daemon.terminals.onLifecycle = { id, event in if id == "life" { after.append(event) } }
    let second = daemon.terminals.terminal("life")
    let screen = Screen(second)
    second.start(request, held: true)
    try await waitFor("attached") { !after.isEmpty }
    guard case .attached(let exited, let hooks) = after.first else {
      Issue.record("not attached: \(after)")
      return
    }
    #expect(!exited)
    #expect(hooks.map(\.event) == ["Stop"])
    #expect(screen.text.contains("[sent]"))
    second.kill()
    try await waitFor("exited") { if case .exited = after.last { true } else { false } }
  }
}

@MainActor
@Test func aMissingFolderOrAnInvalidRequestIsRefusedBeforeTheDaemon() async throws {
  try await withDaemon { daemon in
    var seen: [String: [DaemonTerminals.Lifecycle]] = [:]
    daemon.terminals.onLifecycle = { id, event in seen[id, default: []].append(event) }
    let gone = daemon.root + "/deleted-worktree"
    let missing = daemon.terminals.terminal("gone")
    missing.start(
      HostSpawnRequest(id: "gone", cwd: gone, command: "/bin/sh", args: ["-c", "pwd; sleep 30"], cols: 40, rows: 8),
      held: false)
    #expect(missing.state == .failed("TR_CWD_MISSING:\(gone)"))
    #expect(seen["gone"] == [.failed("TR_CWD_MISSING:\(gone)")])
    #expect(daemon.terminals.terminal("gone") !== missing)
    var tooMany = script("many", "sleep 30")
    tooMany.args = Array(repeating: "x", count: 257)
    let invalid = daemon.terminals.terminal("many")
    invalid.start(tooMany, held: false)
    #expect(seen["many"] == [.failed("invalid args")])
    // Nothing was started in the home directory instead.
    try await Task.sleep(for: .milliseconds(500))
    #expect(seen["gone"]?.count == 1)
    #expect(seen["many"]?.count == 1)
  }
}
