// AgentProcess against small shell scripts written into a temporary folder: lines out (split, partial, too long,
// UTF-8), lines in, exit code / signal / stderr tail, SIGTERM then SIGKILL, a child left holding the pipes, spawn
// failures. No agent CLI runs.
import Darwin
import Foundation
import Testing
import WaviKit

@testable import WaviCore

struct TimedOut: Error {}

/// Polls `check` on the main actor until it holds (the main queue keeps running in between).
@MainActor
func until(_ timeoutMs: Int = 10_000, _ check: () -> Bool) async throws {
  let end = ContinuousClock.now + .milliseconds(timeoutMs)
  while !check() {
    if ContinuousClock.now > end {
      Issue.record("timed out")
      throw TimedOut()
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

/// `#!/bin/sh` scripts in a temporary folder, removed with this object. Tests run them as `/bin/sh <script>`: the
/// first exec of a new executable file waits for the system's policy check (about a second under load).
final class Scripts {
  let dir: String

  init() throws {
    dir =
      FileManager.default.temporaryDirectory.appendingPathComponent("wavi-agent-\(UUID().uuidString.prefix(8))")
      .path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: dir) }

  func write(_ name: String, _ body: String) throws -> String {
    let path = dir + "/" + name
    try ("#!/bin/sh\n" + body).write(toFile: path, atomically: true, encoding: .utf8)
    chmod(path, 0o755)
    return path
  }
}

let scriptEnv = ["PATH": "/usr/bin:/bin"]

@MainActor
final class Recorder {
  var lines: [String] = []
  var exit: GuiProcessExit?
  var exits = 0

  var handlers: GuiTransportHandlers {
    GuiTransportHandlers(
      line: { [weak self] in self?.lines.append($0) },
      exit: { [weak self] in
        self?.exit = $0
        self?.exits += 1
      })
  }
}

@MainActor
struct AgentProcessTests {
  private func start(_ path: String, _ recorder: Recorder, env: [String: String] = scriptEnv, maxLine: Int? = nil)
    throws -> AgentProcess
  {
    try AgentProcess(
      executable: "/bin/sh", args: [path], env: env, cwd: NSTemporaryDirectory(), handlers: recorder.handlers,
      maxLineBytes: maxLine ?? AgentProcess.maxLineBytes, killGraceMs: 300)
  }

  @Test func splitsStdoutIntoLinesAndReportsTheExitWithTheStderrTail() async throws {
    let scripts = try Scripts()
    let path = try scripts.write(
      "lines.sh",
      #"""
      printf '{"a":1}\n\n  \n{"b":"中文😀"}\r\n'
      printf '{"c":'; sleep 0.05; printf '3}\n'
      echo 'warn' >&2; echo 'Error: not logged in' >&2
      printf 'partial'
      exit 3
      """#)
    let recorder = Recorder()
    _ = try start(path, recorder)
    try await until { recorder.exit != nil }
    #expect(recorder.lines == [#"{"a":1}"#, #"{"b":"中文😀"}"#, #"{"c":3}"#, "partial"])
    #expect(recorder.exit == GuiProcessExit(exitCode: 3, stderr: "warn\nError: not logged in\n"))
    #expect(recorder.exits == 1)
  }

  @Test func writesOneLinePerMessageAndRefusesOnceTheProcessIsGone() async throws {
    let scripts = try Scripts()
    let path = try scripts.write("echo.sh", #"while IFS= read -r line; do printf 'got %s\n' "$line"; done"#)
    let recorder = Recorder()
    let process = try start(path, recorder)
    #expect(process.write(#"{"x":"a\\nb"}"#))
    #expect(process.write("second"))
    #expect(!process.write("two\nlines"))
    try await until { recorder.lines.count == 2 }
    #expect(recorder.lines == [#"got {"x":"a\\nb"}"#, "got second"])
    process.kill()
    #expect(!process.write("after kill"))
    try await until { recorder.exit != nil }
    // stdin closed first: the loop ends and sh exits 0, or SIGTERM ends it first.
    #expect(recorder.exit?.exitCode == 0 || recorder.exit?.signal == Int(SIGTERM))
    #expect(!process.write("after exit"))
    #expect(process.exited)
  }

  @Test func killsWithSigkillWhenSigtermIsIgnored() async throws {
    let scripts = try Scripts()
    let path = try scripts.write("stubborn.sh", "trap '' TERM\necho '{}'\nexec sleep 30\n")
    let recorder = Recorder()
    let process = try start(path, recorder)
    // The trap is set once it says so.
    try await until { !recorder.lines.isEmpty }
    let killed = ContinuousClock.now
    process.kill()
    try await until { recorder.exit != nil }
    #expect(recorder.exit?.signal == Int(SIGKILL))
    #expect(recorder.exit?.exitCode == 1)
    #expect(ContinuousClock.now - killed >= .milliseconds(250))
  }

  @Test func reportsTheExitWhenAChildItLeftBehindHoldsThePipes() async throws {
    let scripts = try Scripts()
    let path = try scripts.write("orphan.sh", "sleep 3 &\necho '{\"x\":1}'\nexit 0\n")
    let recorder = Recorder()
    let started = ContinuousClock.now
    _ = try start(path, recorder)
    try await until { recorder.exit != nil }
    #expect(ContinuousClock.now - started < .milliseconds(2500))
    #expect(recorder.lines == [#"{"x":1}"#])
    #expect(recorder.exit?.exitCode == 0)
  }

  @Test func dropsLinesLongerThanTheLimit() async throws {
    let scripts = try Scripts()
    let path = try scripts.write(
      "long.sh",
      #"""
      head -c 300 /dev/zero | tr '\0' x; printf '\n'
      printf '{"ok":1}\n'
      head -c 300 /dev/zero | tr '\0' y
      """#)
    let recorder = Recorder()
    _ = try start(path, recorder, maxLine: 100)
    try await until { recorder.exit != nil }
    #expect(recorder.lines == [#"{"ok":1}"#])
  }

  @Test func refusesWhatCannotStart() throws {
    let recorder = Recorder()
    func spawn(_ executable: String) throws {
      _ = try AgentProcess(
        executable: executable, args: [], env: scriptEnv, cwd: NSTemporaryDirectory(), handlers: recorder.handlers)
    }
    #expect(throws: AgentProcessError.self) { try spawn("/nonexistent/agent") }
    #expect(throws: AgentProcessError.self) { try spawn("sh") }
    #expect(throws: AgentProcessError.self) {
      try AgentProcess(
        executable: "/bin/sh", args: [], env: scriptEnv, cwd: "/nonexistent-folder", handlers: recorder.handlers)
    }
  }

  @Test func isFreedOnceItsExitIsReported() async throws {
    let scripts = try Scripts()
    let path = try scripts.write("quick.sh", "exit 0\n")
    let recorder = Recorder()
    weak var weakProcess: AgentProcess?
    do {
      let process = try start(path, recorder)
      weakProcess = process
    }
    try await until { recorder.exit != nil }
    try await Task.sleep(for: .milliseconds(50))
    #expect(weakProcess == nil)
  }
}
