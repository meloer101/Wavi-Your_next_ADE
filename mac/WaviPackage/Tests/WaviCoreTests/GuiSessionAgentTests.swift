// GuiSession with the real protocol drivers (GuiDrivers.make) against the fake agents of src/main/gui/fixtures, run with
// node: one family per suite (stream-json = Claude, app-server = Codex, ACP = Grok, Pi RPC = Pi). Each starts, runs a
// turn, answers a permission (and Claude's question), interrupts a "slow" turn, resumes a conversation in a second
// session over the driver's resume path, wakes after an idle release, and ends with its process gone and the session
// freed. Ports the cases of src/main/gui/host.test.ts that need the real drivers and fit these steps. The agents get
// no hooks and no `--settings`; their HOME and config folders are a temporary folder.
import Darwin
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// The repository's src/main/gui/fixtures, from this file's place in it.
private let fixtures: String = {
  var url = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { url.deleteLastPathComponent() }
  return url.appendingPathComponent("src/main/gui/fixtures").path
}()

/// `node` on the test's PATH, as an absolute path.
private let node: String? = {
  let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
  return path.split(separator: ":").map { "\($0)/node" }.first { FileManager.default.isExecutableFile(atPath: $0) }
}()

private func requireNode() throws -> String {
  guard let node else {
    Issue.record("node is not on PATH (\(ProcessInfo.processInfo.environment["PATH"] ?? "")): the fake agents need it")
    throw TimedOut()
  }
  return node
}

private let fakes: [CliAgent: String] = [
  .claude: "fake-claude.mjs", .codex: "fake-codex.mjs", .grok: "fake-acp.mjs", .pi: "fake-pi.mjs",
]

@MainActor
private final class AgentHarness {
  let agent: CliAgent
  let home: String
  /// This harness made `home` (a resuming one shares its first one's) and removes it.
  private let ownsHome: Bool
  let node: String
  var status: [AgentEvent] = []
  var ended = 0
  var released = 0
  var prepared: [(launch: GuiLaunch, resume: String?, args: [String])] = []
  var pids: [pid_t] = []
  var session: GuiSession?

  init(
    _ agent: CliAgent, home: String? = nil, idleReleaseMs: Int = GuiSession.idleReleaseMs,
    _ extra: (inout GuiLaunch) -> Void = { _ in }
  ) throws {
    self.agent = agent
    node = try requireNode()
    ownsHome = home == nil
    if let home {
      self.home = home
    } else {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-gui-\(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      // The agent's cwd as the agent sees it (/private/var, not /var).
      self.home = dir.resolvingSymlinksInPath().path
    }
    var launch = GuiLaunch(sessionId: "s-\(agent.rawValue)", cwd: self.home, agent: agent)
    extra(&launch)
    session = GuiSession(launch: launch, deps: deps(idleReleaseMs))
  }

  deinit { if ownsHome { try? FileManager.default.removeItem(atPath: home) } }

  /// A second session on this one's folder (the same transcripts), e.g. resuming its conversation.
  func next(_ extra: (inout GuiLaunch) -> Void) throws -> AgentHarness {
    try AgentHarness(agent, home: home, extra)
  }

  private func deps(_ idleReleaseMs: Int) -> GuiSessionDeps {
    let agent = agent
    return GuiSessionDeps(
      prepare: { [unowned self] launch, resume in
        let input = GuiArgvInput(agent: launch.agent, realCwd: launch.cwd, launch: launch, resume: resume)
        let args = Array((GuiLaunchCommand.argv(input) ?? []).dropFirst())
        self.prepared.append((launch, resume, args))
        let fixture = fakes[launch.agent]!
        let env = [
          "PATH": "\((self.node as NSString).deletingLastPathComponent):/usr/bin:/bin", "HOME": self.home,
          "CLAUDE_CONFIG_DIR": self.home + "/.claude", "CODEX_HOME": self.home + "/.codex",
          "PI_CODING_AGENT_DIR": self.home + "/.pi",
        ]
        return PreparedLaunch(command: self.node, args: [fixtures + "/" + fixture] + args, env: env, binary: fixture)
      },
      makeDriver: { _, io, options, schedule in
        GuiDrivers.make(agent: agent, io: io, options: options, schedule: schedule, env: [:])
      },
      status: { [unowned self] in self.status += $0 },
      clientVersion: "0.0.0-test", lang: .zh,
      makeTransport: { [unowned self] prepared, cwd, handlers in
        let transport = try GuiSessionDeps.spawn(prepared, cwd: cwd, handlers: handlers)
        if let process = transport as? AgentProcess { self.pids.append(process.pid) }
        return transport
      },
      ended: { [unowned self] in self.ended += 1 },
      released: { [unowned self] in self.released += 1 },
      idleReleaseMs: idleReleaseMs, batchMs: 5)
  }

  var s: GuiSession { session! }
  var state: GuiState {
    s.flush()
    return s.state
  }

  var texts: [String] {
    state.items.compactMap {
      switch $0 {
      case .user(let u): "user:\(u.text)"
      case .text(let t): "text:\(t.text)"
      default: nil
      }
    }
  }

  var systemTexts: [String] {
    state.items.compactMap { if case .system(let s) = $0 { s.text } else { nil } }
  }

  var tools: [ChatTool] { state.items.compactMap { if case .tool(let t) = $0 { t } else { nil } } }

  func ready() async throws {
    guard case .ok = await s.start() else {
      Issue.record("start failed: \(String(describing: s.failure))")
      throw TimedOut()
    }
    do {
      try await until { self.s.phase == .ready && !self.state.config.isEmpty }
    } catch {
      Issue.record("not ready: \(s.phase), failure \(String(describing: s.failure)), args \(prepared.last?.args ?? [])")
      throw error
    }
  }

  /// Sends and waits until the turn is over with `reply` among the texts.
  func turn(_ text: String, reply: String) async throws {
    #expect(await s.send(text) == .ok(queued: false))
    try await until { self.texts.contains(reply) && !self.state.busy }
  }

  /// The one open permission prompt.
  func permission() async throws -> GuiPermissionPrompt {
    try await until { self.state.prompts.count == 1 }
    guard case .permission(let prompt) = state.prompts[0] else {
      Issue.record("not a permission: \(state.prompts[0])")
      throw TimedOut()
    }
    return prompt
  }

  func allow(_ prompt: GuiPermissionPrompt) {
    let option = prompt.options.first { $0.kind == .allowOnce } ?? prompt.options[0]
    #expect(s.answer(.permission(id: prompt.id, optionId: option.id, message: nil)))
  }

  /// "slow": the turn streams until it is interrupted.
  func interruptSlowTurn() async throws {
    #expect(await s.send("slow") == .ok(queued: false))
    try await until { self.state.busy && self.state.live != nil }
    #expect(s.interrupt())
    try await until { !self.state.busy }
  }

  /// `end`: the process is gone, nothing holds the session or its driver.
  func endAndFree() async throws {
    let pids = self.pids
    weak let weakSession = session
    await s.end()
    #expect(s.phase == .ended)
    session = nil
    try await until { weakSession == nil }
    try await until { pids.allSatisfy { Darwin.kill($0, 0) == -1 && errno == ESRCH } }
  }
}

extension AgentEvent {
  fileprivate var isStop: Bool { if case .stop = self { true } else { false } }
}

// MARK: - stream-json (Claude)

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GuiSessionClaudeTests {
  @Test func runsTurnsAnswersAPermissionAndAQuestionAndEnds() async throws {
    let h = try AgentHarness(.claude)
    try await h.ready()
    #expect(h.state.commands.map(\.name) == ["review", "research"])
    #expect(h.state.config.first { $0.id == "effort" }?.current == "max")
    // No hooks file: the agent's argv names nothing outside the temporary folder.
    #expect(!h.prepared[0].args.contains("--settings"))

    try await h.turn("hello", reply: "text:Hello: hello")
    #expect(h.texts == ["user:hello", "text:Hello: hello"])
    // The conversation id comes with the turn's init; Claude's own hooks carry its status, the session only says it
    // started (again, with the id).
    #expect(h.s.agentSessionId == "fake-claude-session")
    #expect(h.status == [.sessionStart(agentSessionId: nil), .sessionStart(agentSessionId: "fake-claude-session")])

    #expect(await h.s.send("please write") == .ok(queued: false))
    let prompt = try await h.permission()
    #expect(prompt.tool == "Write" && prompt.detail == "a.txt")
    #expect(prompt.options.map(\.id) == ["reject_once", "allow_always", "allow_once"])
    h.allow(prompt)
    #expect(!h.s.answer(.permission(id: prompt.id, optionId: "allow_once", message: nil)))
    try await until { h.texts.contains("text:Wrote it") && !h.state.busy }
    #expect(h.tools.last?.name == "Write" && h.tools.last?.state == .ok)

    #expect(await h.s.send("ask me") == .ok(queued: false))
    try await until { h.state.prompts.count == 1 }
    guard case .question(let id, let questions) = h.state.prompts[0] else {
      Issue.record("not a question: \(h.state.prompts[0])")
      return
    }
    #expect(questions.map(\.question) == ["用哪个数据库", "要哪些检查"])
    var answers = JSRecord<String>()
    answers["用哪个数据库"] = "Postgres"
    #expect(h.s.answer(.question(id: id, answers: answers)))
    try await until { h.state.prompts.isEmpty && !h.state.busy }

    try await h.endAndFree()
    #expect(h.ended == 1)
  }

  @Test func interruptsASlowTurnAndReportsItsStop() async throws {
    let h = try AgentHarness(.claude)
    try await h.ready()
    try await h.interruptSlowTurn()
    // Its hooks send no Stop for an interrupted turn: the session ends it.
    #expect(h.status.last == .stop(message: nil, workflows: nil))
    try await h.turn("after", reply: "text:Hello: after")
    try await h.endAndFree()
  }

  @Test func aSecondSessionResumesTheConversation() async throws {
    let first = try AgentHarness(.claude)
    try await first.ready()
    try await first.turn("hello", reply: "text:Hello: hello")
    let id = try #require(first.s.agentSessionId)
    try await first.endAndFree()

    let second = try first.next { $0.resumeAgentSessionId = id }
    try await second.ready()
    #expect(second.prepared[0].resume == id)
    #expect(second.prepared[0].args.split(separator: "--resume").count == 2)
    #expect(second.s.agentSessionId == id)
    try await second.turn("again", reply: "text:Hello: again")
    // The transcript the fake writes under CLAUDE_CONFIG_DIR holds both runs' messages.
    let transcripts = try FileManager.default.subpathsOfDirectory(atPath: second.home + "/.claude/projects")
    #expect(transcripts.contains { $0.hasSuffix("fake-claude-session.jsonl") })
    try await second.endAndFree()
  }

  @Test func wakesAfterTheIdleReleaseOnTheSameConversation() async throws {
    let h = try AgentHarness(.claude, idleReleaseMs: 300)
    try await h.ready()
    try await h.turn("hello", reply: "text:Hello: hello")
    try await until { h.s.phase == .released }
    #expect(h.released == 1)
    #expect(h.ended == 0)
    try await h.turn("again", reply: "text:Hello: again")
    #expect(h.prepared.count == 2)
    #expect(h.prepared[1].resume == "fake-claude-session")
    #expect(h.texts == ["user:hello", "text:Hello: hello", "user:again", "text:Hello: again"])
    try await h.endAndFree()
  }
}

// MARK: - app-server (Codex)

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GuiSessionCodexTests {
  @Test func startsAThreadAnswersAnApprovalInterruptsAndEnds() async throws {
    let h = try AgentHarness(.codex)
    try await h.ready()
    #expect(h.s.agentSessionId == "thr-new")
    // gpt-a has the priority tier: 快速 (Figma 65).
    #expect(
      h.state.config.map { "\($0.id)=\($0.current)" } == [
        "model=gpt-a", "effort=low", "permission=accept-edits", "fast=off",
      ])
    #expect(await h.s.send("go") == .ok(queued: false))
    let prompt = try await h.permission()
    #expect(prompt.tool == "Bash" && prompt.detail == "ls")
    #expect(h.s.answer(.permission(id: prompt.id, optionId: "accept", message: nil)))
    try await until { !h.state.busy && h.texts.contains { $0.hasPrefix("text:Done") } }
    #expect(
      h.texts.last
        == #"text:Done ({"turnId":"turn-1","model":"gpt-a","effort":"low","approvalPolicy":"on-request","approvalsReviewer":null})"#
    )
    // Codex has no hooks in a GUI session: its status comes from the stream.
    #expect(h.status.prefix(4).map(\.label) == ["sessionStart", "promptSubmit", "toolStart", "permissionRequest"])
    #expect(h.status.last?.isStop == true)

    try await h.interruptSlowTurn()
    #expect(h.systemTexts.last == "已中断")
    try await h.endAndFree()
    #expect(h.ended == 1)
  }

  @Test func aSecondSessionResumesTheThread() async throws {
    let first = try AgentHarness(.codex)
    try await first.ready()
    let id = try #require(first.s.agentSessionId)
    try await first.endAndFree()

    let second = try first.next { $0.resumeAgentSessionId = id }
    try await second.ready()
    #expect(second.s.agentSessionId == id)
    #expect(second.status.first == .sessionStart(agentSessionId: id))
    // A thread named earlier gives the session its title (thread/resume's answer, PRD F2).
    let named = try first.next { $0.resumeAgentSessionId = "thr-named" }
    try await named.ready()
    #expect(named.s.title == "Named earlier")
    try await second.endAndFree()
    try await named.endAndFree()
  }

  @Test func wakesAfterTheIdleReleaseOnTheSameThread() async throws {
    let h = try AgentHarness(.codex, idleReleaseMs: 300)
    try await h.ready()
    try await until { h.s.phase == .released }
    #expect(await h.s.send("go") == .ok(queued: false))
    #expect(h.prepared.count == 2)
    #expect(h.prepared[1].launch.resumeAgentSessionId == "thr-new")
    let prompt = try await h.permission()
    h.allow(prompt)
    try await until { !h.state.busy && h.texts.contains { $0.hasPrefix("text:Done") } }
    #expect(h.s.agentSessionId == "thr-new")
    try await h.endAndFree()
  }
}

// MARK: - ACP (Grok)

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GuiSessionAcpTests {
  @Test func handshakesAnswersAPermissionRefusesInterruptsAndEnds() async throws {
    let h = try AgentHarness(.grok)
    try await h.ready()
    #expect(h.s.agentSessionId == "acp-session-1")
    #expect(h.state.commands.map(\.name) == ["plan"])
    #expect(await h.s.send("go") == .ok(queued: false))
    let prompt = try await h.permission()
    #expect(prompt.tool == "Bash" && prompt.detail == "ls")
    #expect(prompt.options.map(\.id) == ["no", "yes"])
    #expect(h.s.answer(.permission(id: prompt.id, optionId: "yes", message: nil)))
    try await until { !h.state.busy }
    #expect(h.texts == ["user:go", "text:Hi there (m1, agent)"])
    #expect(h.tools.last?.state == .ok && h.tools.last?.output == "a.txt")

    // The driver names the agent by its label (Grok, not grok).
    #expect(await h.s.send("refuse this") == .ok(queued: false))
    try await until { if case .stopFailure = h.status.last { true } else { false } }
    #expect(h.status.last == .stopFailure(message: "Grok 拒绝了这个请求", reason: nil))

    #expect(await h.s.setConfig("model", value: "m2"))
    try await h.interruptSlowTurn()
    #expect(h.systemTexts.last == "已中断")
    #expect(h.texts.last == "text:Hi there (m2, agent)")
    try await h.endAndFree()
    #expect(h.ended == 1)
  }

  @Test func aSecondSessionLoadsTheConversationWhichIsReplayed() async throws {
    let first = try AgentHarness(.grok)
    try await first.ready()
    let id = try #require(first.s.agentSessionId)
    try await first.endAndFree()

    let second = try first.next { $0.resumeAgentSessionId = id }
    try await second.ready()
    try await until { second.texts == ["user:earlier question", "text:earlier answer"] }
    #expect(second.s.agentSessionId == id)
    #expect(second.status.first == .sessionStart(agentSessionId: id))
    try await second.endAndFree()
  }

  @Test func wakesAfterTheIdleReleaseAndReplaysTheConversation() async throws {
    let h = try AgentHarness(.grok, idleReleaseMs: 300)
    try await h.ready()
    try await until { h.s.phase == .released }
    #expect(await h.s.send("hello") == .ok(queued: false))
    #expect(h.prepared[1].launch.resumeAgentSessionId == "acp-session-1")
    h.allow(try await h.permission())
    try await until { !h.state.busy && h.texts.last == "text:Hi there (m1, agent)" }
    // session/load replayed the conversation before the new turn.
    #expect(h.texts.prefix(2) == ["user:earlier question", "text:earlier answer"])
    try await h.endAndFree()
  }
}

// MARK: - Pi RPC

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GuiSessionPiTests {
  @Test func streamsATurnAsksBeforeBashInterruptsAndEnds() async throws {
    let h = try AgentHarness(.pi)
    try await h.ready()
    #expect(h.s.agentSessionId == "fake-pi-session")
    #expect(
      h.state.config.map { "\($0.id)=\($0.current)" } == [
        "model=deepseek/deepseek-v4-flash", "effort=high", "permission=ask",
      ])
    try await h.turn("hello", reply: "text:Hello: hello (deepseek-v4-flash, high)")

    #expect(await h.s.send("bash please") == .ok(queued: false))
    let prompt = try await h.permission()
    #expect(prompt.tool == "Bash" && prompt.detail == "ls")
    h.allow(prompt)
    try await until { !h.state.busy }
    #expect(h.tools.last?.name == "Bash" && h.tools.last?.state == .ok && h.tools.last?.output == "a.txt")

    try await h.interruptSlowTurn()
    #expect(h.systemTexts.last == "已中断")
    try await h.endAndFree()
    #expect(h.ended == 1)
  }

  @Test func aSecondSessionResumesWithItsSessionId() async throws {
    let first = try AgentHarness(.pi) { $0.model = "deepseek/deepseek-v4-pro" }
    try await first.ready()
    try await first.endAndFree()

    let second = try first.next {
      $0.resumeAgentSessionId = "pi-earlier"
      $0.effort = "max"
    }
    try await second.ready()
    #expect(second.prepared[0].args.contains("--session-id"))
    #expect(second.s.agentSessionId == "pi-earlier")
    try await second.turn("again", reply: "text:Hello: again (deepseek-v4-flash, max)")
    try await second.endAndFree()
  }

  @Test func wakesAfterTheIdleReleaseOnTheSameConversation() async throws {
    let h = try AgentHarness(.pi, idleReleaseMs: 300)
    try await h.ready()
    try await h.turn("hello", reply: "text:Hello: hello (deepseek-v4-flash, high)")
    try await until { h.s.phase == .released }
    try await h.turn("again", reply: "text:Hello: again (deepseek-v4-flash, high)")
    #expect(h.prepared.count == 2)
    #expect(h.prepared[1].args.contains("fake-pi-session"))
    #expect(h.texts.count == 4)
    try await h.endAndFree()
  }
}

extension AgentEvent {
  fileprivate var label: String {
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
