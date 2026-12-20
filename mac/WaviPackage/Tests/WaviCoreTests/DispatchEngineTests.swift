// DispatchEngine's moved logic through fake protocol implementations: a run within the limits, a refused run, a report
// queued and flushed, and deliveries that fail and wait for 送进去.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

@MainActor
private final class FakeClock: DispatchClock {
  var current: Double = 1_000
  /// False holds sleeps until the test flips it or the timer task is cancelled.
  var autoAdvance = true
  var now: Double { current }

  func sleep(milliseconds: Int) async {
    if autoAdvance {
      current += Double(milliseconds)
      await Task.yield()
      return
    }
    while !Task.isCancelled && !autoAdvance {
      try? await Task.sleep(for: .milliseconds(2))
    }
    guard !Task.isCancelled else { return }
    current += Double(milliseconds)
    await Task.yield()
  }
}

@MainActor
private final class FakeDirectory: DispatchDirectory {
  var file: WorkspaceFile?
  var saved: SavedDispatch?

  init(_ json: String) {
    file = WorkspaceFile.sanitize(OrderedJSON.parse(json), now: 1_000)
  }

  func session(_ id: String) -> PersistedSession? { file?.sessions.first { $0.id == id } }
  func worktree(of id: String) -> PersistedWorktree? {
    session(id).flatMap { session in file?.worktrees.first { $0.id == session.worktreeId } }
  }
  func sessions() -> [PersistedSession] { file?.sessions ?? [] }
  func projects() -> [Project] { file?.projects ?? [] }
  func worktrees() -> [PersistedWorktree] { file?.worktrees ?? [] }
  func leader(of project: String) -> String? { file?.leaderSessions[project] }
  func adoptSession(_ child: String, under parent: String, task: String) {
    guard var file = file, let at = file.sessions.firstIndex(where: { $0.id == child }) else { return }
    file.sessions[at].dispatchedBy = parent
    file.sessions[at].dispatchTask = task
    self.file = file
  }
  func savedDispatch() -> SavedDispatch? { saved }
  func saveDispatch(_ saved: SavedDispatch?) { self.saved = saved }
}

@MainActor
private final class FakeStatus: DispatchStatusSource {
  var states: [String: SessionState] = [:]
  var reopened: [String] = []
  func state(_ id: String) -> SessionState? { states[id] }
  func reopenFinish(_ id: String) { reopened.append(id) }
}

@MainActor
private final class FakeStarter: DispatchStarter {
  var gitRunner = GitRunner(lang: .en)
  var installed: Set<CliAgent> = [.claude]
  var installedBinaries: Set<String> = []
  var info: NewSessionInfo?
  var uncommitted = false
  var infoCalls = 0
  var children: [DispatchChildStart] = []
  var failAdd = false

  func installedAgents() -> Set<CliAgent> { installed }
  func isInstalled(_ binary: String) -> Bool { installedBinaries.contains(binary) }
  func newSessionInfo(root: String) async -> NewSessionInfo? {
    infoCalls += 1
    return info
  }
  func hasUncommitted(_ path: String) async -> Bool { uncommitted }
  func addChild(_ child: DispatchChildStart, failed: @escaping @MainActor () async -> Void) -> Bool {
    guard !failAdd else { return false }
    children.append(child)
    return true
  }
}

@MainActor
private final class FakeDeliverer: DispatchDeliverer {
  var typingState: (lastKeyAt: Double?, draft: Bool) = (nil, false)
  var lastSubmit: Double?
  var submitProblem: String?
  var submitted: [(String, String, Bool)] = []
  var guiResult: Bool?
  var channelResult: DeliverResult = .delivered
  var channelCalls: [OrderedJSON] = []
  var interrupted: [(String, Bool)] = []

  func typing(in session: String) -> (lastKeyAt: Double?, draft: Bool) { typingState }
  func lastSubmitIn(_ session: String) -> Double? { lastSubmit }
  func submit(_ session: String, _ text: String, user: Bool) async -> String? {
    submitted.append((session, text, user))
    return submitProblem
  }
  func interrupt(_ session: String, gui: Bool) async { interrupted.append((session, gui)) }
  func guiDeliver(_ session: String, _ text: String) async -> Bool? { guiResult }
  func channelDeliver(_ raw: OrderedJSON) async -> DeliverResult {
    channelCalls.append(raw)
    return channelResult
  }
}

@MainActor
private final class FakeApprover: DispatchApprover {
  var focused = false
  var notifications: [(title: String, body: String, tag: String)] = []
  var askChanges = 0

  var isFocused: Bool { focused }
  func notify(title: String, body: String, tag: String) {
    notifications.append((title, body, tag))
  }
  func text(_ key: DispatchUiText) -> String {
    switch key {
    case .handoffTitle(let title): return "「\(title)」要你在浏览器里操作"
    case .handoffButton: return "浏览器"
    case .confirmTitle(let session, let head): return "「\(session)」\(head)"
    case .confirmBody: return "在 Wavi 里确认要不要开始。"
    case .resultTitle: return "派活结果"
    case .fromLeader(let title): return "来自「\(title)」"
    case .tellTitle(let title): return "「\(title)」要你决定"
    }
  }
  func asksChanged() { askChanges += 1 }
}

@MainActor
private final class FakeTaskBoard: DispatchTaskBoard {
  var tasks: [TaskCard] = []
  var claimed: [String] = []
  func open() async {}
  func list() async -> [TaskCard] { tasks }
  func add(_ draft: TaskDraft) async -> TaskCard? { nil }
  func update(_ id: String, _ patch: TaskPatch) async -> TaskCard? { nil }
  func claim(_ id: String) -> Bool {
    claimed.append(id)
    return true
  }
  func release(_ id: String) {}
}

@MainActor
private final class FakeAppCommands: DispatchAppCommands {
  func browser(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async -> WaviResult {
    .ok("browser")
  }
  func schedule(
    _ caller: DispatchPlace, _ request: DispatchRequest, text: String, when: WaviWhen, title: String?, agent: CliAgent?
  ) async -> WaviResult {
    .ok("schedule")
  }
  func schedules(_ caller: DispatchPlace) async -> WaviResult { .ok("schedules") }
  func unschedule(_ caller: DispatchPlace, id: String) async -> WaviResult { .ok("unschedule") }
}

@MainActor
private struct Harness {
  let directory: FakeDirectory
  let status = FakeStatus()
  let starter = FakeStarter()
  let deliverer = FakeDeliverer()
  let approver = FakeApprover()
  let taskBoard = FakeTaskBoard()
  let appCommands = FakeAppCommands()
  let clock = FakeClock()
  let engine: DispatchEngine

  init(_ json: String, toolsOn: Bool = true, autoApprove: Bool = false) {
    directory = FakeDirectory(json)
    engine = DispatchEngine(
      directory: directory, status: status, starter: starter, deliverer: deliverer, approver: approver,
      taskBoard: taskBoard, appCommands: appCommands, clock: clock, lang: { .zh }, toolsOn: { toolsOn },
      autoApprove: { autoApprove })
  }
}

extension Harness {
  fileprivate func request(_ session: String, _ command: WaviCommand, callId: String = "call-1") -> DispatchRequest {
    DispatchRequest(callId: callId, sessionId: session, command: command, deadline: 1_000_000)
  }

  fileprivate func waitUntil(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }
}

private let oneSession = """
  {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
  "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true}],\
  "sessions":[{"id":"s-lead","worktreeId":"w1","kind":"claude","title":"Lead","startedAt":1,"lastActivityAt":2}]}
  """

private let leaderAndChild = """
  {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
  "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true},\
  {"id":"w2","projectId":"p1","branch":"wavi/kid","path":"/tmp/acme-wt","isMain":false,"baseBranch":"main"}],\
  "sessions":[{"id":"s-lead","worktreeId":"w1","kind":"claude","title":"Lead","startedAt":1,"lastActivityAt":2},\
  {"id":"s-kid","worktreeId":"w2","kind":"claude","title":"Kid","startedAt":1,"lastActivityAt":2,"dispatchedBy":"s-lead"}]}
  """

private let leaderAndGeminiChild = """
  {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
  "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true},\
  {"id":"w2","projectId":"p1","branch":"wavi/kid","path":"/tmp/acme-wt","isMain":false,"baseBranch":"main"}],\
  "sessions":[{"id":"s-lead","worktreeId":"w1","kind":"claude","title":"Lead","startedAt":1,"lastActivityAt":2},\
  {"id":"s-kid","worktreeId":"w2","kind":"gemini","title":"Kid","startedAt":1,"lastActivityAt":2,"dispatchedBy":"s-lead"}]}
  """

private let depthChain = """
  {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/tmp/acme"}],\
  "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/tmp/acme","isMain":true}],\
  "sessions":[{"id":"s-root","worktreeId":"w1","kind":"claude","title":"Root","startedAt":1,"lastActivityAt":2},\
  {"id":"s-mid","worktreeId":"w1","kind":"claude","title":"Mid","startedAt":1,"lastActivityAt":2,"dispatchedBy":"s-root"},\
  {"id":"s-leaf","worktreeId":"w1","kind":"claude","title":"Leaf","startedAt":1,"lastActivityAt":2,"dispatchedBy":"s-mid"}]}
  """

private let info = NewSessionInfo(
  repo: true, currentBranch: "main", defaultBranch: "main", branches: [], prefix: "wavi", worktreesDir: "/tmp/wt",
  takenFolders: [], includeFiles: [], includeCount: 0, hasSetup: false)

@Suite struct DispatchEngineTests {
  @Test @MainActor func runWithinLimitsStartsAChildInANewWorktree() async throws {
    let h = Harness(oneSession, autoApprove: true)
    h.starter.info = info
    h.status.states["s-lead"] = SessionState(
      kind: .agent(.claude), now: 1_000, options: .init(status: .idle, phase: .ready))

    let result = await h.engine.answer(
      h.request(
        "s-lead",
        .run(
          agent: .claude, task: "Fix the login form", title: "Fix login", model: "opus", base: .head, ui: nil,
          card: nil)))

    #expect(result.isOk)
    #expect(result.output.contains("Started session s-"))
    #expect(h.engine.confirms.isEmpty)
    #expect(h.starter.children.count == 1)
    let child = try #require(h.starter.children.first)
    #expect(child.id.hasPrefix("s-"))
    #expect(child.project == "p1")
    #expect(child.branch == "wavi/fix-login")
    #expect(child.base == "main")
    #expect(child.callerId == "s-lead")
    #expect(child.launch.model == "opus")
    #expect(child.launch.initialPrompt?.contains("Fix the login form") == true)
    #expect(child.launch.initialPrompt?.contains("wavi report") == true)
    let fields = Dictionary(child.fields.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
    #expect(fields["dispatchedBy"] == .string("s-lead"))
    #expect(fields["title"] == .string("Fix login"))
    #expect(result.output.contains("branch wavi/fix-login"))
  }

  @Test @MainActor func refusedRunStartsNothingAndReadsNoWorktree() async throws {
    let h = Harness(depthChain, autoApprove: true)
    h.starter.info = info

    let result = await h.engine.answer(
      h.request(
        "s-leaf", .run(agent: .claude, task: "too deep", title: nil, model: nil, base: .head, ui: nil, card: nil)))

    guard case .fail(let failure, let text) = result else {
      Issue.record("expected a refusal, got \(result)")
      return
    }
    #expect(failure == .notAllowed)
    #expect(text.contains("Sessions at this level cannot dispatch any further"))
    #expect(h.starter.children.isEmpty)
    #expect(h.starter.infoCalls == 0)
    #expect(h.engine.confirms.isEmpty)
  }

  @Test @MainActor func reportIsQueuedThenFlushedThroughTheChannel() async throws {
    let h = Harness(leaderAndChild)

    let result = await h.engine.answer(h.request("s-kid", .report(text: "Done: login fixed.")))

    #expect(result.output.contains("Reported to"))
    #expect(h.engine.reportQueue("s-lead").pending.count == 1)
    #expect(h.engine.reportQueue("s-lead").pending.first?.childId == "s-kid")
    #expect(await h.waitUntil { h.engine.reportQueue("s-lead").pending.isEmpty && h.deliverer.channelCalls.count == 1 })
    #expect(h.deliverer.channelCalls.count == 1)
    let raw = try #require(h.deliverer.channelCalls.first)
    #expect(raw["sessionId"] == .string("s-lead"))
    #expect(raw["agent"] == .string("claude"))
    let text = raw["text"]?.string ?? ""
    #expect(text.contains("[Wavi 派活报告]"))
    #expect(text.contains("Done: login fixed."))
    #expect(text.contains("id s-kid"))
    #expect(h.engine.reportQueue("s-lead").sent.count == 1)
    #expect(h.engine.held.isEmpty)
  }

  @Test @MainActor func failedReportDeliveryBecomesHeldAndReopensTheTurn() async throws {
    let h = Harness(leaderAndChild)
    h.deliverer.channelResult = .failed

    let result = await h.engine.answer(h.request("s-kid", .report(text: "Done: login fixed.")))

    #expect(result.output.contains("Reported to"))
    #expect(await h.waitUntil { h.engine.held["s-lead"]?.isEmpty == false })
    #expect(h.engine.reportQueue("s-lead").pending.isEmpty)
    let items = try #require(h.engine.held["s-lead"])
    #expect(items.count == 1)
    guard case .report(let report) = items[0] else {
      Issue.record("expected a held report, got \(items[0])")
      return
    }
    #expect(report.childId == "s-kid")
    #expect(report.message == "Done: login fixed.")
    #expect(h.status.reopened == ["s-kid"])
  }

  @Test @MainActor func failedSendDeliveryBecomesHeldUnderTheChild() async throws {
    let h = Harness(leaderAndGeminiChild)
    h.status.states["s-kid"] = SessionState(
      kind: .agent(.gemini), now: 1_000, options: .init(status: .idle, phase: .ready))
    h.deliverer.submitProblem = "a dialog is open"

    let result = await h.engine.answer(
      h.request("s-lead", .send(id: "s-kid", text: "Also keep the old route."), callId: "send-1"))

    #expect(result.isOk)
    #expect(result.output.contains("It was NOT sent"))
    let items = try #require(h.engine.held["s-kid"])
    #expect(items.count == 1)
    guard case .message(let key, let title, let text) = items[0] else {
      Issue.record("expected a held message, got \(items[0])")
      return
    }
    #expect(key == "send:send-1")
    #expect(title == "来自「Lead」")
    #expect(text.contains("Also keep the old route."))
    #expect(h.deliverer.submitted.count == 1)
    #expect(h.deliverer.submitted.first?.2 == false)
  }

  @Test @MainActor func handoffEndsOnlyOnTheUsersPrompt() {
    let h = Harness(oneSession)
    let state = SessionState(
      kind: .agent(.claude), now: 1_000, options: .init(status: .idle, phase: .ready))
    h.engine.handoffBegan(sessionId: "s-lead", text: "Sign in")

    let kept = h.engine.changed(
      "s-lead", state, state, .event(.promptSubmit(prompt: "[Wavi dispatch report] a child finished")))
    #expect(!kept)
    #expect(h.engine.handoffs["s-lead"] == "Sign in")

    let cleared = h.engine.changed("s-lead", state, state, .event(.promptSubmit(prompt: "done, go on")))
    #expect(cleared)
    #expect(h.engine.handoffs["s-lead"] == nil)
  }

  @Test @MainActor func tellIsClearedByAPromptSubmit() async {
    let h = Harness(oneSession)
    if var file = h.directory.file {
      file.leaderSessions["p1"] = "s-lead"
      h.directory.file = file
    }
    let state = SessionState(
      kind: .agent(.claude), now: 1_000, options: .init(status: .idle, phase: .ready))

    let told = await h.engine.answer(h.request("s-lead", .tell(text: "Keep the old cookie?")))
    #expect(told.isOk)
    #expect(h.engine.tells["s-lead"] == "Keep the old cookie?")
    #expect(h.approver.notifications.contains { $0.title == "「Lead」要你决定" })

    _ = h.engine.changed("s-lead", state, state, .event(.promptSubmit(prompt: "keep it")))
    #expect(h.engine.tells["s-lead"] == nil)
  }

  @Test @MainActor func confirmIsDeclinedWithoutStartingAndTellsTheDispatcher() async throws {
    let h = Harness(oneSession)
    h.starter.info = info
    h.clock.autoAdvance = false

    let result = await h.engine.answer(
      h.request(
        "s-lead",
        .run(agent: .claude, task: "Wait for me", title: "Wait", model: nil, base: .head, ui: nil, card: nil)))
    #expect(result.isOk)
    #expect(result.output.contains("waits for the user's 开始"))
    let pending = try #require(h.engine.confirms.first)
    #expect(pending.parentId == "s-lead")
    #expect(h.starter.children.isEmpty)

    h.engine.decide(parent: "s-lead", go: false)
    #expect(h.engine.confirms.isEmpty)
    #expect(h.starter.children.isEmpty)
    #expect(await h.waitUntil { h.deliverer.channelCalls.count == 1 })
    let text = try #require(h.deliverer.channelCalls.first?["text"]?.string)
    #expect(text.contains("用户拒绝了这些会话"))
  }

  @Test @MainActor func confirmTimesOutThroughTheClock() async throws {
    let h = Harness(oneSession)
    h.starter.info = info
    h.clock.autoAdvance = false

    let result = await h.engine.answer(
      h.request(
        "s-lead",
        .run(agent: .claude, task: "Wait for me", title: "Wait", model: nil, base: .head, ui: nil, card: nil)))
    #expect(result.isOk)
    #expect(h.engine.confirms.count == 1)
    #expect(h.starter.children.isEmpty)

    h.clock.autoAdvance = true
    #expect(await h.waitUntil { h.engine.confirms.isEmpty && h.deliverer.channelCalls.count == 1 })
    #expect(h.starter.children.isEmpty)
    let text = try #require(h.deliverer.channelCalls.first?["text"]?.string)
    #expect(text.contains("用户 10 分钟内没有回答"))
  }
}
