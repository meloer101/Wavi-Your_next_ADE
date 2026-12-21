// 定时任务's clock, file and precheck (src/main/schedules/scheduler.test.ts and what index.ts adds): a fake clock and a
// fake window against a temporary folder; the precheck through a fake login shell written into that folder, never the
// user's shell or rc files.
import Darwin
import Foundation
import Synchronization
import Testing
import WaviKit

@testable import WaviCore

/// A fresh folder for one test, removed when it ends.
private final class TempDir: Sendable {
  let path: String

  init() throws {
    path = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-schedules-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  func file(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

  func list() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: path).sorted() }

  func read(_ name: String) throws -> String {
    String(decoding: try Data(contentsOf: URL(fileURLWithPath: file(name))), as: UTF8.self)
  }

  func write(_ name: String, _ text: String, executable: Bool = false) throws {
    try text.write(toFile: file(name), atomically: false, encoding: .utf8)
    if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file(name)) }
  }

  /// The folder with symlinks resolved (`pwd -P` gives /private/var/…).
  var realPath: String { String(cString: realpath(path, nil)) }
}

private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

/// Local time in Asia/Shanghai; 2026-11-09 is a Monday.
private func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Double {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = shanghai
  let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
  return date.timeIntervalSince1970 * 1000
}

private let quiet: @Sendable (String, (any Error)?) -> Void = { _, _ in }

/// The TS tests' clock, window and settings.
private final class Harness: Sendable {
  struct State {
    var now = at(8, 12)
    var paused = false
    var windowUp = true
    var lang = Lang.zh
    var fires: [ScheduleFire] = []
    var changes = 0
    var ids = 0
  }
  let state = Mutex(State())
  let dir: TempDir

  init() throws { dir = try TempDir() }

  var now: Double {
    get { state.withLock { $0.now } }
    set { state.withLock { $0.now = newValue } }
  }
  var fires: [ScheduleFire] { state.withLock { $0.fires } }
  var changes: Int { state.withLock { $0.changes } }
  func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

  /// `s1`, `s2`, … as the TS test's `newId`.
  func nextId() -> String {
    state.withLock { s in
      s.ids += 1
      return "s\(s.ids)"
    }
  }

  var file: SchedulesFile { SchedulesFile(path: dir.file("schedules.json"), log: quiet) }

  func deps(precheck: @escaping @Sendable (String, String, String) async throws -> PrecheckResult)
    -> SchedulerDependencies
  {
    SchedulerDependencies(
      now: { self.now }, newId: { self.nextId() }, zone: { shanghai },
      lang: { self.state.withLock { $0.lang } }, precheck: precheck,
      fire: { fire in
        self.state.withLock { state in
          guard state.windowUp else { return false }
          state.fires.append(fire)
          return true
        }
      },
      changed: { _ in self.state.withLock { $0.changes += 1 } }, paused: { self.state.withLock { $0.paused } })
  }
}

private func draft(
  action: ScheduleAction = .new(.init(projectId: "p1", base: "main", agent: .claude, ui: .cli, autoArchive: true)),
  timing: ScheduleTiming = .daily(time: "09:00"), missed: ScheduleMissed = .catchUp, name: String = "每日依赖检查"
) -> ScheduleDraft {
  ScheduleDraft(name: name, enabled: true, action: action, prompt: "npm audit", timing: timing, missed: missed)
}

private func withPrecheck(_ command: String) -> ScheduleAction {
  .new(.init(projectId: "p1", base: "main", agent: .claude, ui: .cli, autoArchive: true, precheck: command))
}

/// A precheck held until the test lets it finish.
private final class PrecheckGate: Sendable {
  let waiting = Mutex<CheckedContinuation<Void, Never>?>(nil)
}

private struct SpawnError: LocalizedError {
  var errorDescription: String? { "spawn ENOENT" }
}

private func setup(
  precheck: @escaping @Sendable (String, String, String) async throws -> PrecheckResult = { _, _, _ in
    .finished(passed: true)
  }
) throws -> (Scheduler, Harness) {
  let h = try Harness()
  return (Scheduler(file: h.file, deps: h.deps(precheck: precheck)), h)
}

// MARK: - Scheduler (scheduler.test.ts)

@Test func firesOnceAtTheTimeAndKeepsItOnDisk() async throws {
  let (scheduler, h) = try setup()
  let s = await scheduler.create(draft())
  h.now = at(9, 9)
  await scheduler.tick()
  await scheduler.settle()
  await scheduler.tick()
  #expect(h.fires.count == 1)
  let fire = try #require(h.fires.first)
  #expect(fire.planned == at(9, 9))
  #expect(!fire.caughtUp && !fire.manual)
  await scheduler.report(s.id, ScheduleRun(planned: at(9, 9), at: at(9, 9), outcome: .opened, sessionId: "x1"))
  let again = Scheduler(file: h.file, deps: h.deps(precheck: { _, _, _ in .finished(passed: true) }))
  let run = await again.get(s.id)?.runs.first
  #expect(run?.outcome == .opened)
  #expect(run?.sessionId == "x1")
  await again.tick()
  #expect(h.fires.count == 1)
}

@Test func theNativeSheetCanClearTheEndDate() async throws {
  let (scheduler, h) = try setup()
  var withEnd = draft()
  withEnd.until = "2026-12-31"
  let s = await scheduler.create(withEnd)
  #expect(s.until == "2026-12-31")
  // The TS's spread: a draft without `until` keeps it.
  let kept = await scheduler.update(s.id, draft())
  #expect(kept?.until == "2026-12-31")
  // The native sheet replaces it: cleared, and gone from the file too.
  let cleared = await scheduler.update(s.id, draft(), replacingUntil: true)
  #expect(cleared?.until == nil)
  #expect(try !h.dir.read("schedules.json").contains("until"))
  var later = draft()
  later.until = "2027-01-31"
  #expect(await scheduler.update(s.id, later, replacingUntil: true)?.until == "2027-01-31")
}

@Test func aFailingPrecheckSkipsTheRunWithoutWakingTheWindow() async throws {
  let (scheduler, h) = try setup { _, _, _ in .finished(passed: false) }
  let s = await scheduler.create(draft(action: withPrecheck("false")))
  h.now = at(9, 9)
  await scheduler.tick()
  await scheduler.settle()
  #expect(h.fires.isEmpty)
  let run = await scheduler.get(s.id)?.runs.first
  #expect(run?.outcome == .skipped)
  #expect(run?.reason == "前置检查没过")
}

@Test func waitsForAWindowAndFailsAFireNobodyAnswers() async throws {
  let (scheduler, h) = try setup()
  let s = await scheduler.create(draft(action: .send(sessionId: "x1")))
  h.set { $0.windowUp = false }
  h.now = at(9, 9)
  await scheduler.tick()
  await scheduler.settle()
  #expect(h.fires.isEmpty)
  h.set { $0.windowUp = true }
  await scheduler.tick()
  #expect(h.fires.count == 1)
  h.now += Scheduler.fireTimeout + 1
  await scheduler.tick()
  let run = await scheduler.get(s.id)?.runs.first
  #expect(run?.outcome == .failed)
  #expect(run?.reason == "窗口没有响应")
}

@Test func aCatchUpHandedAgainIsStillACatchUp() async throws {
  // The TS hands a fire no window took again as `caughtUp: false` (scheduler.ts tickNow); the run is still late.
  let (scheduler, h) = try setup()
  _ = await scheduler.create(draft(action: .send(sessionId: "x1")))
  h.set { $0.windowUp = false }
  h.now = at(9, 12)
  await scheduler.tick()
  await scheduler.settle()
  #expect(h.fires.isEmpty)
  h.set { $0.windowUp = true }
  await scheduler.tick()
  #expect(h.fires.map(\.caughtUp) == [true])
}

@Test func recordsAMissedTimeUnderSkipAndDropsAnExpiredAgentTask() async throws {
  let (scheduler, h) = try setup()
  let skip = await scheduler.create(draft(missed: .skip))
  let agentMade = await scheduler.create(draft(name: "agent"), createdBy: "x9")
  h.now = at(20, 12)
  await scheduler.tick()
  #expect(h.fires.isEmpty)
  let run = await scheduler.get(skip.id)?.runs.first
  #expect(run?.outcome == .skipped)
  #expect(run?.reason == "错过了")
  #expect(await scheduler.get(agentMade.id) == nil)
}

@Test func pauseAllPassesOverWhatComesDue() async throws {
  let (scheduler, h) = try setup()
  let s = await scheduler.create(draft())
  h.set { $0.paused = true }
  h.now = at(9, 9)
  await scheduler.tick()
  h.set { $0.paused = false }
  h.now = at(9, 9, 1)
  await scheduler.tick()
  #expect(h.fires.isEmpty)
  #expect(await scheduler.get(s.id)?.runs == [])
}

@Test func aBrokenFileIsMovedAsideNotWrittenOver() throws {
  let dir = try TempDir()
  try dir.write("schedules.json", "{ not json")
  #expect(SchedulesFile(path: dir.file("schedules.json"), now: { 42 }, log: quiet).load() == [])
  #expect(try dir.list() == ["schedules.json.bad-42"])
}

@Test func aPrecheckThatThrowsFailsTheRunAndFreesTheTask() async throws {
  let (scheduler, h) = try setup { _, _, _ in throw SpawnError() }
  let s = await scheduler.create(draft(action: withPrecheck("x")))
  h.now = at(9, 9)
  await scheduler.tick()
  await scheduler.settle()
  let run = await scheduler.get(s.id)?.runs.first
  #expect(run?.outcome == .failed)
  #expect(run?.reason == "前置检查没能运行：spawn ENOENT")
  h.now = at(10, 9)
  await scheduler.tick()
  await scheduler.settle()
  #expect(await scheduler.get(s.id)?.runs.count == 2)
}

@Test func aSendStillWaitingWhenTheWindowReloadsIsRecordedAsNotSent() async throws {
  let (scheduler, h) = try setup()
  let s = await scheduler.create(draft(action: .send(sessionId: "x1")))
  h.now = at(9, 9)
  await scheduler.tick()
  await scheduler.report(s.id, ScheduleRun(planned: at(9, 9), at: at(9, 9), outcome: .running, reason: "等这一轮结束再发"))
  await scheduler.windowReloaded()
  let run = await scheduler.get(s.id)?.runs.first
  #expect(run?.outcome == .skipped)
  #expect(run?.reason == "窗口重新打开，没发出")
}

@Test func runNowFiresWithoutMovingTheSchedule() async throws {
  let (scheduler, h) = try setup()
  let s = await scheduler.create(draft())
  await scheduler.runNow(s.id)
  #expect(h.fires.first?.manual == true)
  #expect(h.fires.first?.planned == at(8, 12))
  #expect(await scheduler.wakeAt() == at(9, 9))
  // One run at a time per task.
  await scheduler.runNow(s.id)
  #expect(h.fires.count == 1)
}

// MARK: - Scheduler: what the TS tests leave implicit

@Test func aSendThatNeverEndsIsGivenUpInEnglish() async throws {
  let (scheduler, h) = try setup()
  h.set { $0.lang = .en }
  let s = await scheduler.create(draft(action: .send(sessionId: "x1")))
  h.now = at(9, 9)
  await scheduler.tick()
  await scheduler.report(
    s.id, ScheduleRun(planned: at(9, 9), at: at(9, 9), outcome: .running, reason: "wait", caughtUp: true))
  h.now = at(9, 9) + Scheduler.runningTimeout
  await scheduler.tick()
  #expect(await scheduler.get(s.id)?.runs.first?.outcome == .running)
  h.now += 1
  await scheduler.tick()
  let run = await scheduler.get(s.id)?.runs.first
  #expect(run?.outcome == .skipped)
  #expect(run?.reason == "This turn never ended")
  #expect(run?.caughtUp == true)
  #expect(run?.at == h.now)
}

@Test func aLatePrecheckFailureIsACatchUp() async throws {
  let (scheduler, h) = try setup { _, _, _ in .error("项目不在了") }
  let s = await scheduler.create(draft(action: withPrecheck("test -f x")))
  h.now = at(9, 12)
  await scheduler.tick()
  await scheduler.settle()
  let run = await scheduler.get(s.id)?.runs.first
  #expect(run?.outcome == .failed)
  #expect(run?.reason == "项目不在了")
  #expect(run?.caughtUp == true)
  #expect(await scheduler.get(s.id)?.failures == 1)
}

@Test func aTaskRemovedDuringItsPrecheckRecordsNothing() async throws {
  let gate = PrecheckGate()
  let (scheduler, h) = try setup { _, _, _ in
    await withCheckedContinuation { continuation in gate.waiting.withLock { $0 = continuation } }
    return .finished(passed: true)
  }
  let s = await scheduler.create(draft(action: withPrecheck("sleep 1")))
  h.now = at(9, 9)
  await scheduler.tick()
  // Ticks while the precheck runs leave the task waiting for it.
  await scheduler.tick()
  #expect(h.fires.isEmpty)
  await scheduler.remove(s.id)
  while gate.waiting.withLock({ $0 == nil }) { await Task.yield() }
  gate.waiting.withLock { $0?.resume() }
  await scheduler.settle()
  #expect(h.fires.isEmpty)
  #expect(await scheduler.list() == [])
}

@Test func aTickWritesAndAnnouncesOnce() async throws {
  let (scheduler, h) = try setup()
  for name in ["a", "b", "c"] { await scheduler.create(draft(missed: .skip, name: name)) }
  #expect(h.changes == 3)
  h.now = at(12, 12)
  await scheduler.tick()
  #expect(h.changes == 4)
  // Nothing changed: nothing written.
  await scheduler.tick()
  #expect(h.changes == 4)
  #expect(await scheduler.list().allSatisfy { $0.runs.first?.reason == "错过了" })
}

@Test func theFileIsWhatTheTSWrites() async throws {
  let (scheduler, h) = try setup()
  await scheduler.create(draft(timing: .interval(minutes: 30)), createdBy: "agent-1")
  let text = try h.dir.read("schedules.json")
  #expect(text.hasPrefix("{\n \"version\": 1,\n \"schedules\": [\n  {\n   \"name\": \"每日依赖检查\","))
  #expect(text == Schedule.fileText(await scheduler.list()))
  #expect(try h.dir.list() == ["schedules.json"])
  #expect(h.file.load().map(\.id) == ["s1"])
}

@Test func saveCreatesTheFolder() throws {
  let dir = try TempDir()
  let file = SchedulesFile(path: (dir.path as NSString).appendingPathComponent("profile/schedules.json"), log: quiet)
  file.save([])
  #expect(try dir.read("profile/schedules.json") == "{\n \"version\": 1,\n \"schedules\": []\n}")
}

// MARK: - The precheck run (script-run.ts, as index.ts calls it)

/// A login shell stand-in: records how it was called, then runs the `-c` command with /bin/sh.
private func fakeShell(_ dir: TempDir) throws -> String {
  try dir.write(
    "shell",
    """
    #!/bin/sh
    dir=$(dirname "$0")
    printf '%s\\n' "$@" > "$dir/argv.txt"
    pwd -P > "$dir/cwd.txt"
    env > "$dir/env.txt"
    exec /bin/sh -c "$4"
    """, executable: true)
  return dir.file("shell")
}

@Test func aPrecheckRunsInTheProjectThroughTheLoginShell() async throws {
  let dir = try TempDir()
  let shell = try fakeShell(dir)
  let project = dir.file("project")
  try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
  let env = ["SHELL": shell, "NODE_OPTIONS": "--inspect", "LANG": "C", "PATH": "/usr/bin:/bin"]
  let pass = await PrecheckRun.run("test -d . && exit 0", cwd: project, environment: env, timeout: .seconds(10))
  #expect(pass == PrecheckRun.Result(status: 0, timedOut: false))
  #expect(try dir.read("argv.txt") == "-l\n-i\n-c\n/bin/sh -ec 'test -d . && exit 0'\n")
  #expect(try dir.read("cwd.txt") == dir.realPath + "/project\n")
  let shellEnv = try dir.read("env.txt").split(separator: "\n").map(String.init)
  #expect(shellEnv.contains("TERM_PROGRAM=Wavi"))
  #expect(shellEnv.contains("LANG=en_US.UTF-8"))
  #expect(!shellEnv.contains { $0.hasPrefix("NODE_OPTIONS=") })
  let fail = await PrecheckRun.run("echo no; exit 3", cwd: project, environment: env, timeout: .seconds(10))
  #expect(fail == PrecheckRun.Result(status: 3, timedOut: false))
  // `-e`: the first failing command ends it.
  let first = await PrecheckRun.run("false\nexit 0", cwd: project, environment: env, timeout: .seconds(10))
  #expect(first.status == 1)
}

@Test func aPrecheckPastItsTimeIsStoppedWithWhatItStarted() async throws {
  let dir = try TempDir()
  let env = ["SHELL": try fakeShell(dir), "PATH": "/usr/bin:/bin"]
  let started = ContinuousClock.now
  let run = await PrecheckRun.run(
    "sleep 30 & echo $! > child.pid; wait", cwd: dir.path, environment: env, timeout: .seconds(3))
  #expect(run == PrecheckRun.Result(status: nil, timedOut: true))
  #expect(ContinuousClock.now - started < .seconds(10))
  // The background `sleep` was in the group: it is gone too.
  let pid = try #require(pid_t(try dir.read("child.pid").trimmingCharacters(in: .whitespacesAndNewlines)))
  try await Task.sleep(for: .milliseconds(100))
  #expect(kill(pid, 0) != 0)
}

@Test func aPrecheckThatIgnoresSIGTERMIsKilled() async throws {
  let dir = try TempDir()
  let env = ["SHELL": try fakeShell(dir), "PATH": "/usr/bin:/bin"]
  let started = ContinuousClock.now
  let run = await PrecheckRun.run(
    "trap '' TERM; sleep 30", cwd: dir.path, environment: env, timeout: .milliseconds(200))
  #expect(run == PrecheckRun.Result(status: nil, timedOut: true))
  #expect(ContinuousClock.now - started < .seconds(5))
}

@Test func aPrecheckThatCannotStartDoesNotPass() async throws {
  let dir = try TempDir()
  let missingShell = await PrecheckRun.run(
    "true", cwd: dir.path, environment: ["SHELL": dir.file("no-shell")], timeout: .seconds(5))
  #expect(missingShell == PrecheckRun.Result(status: nil, timedOut: false))
  let missingFolder = await PrecheckRun.run(
    "true", cwd: dir.file("gone"), environment: ["SHELL": try fakeShell(dir)], timeout: .seconds(5))
  #expect(missingFolder == PrecheckRun.Result(status: nil, timedOut: false))
}

@Test func aPrecheckGetsATerminalsEnvironment() {
  let env = buildPtyEnv([
    "CLAUDECODE": "1", "CLAUDE_CODE_SSE_PORT": "1", "CLAUDE_CONFIG_DIR": "/c", "ANTHROPIC_BASE_URL": "x",
    "GIT_EDITOR": "true", "LC_ALL": "C", "LANG": "zh_CN.UTF-8", "HOME": "/h",
  ])
  #expect(
    env == [
      "CLAUDE_CONFIG_DIR": "/c", "LANG": "zh_CN.UTF-8", "HOME": "/h", "TERM": "xterm-256color",
      "COLORTERM": "truecolor", "TERM_PROGRAM": "Wavi",
    ])
  // Outside a Claude session the user's own CLAUDE_ variables stay.
  #expect(buildPtyEnv(["CLAUDE_CODE_SSE_PORT": "1"])["CLAUDE_CODE_SSE_PORT"] == "1")
}

@Test func aTerminalDoesNotInheritTheSessionTheAppWasOpenedFrom() {
  let outer = [
    "WAVI_DIR": "/t/s-outer", "WAVI_TOKEN": "t", "WAVI_BIN": "/b/wavi", "TR_SESSION_ID": "s-outer",
    "TR_HOOK_SOCK": "/h.sock", "TR_HOOK_TOKEN": "h", "TR_USER_STATUSLINE": "x", "TR_PORT": "41100", "HOME": "/h",
  ]
  let env = buildPtyEnv(outer)
  #expect(env.keys.filter { $0.hasPrefix("WAVI_") || $0.hasPrefix("TR_") }.isEmpty)
  #expect(env["HOME"] == "/h")
  // A launch's own identity still goes in.
  let own = buildPtyEnv(outer, ["WAVI_DIR": "/t/s-own", "TR_SESSION_ID": "s-own"])
  #expect(own["WAVI_DIR"] == "/t/s-own" && own["TR_SESSION_ID"] == "s-own" && own["WAVI_TOKEN"] == nil)
}

// MARK: - ScheduleService (index.ts)

private func service(
  _ h: Harness, roots: [String: String], shell: String, tick: Duration = .seconds(3600),
  precheckTimeout: Duration = .seconds(10), agents: Bool = true
) -> ScheduleService {
  ScheduleService(
    path: h.dir.file("schedules.json"), projectRoot: { roots[$0] },
    fire: { fire in
      h.state.withLock { $0.fires.append(fire) }
      return true
    }, changed: { _ in },
    paused: { false }, agentsMayCreate: { agents }, lang: { .zh },
    environment: ["SHELL": shell, "PATH": "/usr/bin:/bin"], now: { h.now },
    newId: { h.nextId() }, zone: { shanghai }, tickInterval: tick,
    precheckTimeout: precheckTimeout, log: quiet)
}

private func draftJSON(precheck: String?, projectId: String = "p1") -> OrderedJSON {
  .object(
    JSONObject([
      ("name", .string("检查")), ("enabled", .bool(true)),
      (
        "action",
        .object(
          JSONObject(
            [
              ("kind", .string("new")), ("projectId", .string(projectId)), ("base", .string("main")),
              ("agent", .string("codex")), ("ui", .string("gui")), ("autoArchive", .bool(true)),
            ] + (precheck.map { [("precheck", OrderedJSON.string($0))] } ?? [])))
      ),
      ("prompt", .string("npm audit")),
      ("timing", .object(JSONObject([("kind", .string("daily")), ("time", .string("09:00"))]))),
      ("missed", .string("catch-up")),
    ]))
}

@Test func theServiceRunsPrechecksInTheProjectRoot() async throws {
  let h = try Harness()
  let shell = try fakeShell(h.dir)
  let svc = service(h, roots: ["p1": h.dir.path], shell: shell, precheckTimeout: .seconds(2))
  let pass = try #require(try await svc.create(draftJSON(precheck: "test -x shell")))
  let fail = try #require(try await svc.create(draftJSON(precheck: "test -e nothing-here")))
  let slow = try #require(try await svc.create(draftJSON(precheck: "sleep 30")))
  let gone = try #require(try await svc.create(draftJSON(precheck: "true", projectId: "p9")))
  h.now = at(9, 9)
  await svc.systemWoke()
  await svc.scheduler.settle()
  let passRuns = await svc.scheduler.get(pass.id)?.runs ?? []
  #expect(h.fires.map(\.schedule.id) == [pass.id], "\(passRuns)")
  #expect(await svc.scheduler.get(fail.id)?.runs.first?.reason == "前置检查没过")
  let timedOut = await svc.scheduler.get(slow.id)?.runs.first
  #expect(timedOut?.outcome == .failed)
  #expect(timedOut?.reason == "前置检查 60 秒没跑完")
  #expect(await svc.scheduler.get(gone.id)?.runs.first?.reason == "项目不在了")
}

@Test func theServiceTicksOnItsOwn() async throws {
  let h = try Harness()
  let svc = service(h, roots: [:], shell: "/bin/sh", tick: .milliseconds(20))
  _ = try await svc.create(draftJSON(precheck: nil))
  h.now = at(9, 9)
  await svc.start()
  let started = ContinuousClock.now
  while h.fires.isEmpty && ContinuousClock.now - started < .seconds(5) { try await Task.sleep(for: .milliseconds(10)) }
  await svc.stop()
  #expect(h.fires.count == 1)
}

@Test func theServiceChecksTheWindowsRequests() async throws {
  let h = try Harness()
  let svc = service(h, roots: [:], shell: "/bin/sh", agents: false)
  // 让 agent 建定时任务 off: an agent's task is refused; the user's is made.
  #expect(try await svc.create(draftJSON(precheck: nil), createdBy: "x1") == nil)
  let s = try #require(try await svc.create(draftJSON(precheck: nil)))
  #expect(try await svc.create(.object(JSONObject([("name", .string("x"))]))) == nil)
  await #expect(throws: ScheduleServiceError.badId) { try await svc.remove("a/b") }
  await #expect(throws: ScheduleServiceError.badId) { try await svc.update("a b", draftJSON(precheck: nil)) }
  // A draft or run that does not parse is dropped before the id is looked at.
  #expect(try await svc.update("a b", .null) == nil)
  try await svc.report("a/b", .null)
  try await svc.setEnabled(s.id, false)
  #expect(await svc.list().first?.enabled == false)
  #expect(await svc.wakeAt() == nil)

  let allowing = service(try Harness(), roots: [:], shell: "/bin/sh", agents: true)
  let made = try #require(try await allowing.create(draftJSON(precheck: nil), createdBy: "x1"))
  #expect(made.createdBy == "x1")
  #expect(made.expiresAt == at(8, 12) + ScheduleLimits.agentScheduleTTL)
  await #expect(throws: ScheduleServiceError.badId) {
    try await allowing.create(draftJSON(precheck: nil), createdBy: "")
  }
  try await allowing.keep(made.id)
  #expect(await allowing.list().first?.expiresAt == nil)
}
