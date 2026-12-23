// GuiSession end to end against a fake driver over a real process: the agent is a shell script that echoes each stdin
// line back (and crashes on "die"), the driver turns the echoes into chat events. Ports the cases of
// src/main/gui/host.test.ts that do not need the real drivers: start / ready, a turn, permissions and the phone's
// prompt list, the queue, interrupt, a crash, the first message and the launch's picks, idle release and wake, a
// restart with another permission, stop.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// The fake agent: echoes every line; "die" in a line ends it with exit 2 and a stderr line. With FAKE_EXIT_DELAY it
/// ignores SIGTERM and takes that long to exit once stdin closes.
private let agentScript = #"""
  [ -n "$FAKE_EXIT_DELAY" ] && trap '' TERM
  while IFS= read -r line; do
    case "$line" in
      *'"die"'*) echo 'Error: fake crash' >&2; exit 2 ;;
    esac
    printf '%s\n' "$line"
  done
  [ -n "$FAKE_EXIT_DELAY" ] && exec sleep "$FAKE_EXIT_DELAY"
  exit 0
  """#

private func message(_ fields: [(String, OrderedJSON)]) -> JSONObject { JSONObject(fields) }

/// A protocol driver over the echo agent: `init` → ready with pickers; `user` → the user's row and a reply (or a
/// permission for "please write", which `answer` settles); `interrupt` → the turn ends interrupted.
@MainActor
private final class FakeDriver: GuiDriver {
  /// Held weakly, as every driver holds its IO.
  weak var io: DriverIO?
  let options: DriverOptions
  var config: [GuiConfigOption]
  var sent: [(text: String, attachments: [String])] = []
  var configSet: [(String, String)] = []
  var closedCount = 0
  var background = false
  /// A model change restarts the agent, as Pi's does.
  var relaunchesForModel = false
  private var next = 0
  private var waiting: String?

  init(io: DriverIO, options: DriverOptions) {
    self.io = io
    self.options = options
    config = [
      GuiConfigOption(
        id: "effort", category: .thoughtLevel, label: "Effort", current: "max",
        values: ["low", "high", "max"].map { GuiConfigValue(value: $0, label: $0) }),
      GuiChat.permissionOption(
        [.ask, .acceptEdits, .auto, .fullAccess], options.permission ?? .ask, lang: options.lang),
    ]
  }

  func start() { _ = io?.write(message([("type", .string("init"))])) }

  private func item(_ chat: ChatItem) -> GuiItemChange {
    defer { next += 1 }
    return GuiItemChange(index: next, item: chat)
  }

  func line(_ message: JSONObject, replay: Bool) {
    switch message["type"]?.string {
    case "init":
      io?.agentSession("fake-session")
      io?.emit([.config(config)])
      // A reattach's kept lines: the agent is up once they are read (`replayed`).
      if !replay { io?.ready() }
    case "user":
      let text = message["text"]?.string ?? ""
      io?.emit([.items([item(.user(ChatUser(id: "u\(next)", at: 0, text: text, images: 0)))])])
      if text == "please write" {
        let id = "p\(next)"
        waiting = id
        let options = [
          GuiPermissionOption(id: "allow_once", label: "Allow", kind: .allowOnce),
          GuiPermissionOption(id: "reject_once", label: "Reject", kind: .rejectOnce),
        ]
        io?.emit([.prompt(.permission(GuiPermissionPrompt(id: id, tool: "Write", detail: "a.txt", options: options)))])
        return
      }
      reply("Hello: \(text)")
    case "answer":
      io?.emit([.promptDone(id: message["id"]?.string ?? "")])
      reply(message["option"]?.string == "allow_once" ? "Wrote it" : "Refused")
    case "interrupt":
      waiting = nil
      io?.emit([.busy(false, at: nil)])
      io?.turnEnd(TurnOutcome(failed: false, interrupted: true))
    default:
      break
    }
  }

  private func reply(_ text: String) {
    io?.emit([.items([item(.text(ChatText(id: "t\(next)", at: 0, text: text)))]), .busy(false, at: nil)])
    io?.turnEnd(TurnOutcome(failed: false))
  }

  func replayed() { io?.ready() }

  func send(_ text: String, attachments: [String]) async -> Bool {
    sent.append((text, attachments))
    return io?.write(message([("type", .string("user")), ("text", .string(text))])) ?? false
  }

  func answer(_ answer: GuiAnswer) -> Bool {
    guard case .permission(let id, let option, _) = answer, id == waiting else { return false }
    waiting = nil
    return io?.write(message([("type", .string("answer")), ("id", .string(id)), ("option", .string(option))])) ?? false
  }

  func interrupt() -> Bool { io?.write(message([("type", .string("interrupt"))])) ?? false }

  func setConfig(_ id: String, value: String) async -> Bool {
    guard let at = config.firstIndex(where: { $0.id == id }), config[at].values.contains(where: { $0.value == value })
    else { return false }
    configSet.append((id, value))
    config[at].current = value
    io?.emit([.config(config)])
    if id == "model", relaunchesForModel {
      return await io?.relaunch(RelaunchChange(permission: .ask, plan: false)) ?? false
    }
    return true
  }

  func backgroundWork() -> Bool { background }

  /// Runs inside `closed()`, as a real driver's failed pending requests do.
  var onClosed: (() -> Void)?

  func closed() {
    closedCount += 1
    onClosed?()
  }
}

@MainActor
private final class Harness {
  let scripts: Scripts
  let agent: String
  var drivers: [FakeDriver] = []
  var status: [AgentEvent] = []
  var reported: [[GuiPrompt]] = []
  var ended = 0
  var released: [ContinuousClock.Instant] = []
  var prepared: [(launch: GuiLaunch, resume: String?, at: ContinuousClock.Instant)] = []
  var prepareFails = false
  var gate: CheckedContinuation<Void, Never>?
  var holdPrepare = false
  var env: [String: String] = scriptEnv
  var synthStatus = false
  var command: String?
  var adopted: [[HookJournalEntry]] = []
  /// With `history`: what the transcript holds, and what happens while it is read.
  var historyItems: [ChatItem]?
  var duringHistory: (() -> Void)?
  var session: GuiSession?

  init(
    _ launch: GuiLaunch, idleReleaseMs: Int = GuiSession.idleReleaseMs, batchMs: Int = 5,
    link: (@MainActor () -> PipeLink)? = nil, history: Bool = false
  ) throws {
    scripts = try Scripts()
    agent = try scripts.write("agent.sh", agentScript)
    let read: @MainActor (CliAgent, String, String) async -> [ChatItem]? = { [unowned self] _, _, _ in
      self.duringHistory?()
      return self.historyItems
    }
    let deps = GuiSessionDeps(
      prepare: { [unowned self] launch, resume in
        self.prepared.append((launch, resume, .now))
        if self.holdPrepare { await withCheckedContinuation { self.gate = $0 } }
        if self.prepareFails { throw GuiLaunchFailure("transcript is gone") }
        return PreparedLaunch(
          command: self.command ?? "/bin/sh", args: self.command == nil ? [self.agent] : [], env: self.env,
          binary: "fake-agent",
          synthStatus: self.synthStatus)
      },
      makeDriver: { [unowned self] _, io, options, _ in
        let driver = FakeDriver(io: io, options: options)
        self.drivers.append(driver)
        return driver
      },
      status: { [unowned self] in self.status += $0 },
      clientVersion: "0.0.0-test", lang: .zh,
      link: link, adopted: { [unowned self] in self.adopted.append($0) },
      prompts: { [unowned self] in self.reported.append($0) },
      ended: { [unowned self] in self.ended += 1 },
      released: { [unowned self] in self.released.append(.now) },
      history: history ? read : nil,
      idleReleaseMs: idleReleaseMs, batchMs: batchMs, now: { 1234 })
    session = GuiSession(launch: launch, deps: deps)
  }

  var driver: FakeDriver { drivers.last! }
  var s: GuiSession { session! }
  /// The published state with the pending batch in it.
  var state: GuiState {
    s.flush()
    return s.state
  }

  var texts: [String] {
    s.flush()
    return s.state.items.compactMap {
      switch $0 {
      case .user(let u): "user:\(u.text)"
      case .text(let t): "text:\(t.text)"
      default: nil
      }
    }
  }

  func ready() async throws {
    guard case .ok = await s.start() else {
      Issue.record("start failed")
      throw TimedOut()
    }
    do {
      try await until { self.s.phase == .ready && !self.state.config.isEmpty }
    } catch {
      Issue.record(
        "not ready: \(s.phase), drivers \(drivers.count), status \(status), failure \(String(describing: s.failure))")
      throw error
    }
  }

  func turnDone(_ text: String) async throws {
    try await until { self.texts.contains(text) && !self.state.busy }
  }
}

/// Pipe sessions in memory: one session the "daemon" still holds, what an attach hands back, what went over the link.
@MainActor
private final class MemoryLink: PipeLink {
  let durable = true
  var held: [String] = []
  var attach: PipeAttach?
  /// Runs inside `attach`, before it answers (live lines that come while the kept ones are on their way).
  var whileAttaching: ((PipeHandlers) -> Void)?
  var handlers: PipeHandlers?
  var spawned: [HostPipeSpawnRequest] = []
  var writes: [String] = []
  var killed: [String] = []

  func spawn(_ request: HostPipeSpawnRequest, handlers: PipeHandlers) async -> PipeSpawnResult {
    spawned.append(request)
    self.handlers = handlers
    return .ok(pid: 0)
  }

  func attach(_ id: String, handlers: PipeHandlers) async -> PipeAttach? {
    guard held.contains(id) else { return nil }
    self.handlers = handlers
    whileAttaching?(handlers)
    return attach
  }

  func write(_ id: String, _ line: String) -> Bool {
    writes.append(line)
    return true
  }

  func kill(_ id: String) { killed.append(id) }

  /// Answers after a turn of the main actor, as the daemon's reply comes later.
  func list() async -> [PipeSessionInfo] {
    await Task.yield()
    return held.map { PipeSessionInfo(id: $0) }
  }
}

private func launch(_ agent: CliAgent = .claude, _ extra: (inout GuiLaunch) -> Void = { _ in }) -> GuiLaunch {
  var launch = GuiLaunch(sessionId: "s1", cwd: NSTemporaryDirectory(), agent: agent)
  extra(&launch)
  return launch
}

@MainActor
struct GuiSessionTests {
  @Test func startsStreamsATurnAndAnswersAPermission() async throws {
    let h = try Harness(launch())
    try await h.ready()
    #expect(h.s.agentSessionId == "fake-session")
    #expect(h.state.config.first { $0.id == "effort" }?.current == "max")
    // Claude's own hooks carry its status: the host only says it started (with the conversation id).
    #expect(h.status == [.sessionStart(agentSessionId: "fake-session")])

    #expect(await h.s.send("hello") == .ok(queued: false))
    try await h.turnDone("text:Hello: hello")
    #expect(h.texts == ["user:hello", "text:Hello: hello"])
    #expect(!h.status.contains { if case .promptSubmit = $0 { true } else { false } })

    #expect(await h.s.send("please write") == .ok(queued: false))
    try await until { h.state.prompts.count == 1 }
    // The turn's start is stamped with the session's clock.
    #expect(h.state.busySince == 1234)
    let prompt = h.state.prompts[0]
    #expect(h.reported.last == [prompt])
    #expect(h.s.answer(.permission(id: prompt.id, optionId: "allow_once", message: nil)))
    #expect(!h.s.answer(.permission(id: prompt.id, optionId: "allow_once", message: nil)))
    try await h.turnDone("text:Wrote it")
    #expect(h.reported.last == [])
    // A turn without asks says nothing new to the phone.
    #expect(h.reported.count == 2)
  }

  @Test func queuesWhileATurnRunsEditsAndSendsInOrder() async throws {
    let h = try Harness(launch())
    try await h.ready()
    _ = await h.s.send("please write")
    try await until { h.state.prompts.count == 1 }
    #expect(await h.s.send("second") == .ok(queued: true))
    #expect(await h.s.send("third", attachments: ["/tmp/a.png"]) == .ok(queued: true))
    let queued = h.state.queued
    #expect(queued.count == 2)
    #expect(h.s.editQueued(queued[0].id, text: "second edited"))
    #expect(!h.s.editQueued("nope", text: "x"))
    #expect(h.s.editQueued(queued[1].id, text: " "))
    h.s.flush()
    #expect(h.state.queued == [GuiQueued(id: queued[0].id, text: "second edited")])
    #expect(h.s.answer(.permission(id: h.state.prompts[0].id, optionId: "reject_once", message: nil)))
    try await h.turnDone("text:Hello: second edited")
    #expect(h.state.queued.isEmpty)
    #expect(
      h.texts == ["user:please write", "text:Refused", "user:second edited", "text:Hello: second edited"])
    #expect(h.driver.sent.map(\.text) == ["please write", "second edited"])
  }

  @Test func derivesStatusForAnAgentWithoutHooks() async throws {
    let h = try Harness(launch(.codex))
    try await h.ready()
    _ = await h.s.send("please write")
    try await until { h.state.prompts.count == 1 }
    #expect(h.status.map(\.kind) == ["sessionStart", "promptSubmit", "permissionRequest"])
    _ = h.s.answer(.permission(id: h.state.prompts[0].id, optionId: "allow_once", message: nil))
    try await until { h.status.last.map { if case .stop = $0 { true } else { false } } == true }
  }

  @Test func interruptEndsTheTurnAndReportsItsStopForClaude() async throws {
    let h = try Harness(launch())
    try await h.ready()
    _ = await h.s.send("please write")
    try await until { h.state.busy && h.state.prompts.count == 1 }
    #expect(h.s.interrupt())
    try await until { !h.state.busy }
    // Claude's hooks send no Stop for an interrupted turn: the host ends it.
    #expect(h.status.last == .stop(message: nil, workflows: nil))
  }

  @Test func aCrashShowsWhyEndsTheSessionAndRefusesSends() async throws {
    let h = try Harness(launch())
    try await h.ready()
    _ = await h.s.send("die")
    try await until { h.s.failure != nil }
    #expect(h.s.failure == "fake-agent 退出了（退出码 2）：Error: fake crash")
    #expect(h.status.last == .sessionEnd(reason: "exit"))
    #expect(h.ended == 1)
    #expect(h.s.phase == .ended)
    #expect(!h.state.busy)
    guard case .failed = await h.s.send("more") else {
      Issue.record("a send after the exit went through")
      return
    }
    // A new start continues the conversation in a new process.
    guard case .ok = await h.s.start() else {
      Issue.record("restart failed")
      return
    }
    #expect(h.prepared.last?.resume == "fake-session")
    #expect(h.prepared.last?.launch.resumeAgentSessionId == "fake-session")
    try await until { h.s.phase == .ready }
    #expect(h.s.failure == nil)
  }

  @Test func sendsTheFirstMessageAfterTheLaunchPicks() async throws {
    let h = try Harness(
      launch(.claude) {
        $0.initialPrompt = "first"
        $0.effort = "high"
      })
    _ = await h.s.start()
    try await h.turnDone("text:Hello: first")
    #expect(h.driver.configSet.map { "\($0.0)=\($0.1)" } == ["effort=high"])
    #expect(h.driver.sent.map(\.text) == ["first"])
    #expect(h.state.config.first { $0.id == "effort" }?.current == "high")
  }

  @Test func aModelPickedBeforeTheAgentIsUpGoesBeforeTheOtherPicksAndTheFirstMessage() async throws {
    let h = try Harness(
      launch(.claude) {
        $0.initialPrompt = "first"
        $0.effort = "high"
      })
    h.holdPrepare = true
    h.s.pickEarly(model: "a")
    h.s.pickEarly(model: "b")
    let started = Task { await h.s.start() }
    try await until { h.gate != nil }
    h.driver.config.append(
      GuiConfigOption(
        id: "model", category: .model, label: "Model", current: "a",
        values: ["a", "b"].map { GuiConfigValue(value: $0, label: $0) }))
    h.gate?.resume()
    _ = await started.value
    #expect(h.s.earlyModel == "b")
    try await h.turnDone("text:Hello: first")
    #expect(h.driver.configSet.map { "\($0.0)=\($0.1)" } == ["model=b", "effort=high"])
    #expect(h.s.earlyModel == nil)
    #expect(h.state.config.first { $0.id == "model" }?.current == "b")
  }

  /// Pi takes a model by restarting: 创建's first message, or one sent meanwhile, goes to the new process, once.
  @Test(arguments: [true, false])
  func anEarlyModelThatRestartsTheAgentKeepsTheFirstMessage(created: Bool) async throws {
    let h = try Harness(launch(.pi) { if created { $0.initialPrompt = "first" } })
    h.holdPrepare = true
    h.s.pickEarly(model: "b")
    let started = Task { await h.s.start() }
    try await until { h.gate != nil }
    h.driver.relaunchesForModel = true
    h.driver.config.append(
      GuiConfigOption(
        id: "model", category: .model, label: "Model", current: "a",
        values: ["a", "b"].map { GuiConfigValue(value: $0, label: $0) }))
    h.holdPrepare = false
    h.gate?.resume()
    _ = await started.value
    if !created { #expect(await h.s.send("first") == .ok(queued: false)) }
    try await h.turnDone("text:Hello: first")
    #expect(h.drivers.count == 2)
    #expect(h.prepared.last?.launch.model == "b")
    #expect(h.drivers.flatMap(\.sent).map(\.text) == ["first"])
    #expect(h.s.earlyModel == nil)
  }

  /// The agent lists no such model: the pick is dropped, the session goes on.
  @Test func aModelPickedEarlyThatTheAgentDoesNotOfferIsDropped() async throws {
    let h = try Harness(launch(.claude) { $0.initialPrompt = "first" })
    h.s.pickEarly(model: "gone")
    _ = await h.s.start()
    try await h.turnDone("text:Hello: first")
    #expect(h.driver.configSet.isEmpty)
    #expect(h.s.earlyModel == nil)
  }

  @Test func aSendWhileStartingWaitsForTheAgentInsteadOfQueueing() async throws {
    let h = try Harness(launch())
    _ = await h.s.start()
    #expect(await h.s.send("early") == .ok(queued: false))
    try await h.turnDone("text:Hello: early")
  }

  @Test func titleAndContextAreReportedWhenTheyChange() async throws {
    let h = try Harness(launch())
    try await h.ready()
    h.driver.io?.title("  Fix\nthe   login  ")
    h.driver.io?.title("Fix the login")
    h.driver.io?.context(ContextUsage(percent: 12))
    h.driver.io?.context(ContextUsage(percent: 12))
    h.driver.io?.context(nil)
    #expect(h.s.title == "Fix the login")
    #expect(h.s.context == nil)
    #expect(
      Array(h.status.dropFirst()) == [
        .agentTitle(title: "Fix the login"), .context(ContextUsage(percent: 12)), .context(nil),
      ])
  }

  @Test func failedStartsSayWhy() async throws {
    let h = try Harness(launch())
    h.prepareFails = true
    #expect(await h.s.start() == .failed(reason: "transcript is gone"))
    #expect(h.s.phase == .ended)
    #expect(h.ended == 0)
    h.prepareFails = false
    h.command = "/nonexistent/agent"
    guard case .failed(let reason) = await h.s.start() else {
      Issue.record("a missing binary started")
      return
    }
    #expect(reason == "没能启动 fake-agent：No such file or directory")
    #expect(h.ended == 1)
  }

  @Test func aDriverFailureKillsTheProcessAndShowsTheReason() async throws {
    let h = try Harness(launch())
    try await h.ready()
    h.driver.io?.fail("handshake failed")
    #expect(h.s.failure == "handshake failed")
    #expect(h.ended == 1)
    #expect(h.driver.closedCount == 1)
  }

  @Test func aRelaunchRestartsOnTheConversationWithThePermission() async throws {
    // Pi keeps what is drawn (it does not replay); the others start from an empty chat that the agent replays.
    let h = try Harness(launch(.pi))
    try await h.ready()
    _ = await h.s.send("hello")
    try await h.turnDone("text:Hello: hello")
    let first = h.driver
    #expect(await first.io?.relaunch(RelaunchChange(permission: .fullAccess, plan: false)) == true)
    #expect(h.drivers.count == 2)
    #expect(h.prepared.last?.launch.permission == .fullAccess)
    #expect(h.prepared.last?.resume == "fake-session")
    #expect(first.closedCount == 1)
    #expect(h.ended == 1)
    try await until { h.s.phase == .ready }
    // The old driver's IO is inert.
    first.io?.emit([.failure("stale")])
    #expect(h.s.failure == nil)
    _ = await h.s.send("again")
    try await h.turnDone("text:Hello: again")
    #expect(h.texts == ["user:hello", "text:Hello: hello", "user:again", "text:Hello: again"])
  }

  @Test func aStoppedSessionIsFreed() async throws {
    let h = try Harness(launch())
    try await h.ready()
    _ = await h.s.send("hello")
    try await h.turnDone("text:Hello: hello")
    weak let weakSession = h.session
    weak let weakDriver = h.drivers.last
    await h.s.end()
    h.session = nil
    h.drivers = []
    try await until { weakSession == nil && weakDriver == nil }
  }

  @Test func aDriverFailingItsRequestsOnStopIsNoFailedStart() async throws {
    let h = try Harness(launch())
    try await h.ready()
    var wrote: Bool?
    h.driver.onClosed = { [weak io = h.driver.io] in
      io?.fail("Claude 没有完成初始化：the agent is not running")
      wrote = io?.write(JSONObject([("type", .string("thread/start"))]))
    }
    h.s.stop()
    #expect(wrote == false)
    #expect(h.state.failure == nil)
    #expect(h.ended == 1)
    #expect(h.s.phase == .ended)
    await h.s.end()
  }

  @Test func stopEndsTheProcessOnce() async throws {
    let h = try Harness(launch())
    try await h.ready()
    h.s.stop()
    h.s.stop()
    #expect(h.ended == 1)
    #expect(h.s.phase == .ended)
    #expect(!h.s.answer(.permission(id: "x", optionId: "allow_once", message: nil)))
    await h.s.end()
  }
}

@MainActor
struct GuiSessionIdleReleaseTests {
  private let idle = 300

  @Test func releasesAfterTheIdlePeriodAndWakesOnTheNextSend() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    _ = await h.s.send("hello")
    try await h.turnDone("text:Hello: hello")
    try await until { h.s.phase == .released }
    #expect(h.released.count == 1)
    #expect(h.ended == 0)
    #expect(h.s.failure == nil)
    #expect(h.driver.closedCount == 1)
    #expect(h.texts == ["user:hello", "text:Hello: hello"])
    // Opening it again starts nothing.
    guard case .ok(let state, _) = await h.s.start() else {
      Issue.record("open failed")
      return
    }
    #expect(state.items.count == 2)
    #expect(h.prepared.count == 1)

    // The message is the next turn, not one queued behind a turn.
    #expect(await h.s.send("again") == .ok(queued: false))
    #expect(h.prepared.count == 2)
    #expect(h.prepared.last?.resume == "fake-session")
    #expect(h.prepared.last?.launch.resumeAgentSessionId == "fake-session")
    try await h.turnDone("text:Hello: again")
    // The new driver's items land after the kept ones.
    #expect(h.texts == ["user:hello", "text:Hello: hello", "user:again", "text:Hello: again"])
    #expect(h.ended == 0)
    #expect(h.s.phase == .ready)
  }

  @Test func isNotReleasedWhileAPromptWaitsAndIsOnceAnswered() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    _ = await h.s.send("please write")
    try await until { h.state.prompts.count == 1 }
    try await Task.sleep(for: .milliseconds(idle * 2))
    #expect(h.s.phase == .ready)
    _ = h.s.answer(.permission(id: h.state.prompts[0].id, optionId: "allow_once", message: nil))
    try await until { h.s.phase == .released }
    #expect(h.ended == 0)
  }

  @Test func isNotReleasedWhileAMessageIsQueued() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    _ = await h.s.send("please write")
    try await until { h.state.prompts.count == 1 }
    #expect(await h.s.send("later") == .ok(queued: true))
    try await Task.sleep(for: .milliseconds(idle * 2))
    #expect(h.s.phase == .ready)
  }

  @Test func isNotReleasedWhileTheAgentWorksInTheBackground() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    h.drivers = []
    _ = await h.s.start()
    try await until { !h.drivers.isEmpty }
    h.driver.background = true
    try await until { h.s.phase == .ready }
    try await Task.sleep(for: .milliseconds(idle * 2))
    #expect(h.s.phase == .ready)
    h.driver.background = false
    h.driver.io?.backgroundChanged()
    try await until { h.s.phase == .released }
  }

  @Test func wakesOnAPickerChange() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    try await until { h.s.phase == .released }
    #expect(await h.s.setConfig("effort", value: "high"))
    #expect(h.drivers.count == 2)
    #expect(h.s.phase == .ready)
    h.s.flush()
    #expect(h.state.config.first { $0.id == "effort" }?.current == "high")
  }

  @Test func aWakeThatCannotStartShowsTheFailureAndEndsTheSession() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    try await until { h.s.phase == .released }
    h.prepareFails = true
    #expect(await h.s.send("again") == .failed(reason: "transcript is gone"))
    #expect(h.ended == 1)
    #expect(h.s.failure == "transcript is gone")
    #expect(h.s.phase == .ended)
  }

  @Test func closingTheSessionWhileItsWakeStartsDoesNotBringItBack() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    try await until { h.s.phase == .released }
    h.holdPrepare = true
    h.prepareFails = true
    let sent = Task { await h.s.send("again") }
    try await until { h.gate != nil }
    h.s.stop()
    h.gate?.resume()
    guard case .failed = await sent.value else {
      Issue.record("the send went through")
      return
    }
    #expect(h.ended == 1)
    #expect(h.s.failure == nil)
    #expect(h.s.phase == .ended)
  }

  @Test func aWakeKeepsThePermissionThePickerShowsNow() async throws {
    let h = try Harness(launch { $0.permission = .fullAccess }, idleReleaseMs: idle)
    try await h.ready()
    #expect(await h.s.setConfig("permission", value: "accept-edits"))
    try await until { h.s.phase == .released }
    _ = await h.s.send("again")
    #expect(h.prepared.last?.launch.permission == .acceptEdits)
  }

  @Test func aWakeWaitsForTheReleasedProcessToExit() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    h.env["FAKE_EXIT_DELAY"] = "0.9"
    try await h.ready()
    try await until { h.released.count == 1 }
    _ = await h.s.send("again")
    #expect(h.prepared.count == 2)
    #expect(h.prepared[1].at - h.released[0] >= .milliseconds(800))
  }

  @Test func theRewindCountDoesNotWakeAReleasedAgent() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    try await until { h.s.phase == .released }
    #expect(await h.s.rewindFiles("u0", dryRun: true) == .failed(reason: "这个会话不能回退"))
    #expect(h.prepared.count == 1)
  }

  @Test func stoppingAReleasedSessionEndsItOnce() async throws {
    let h = try Harness(launch(), idleReleaseMs: idle)
    try await h.ready()
    try await until { h.s.phase == .released }
    h.s.stop()
    h.s.stop()
    #expect(h.ended == 1)
  }
}

extension AgentEvent {
  fileprivate var kind: String {
    switch self {
    case .sessionStart: "sessionStart"
    case .promptSubmit: "promptSubmit"
    case .toolStart: "toolStart"
    case .toolEnd: "toolEnd"
    case .permissionRequest: "permissionRequest"
    case .stop: "stop"
    case .stopFailure: "stopFailure"
    case .sessionEnd: "sessionEnd"
    default: "other"
    }
  }

}

// MARK: - Reattach (the agent kept running in the pty daemon)

@MainActor
struct GuiSessionReattachTests {
  @Test func reattachesReplaysTheKeptLinesAndTakesTheLiveOnesAfter() async throws {
    let link = MemoryLink()
    link.held = ["s1"]
    let hook = HookJournalEntry(event: "Stop", agent: "claude", payload: .object([:]), at: 1)
    link.attach = PipeAttach(
      pid: 0, seq: 3,
      lines: [#"{"type":"init"}"#, #"{"type":"user","text":"hello"}"#, #"{"type":"user","text":"second"}"#],
      truncated: false, hooks: [hook], answered: ["p9"])
    // While the kept lines are on their way: the last kept line again (skipped by its number) and a new one.
    link.whileAttaching = { handlers in
      handlers.line(#"{"type":"user","text":"second"}"#, 3)
      handlers.line(#"{"type":"user","text":"please write"}"#, 4)
    }
    let h = try Harness(launch(), link: { link })
    guard case .ok(_, exited: false) = await h.s.start() else {
      Issue.record("reattach failed: \(String(describing: h.s.failure))")
      return
    }
    // Nothing new was started; the driver knows what was answered before.
    #expect(h.prepared.isEmpty && link.spawned.isEmpty)
    #expect(h.driver.options.answered == ["p9"])
    #expect(h.adopted == [[hook]])
    #expect(h.texts == ["user:hello", "text:Hello: hello", "user:second", "text:Hello: second", "user:please write"])
    #expect(h.state.prompts.count == 1)
    #expect(h.s.phase == .ready)
    // The replay sends no status of its own: only the start, once the agent is up again.
    #expect(h.status == [.sessionStart(agentSessionId: "fake-session")])
    // The process is the daemon's: answers and the stop go over the link.
    let prompt = h.state.prompts[0]
    #expect(h.s.answer(.permission(id: prompt.id, optionId: "allow_once", message: nil)))
    #expect(link.writes.last?.contains(#""type":"answer""#) == true)
    link.handlers?.line(#"{"type":"answer","id":"\#(prompt.id)","option":"allow_once"}"#, 5)
    try await h.turnDone("text:Wrote it")
    h.s.stop()
    #expect(link.killed == ["s1"])
    #expect(h.ended == 1)
  }

  @Test func twoStartsAtOnceReattachOnce() async throws {
    let link = MemoryLink()
    link.held = ["s1"]
    link.attach = PipeAttach(pid: 0, seq: 1, lines: [#"{"type":"init"}"#], truncated: false, hooks: [], answered: [])
    let h = try Harness(launch(), link: { link })
    async let first = h.s.start()
    async let second = h.s.start()
    let results = await [first, second]
    #expect(results.allSatisfy { if case .ok = $0 { true } else { false } })
    // The second start found the first one's reattach: no second agent for the id the daemon holds.
    #expect(link.spawned.isEmpty)
    #expect(h.drivers.count == 1)
  }

  @Test func aStopWhileTheTranscriptIsReadEndsTheReattach() async throws {
    let link = MemoryLink()
    link.held = ["s1"]
    link.attach = PipeAttach(
      pid: 0, seq: 2, lines: [#"{"type":"init"}"#, #"{"type":"user","text":"kept"}"#], truncated: true, hooks: [],
      answered: [])
    let h = try Harness(launch(), link: { link }, history: true)
    // More than the kept lines hold: the transcript goes first.
    h.historyItems = ["earlier", "kept", "Hello: kept"].enumerated().map {
      .user(ChatUser(id: "u\($0.offset)", at: 1, text: $0.element, images: 0))
    }
    h.duringHistory = { h.s.stop() }
    #expect(await h.s.start() == .failed(reason: GuiHostText.closed(.zh)))
    #expect(h.s.phase == .ended)
    #expect(h.status.isEmpty)
    #expect(!h.texts.contains("user:earlier"))
    #expect(link.killed == ["s1"])
    // The next start reattaches with its status flowing.
    h.duringHistory = nil
    guard case .ok(_, exited: false) = await h.s.start() else {
      Issue.record("reattach failed: \(String(describing: h.s.failure))")
      return
    }
    try await until { h.s.phase == .ready }
    #expect(h.texts.first == "user:earlier")
    #expect(h.status == [.sessionStart(agentSessionId: "fake-session")])
  }

  @Test func endKillsTheAgentTheDaemonHoldsForASessionNeverStarted() async throws {
    let link = MemoryLink()
    link.held = ["other"]
    let quiet = try Harness(launch(), link: { link })
    await quiet.s.end()
    #expect(link.killed.isEmpty)
    link.held = ["s1"]
    let h = try Harness(launch(), link: { link })
    await h.s.end()
    #expect(link.killed == ["s1"])
    #expect(h.s.phase == .ended)
  }

  @Test func aKilledProcessThatNeverGoesCountsAsGoneAfterTheCap() async throws {
    var gone: [GuiProcessExit] = []
    // This test's own process: alive for as long as the poll looks.
    let transport = PipeTransport(
      link: MemoryLink(), id: "x", pid: Int(getpid()), schedule: GuiSessionDeps.mainScheduler, capMs: 200
    ) { gone.append($0) }
    transport.kill()
    try await until { gone.count == 1 }
    try await Task.sleep(for: .milliseconds(150))
    #expect(gone.count == 1)
  }

  @Test func startsTheAgentInThePipeHostWhenItHoldsNoProcess() async throws {
    let link = MemoryLink()
    let h = try Harness(launch(), link: { link })
    h.env["CLAUDE_CODE_ENTRYPOINT"] = "wavi"
    guard case .ok = await h.s.start() else {
      Issue.record("start failed: \(String(describing: h.s.failure))")
      return
    }
    #expect(link.spawned.map(\.id) == ["s1"])
    #expect(link.spawned.first?.command == "/bin/sh")
    // The daemon builds the agent's env from both; the launch's own variables survive its stripping of the base.
    let request = try #require(link.spawned.first)
    let built = buildPtyEnv(request.baseEnv ?? [:], request.env ?? [:])
    #expect(built["CLAUDE_CODE_ENTRYPOINT"] == "wavi")
    #expect(link.writes == [#"{"type":"init"}"#])
    #expect(h.adopted.isEmpty)
  }
}
