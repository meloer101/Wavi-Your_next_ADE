// The daemon client against the real WaviDaemon (built next to this test bundle), launched by DaemonLauncher in a
// temporary profile, never the user's: spawn → output, detach / reconnect → attach with the snapshot, resize, write →
// echo, kill → exit. Each test shuts its daemon down with its sessions.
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
