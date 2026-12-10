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
  /// What each reattach handed `adopted`.
  var adopted: [[HookJournalEntry]] = []
  var session: GuiSession?
  /// The pty daemon's pipe sessions, when the agent runs there.
  private let link: (@MainActor () -> PipeLink)?

  init(
    _ agent: CliAgent, home: String? = nil, idleReleaseMs: Int = GuiSession.idleReleaseMs,
    _ extra: (inout GuiLaunch) -> Void = { _ in }, link: (@MainActor () -> PipeLink)? = nil
  ) throws {
    self.agent = agent
    self.link = link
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
  func next(_ extra: (inout GuiLaunch) -> Void, link: (@MainActor () -> PipeLink)? = nil) throws -> AgentHarness {
    try AgentHarness(agent, home: home, extra, link: link)
  }

  private func deps(_ idleReleaseMs: Int) -> GuiSessionDeps {
    let agent = agent
    // The transcripts the fakes write under this home, read the way the app reads the real ones.
    let transcripts = GuiTranscripts(
      dirs: GuiHistoryPaths.defaultAgentDataDirs(
        env: ["CLAUDE_CONFIG_DIR": home + "/.claude", "CODEX_HOME": home + "/.codex"], home: home),
      piSessionsDir: GuiHistoryPaths.piSessionsDir(env: ["PI_CODING_AGENT_DIR": home + "/.pi"], home: home), lang: .zh)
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
      link: link, adopted: { [unowned self] in self.adopted.append($0) },
      ended: { [unowned self] in self.ended += 1 },
      released: { [unowned self] in self.released += 1 },
      history: { await transcripts.history($0, cwd: $1, agentSessionId: $2) },
      resumePoint: { await transcripts.resumePoint($0, cwd: $1, agentSessionId: $2, messageId: $3) },
      branches: { await transcripts.branches($0, cwd: $1, agentSessionId: $2) },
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
    // The earlier conversation comes from the transcript.
    #expect(second.texts == ["user:hello", "text:Hello: hello"])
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

// MARK: - Editing and 回退 (Claude, from the transcript the fake writes)

private func chatTexts(_ items: [ChatItem]) -> [String] {
  items.compactMap {
    switch $0 {
    case .user(let u): "user:\(u.text)"
    case .text(let t): "text:\(t.text)"
    default: nil
    }
  }
}

extension GuiOpenResult {
  fileprivate var isOk: Bool { if case .ok = self { true } else { false } }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GuiSessionEditTests {
  private func userId(_ h: AgentHarness, _ text: String) throws -> String {
    try #require(
      h.state.items.lazy.compactMap { if case .user(let u) = $0, u.text == text { u.id } else { nil } }.first)
  }

  private func twoTurns() async throws -> AgentHarness {
    let h = try AgentHarness(.claude)
    try await h.ready()
    try await h.turn("first", reply: "text:Hello: first")
    try await h.turn("second", reply: "text:Hello: second")
    return h
  }

  @Test func editsAnEarlierMessageAndKeepsItsEarlierVersionAsABranch() async throws {
    let h = try await twoTurns()
    let second = try userId(h, "second")
    #expect(await h.s.branches() == [])
    #expect(await h.s.edit(second, text: "second, edited").isOk)
    try await until { h.texts.contains("text:Hello: second, edited") && !h.state.busy }
    #expect(h.texts == ["user:first", "text:Hello: first", "user:second, edited", "text:Hello: second, edited"])
    let last = try #require(h.prepared.last)
    #expect(h.prepared.count == 2)
    #expect(last.launch.resumeAgentSessionId == "fake-claude-session")
    #expect(last.launch.initialPrompt == "second, edited")
    let at = try #require(last.launch.resumeAt)
    #expect(last.args.split(separator: "--resume-session-at").count == 2 && last.args.contains(at))
    // The shorter conversation's context is not the longer one's: unknown until its next reply.
    #expect(h.status.contains(.context(nil)))
    // The edited message's earlier version, read back from the transcript.
    let edited = try userId(h, "second, edited")
    let branches = await h.s.branches()
    #expect(branches.map(\.messageId) == [edited])
    #expect(branches.first.map { $0.older.map(chatTexts) } == [["user:second", "text:Hello: second"]])
    try await h.endAndFree()

    // The next app run draws only the current branch of the conversation.
    let next = try h.next { $0.resumeAgentSessionId = "fake-claude-session" }
    try await next.ready()
    #expect(next.texts == ["user:first", "text:Hello: first", "user:second, edited", "text:Hello: second, edited"])
    #expect(await next.s.branches().map(\.messageId) == [edited])
    try await next.endAndFree()
  }

  @Test func editingTheFirstMessageStartsANewConversation() async throws {
    let h = try AgentHarness(.claude)
    try await h.ready()
    try await h.turn("only", reply: "text:Hello: only")
    #expect(await h.s.edit(try userId(h, "only"), text: "again").isOk)
    try await until { h.texts.contains("text:Hello: again") && !h.state.busy }
    #expect(h.texts == ["user:again", "text:Hello: again"])
    #expect(h.prepared.last?.launch.resumeAgentSessionId == nil)
    #expect(h.prepared.last?.resume == nil)
    try await h.endAndFree()
  }

  @Test func rewindsTheCodeAloneThenTheCodeAndTheConversation() async throws {
    let h = try await twoTurns()
    let second = try userId(h, "second")
    #expect(await h.s.rewindInfo(second) == GuiRewindInfo(conversation: true, files: 1))
    #expect(await h.s.rewindInfo("nope") == GuiRewindInfo(conversation: false, files: nil))
    // The code alone: the conversation stays as it is.
    #expect(await h.s.rewind(second, scope: .code).isOk)
    #expect(h.texts == ["user:first", "text:Hello: first", "user:second", "text:Hello: second"])
    #expect(h.prepared.count == 1)
    // Both: the agent restarts at the message before it, and nothing is sent in its place.
    #expect(await h.s.rewind(second, scope: .both).isOk)
    #expect(h.texts == ["user:first", "text:Hello: first"])
    #expect(h.prepared.count == 2)
    #expect(h.prepared.last?.launch.resumeAt != nil)
    #expect(h.prepared.last?.launch.initialPrompt == nil)
    try await until { h.s.phase == .ready }
    try await h.turn("third", reply: "text:Hello: third")
    #expect(h.texts == ["user:first", "text:Hello: first", "user:third", "text:Hello: third"])
    try await h.endAndFree()
  }

  @Test func refusesWhileATurnRunsForAnUnknownMessageAndWhenTheTranscriptLacksIt() async throws {
    let h = try AgentHarness(.claude)
    try await h.ready()
    #expect(await h.s.send("slow") == .ok(queued: false))
    try await until { h.state.busy && h.state.live != nil }
    let sent = try userId(h, "slow")
    #expect(await h.s.edit(sent, text: "x") == .failed(reason: GuiHostText.stopFirst(.zh)))
    #expect(h.s.interrupt())
    try await until { !h.state.busy }
    #expect(await h.s.edit("nope", text: "x") == .failed(reason: GuiHostText.noMessage(.zh)))
    try FileManager.default.removeItem(atPath: h.home + "/.claude/projects")
    #expect(await h.s.edit(sent, text: "x") == .failed(reason: GuiHostText.notInTranscript(.zh)))
    // Both: refused before any file is put back.
    #expect(await h.s.rewind(sent, scope: .both) == .failed(reason: GuiHostText.notInTranscript(.zh)))
    #expect(h.prepared.count == 1)
    #expect(h.s.phase == .ready)
    try await h.endAndFree()
  }

  @Test func theRewindMenuDoesNotWakeAReleasedAgent() async throws {
    let h = try AgentHarness(.claude, idleReleaseMs: 300)
    try await h.ready()
    try await h.turn("hello", reply: "text:Hello: hello")
    try await until { h.s.phase == .released }
    #expect(await h.s.rewindInfo(try userId(h, "hello")) == GuiRewindInfo(conversation: true, files: nil))
    #expect(h.prepared.count == 1)
    #expect(h.s.phase == .released)
    try await h.endAndFree()
  }

  @Test func otherAgentsCannotEditOrRewindTheConversation() async throws {
    let h = try AgentHarness(.codex)
    try await h.ready()
    #expect(await h.s.send("go") == .ok(queued: false))
    h.allow(try await h.permission())
    try await until { !h.state.busy && h.texts.contains { $0.hasPrefix("text:Done") } }
    let hello = try userId(h, "go")
    #expect(await h.s.edit(hello, text: "x") == .failed(reason: GuiHostText.cantEdit(.zh)))
    #expect(await h.s.rewindInfo(hello) == GuiRewindInfo(conversation: false, files: nil))
    #expect(await h.s.branches() == [])
    #expect(h.prepared.count == 1)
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

// MARK: - In the pty daemon

private final class DaemonMarker {}

/// A WaviDaemon (built next to this test bundle) in a temporary profile, never the user's.
@MainActor
private final class PipeDaemon {
  let root: String
  let location: DaemonLocation
  let executable: String
  private(set) var terminals: DaemonTerminals?

  init() {
    root =
      FileManager.default.temporaryDirectory.appendingPathComponent("wavi-ptyd-\(UUID().uuidString.prefix(8))").path
    location = DaemonLocation(profile: root)
    executable =
      Bundle(for: DaemonMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent(
        "WaviDaemon"
      ).path
  }

  /// A new app-side connection (the app starting).
  func connect() async throws -> DaemonTerminals {
    let connection = try await DaemonLauncher.open(location, executable: executable, log: { _ in })
    let terminals = DaemonTerminals(connection: connection)
    self.terminals = terminals
    return terminals
  }

  /// Hangs up as the app does when it quits; the sessions keep running.
  func disconnect() {
    terminals?.connection.close()
    terminals = nil
  }

  func stop() async {
    if terminals == nil { _ = try? await connect() }
    await terminals?.connection.shutdown(killSessions: true)
    try? FileManager.default.removeItem(atPath: root)
    let socketDir = (location.socketPath as NSString).deletingLastPathComponent
    if socketDir != location.dir { try? FileManager.default.removeItem(atPath: socketDir) }
  }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GuiSessionDaemonTests {
  /// The app quits in the middle of a turn: the agent goes on in the daemon, and the next app's session reattaches,
  /// replays the conversation (without the prompt answered before) and finishes the turn.
  @Test func aTurnOutlivesTheAppAndTheNextAppFinishesIt() async throws {
    let daemon = PipeDaemon()
    do {
      try await turnOutlivesTheApp(daemon)
    } catch {
      await daemon.stop()
      throw error
    }
    await daemon.stop()
  }

  private func turnOutlivesTheApp(_ daemon: PipeDaemon) async throws {
    let first = try await daemon.connect()
    #expect(first.pipes.durable)
    let h = try AgentHarness(.claude, link: { first.pipes })
    try await h.ready()
    #expect(await h.s.send("ask me") == .ok(queued: false))
    try await until { h.state.prompts.count == 1 }
    guard case .question(let askId, _) = h.state.prompts[0] else {
      Issue.record("not a question: \(h.state.prompts[0])")
      return
    }
    var answers = JSRecord<String>()
    answers["用哪个数据库"] = "Postgres"
    #expect(h.s.answer(.question(id: askId, answers: answers)))
    try await until { h.state.prompts.isEmpty && !h.state.busy }
    #expect(await h.s.send("please write") == .ok(queued: false))
    _ = try await h.permission()
    let before = h.texts
    daemon.disconnect()

    let second = try await daemon.connect()
    #expect(second.held.contains { $0.id == "s-claude" && $0.pipe == true && $0.exit == nil })
    let h2 = try h.next({ $0.resumeAgentSessionId = h.s.agentSessionId }, link: { second.pipes })
    guard case .ok(_, exited: false) = await h2.s.start() else {
      Issue.record("reattach failed: \(String(describing: h2.s.failure))")
      return
    }
    // Nothing was spawned: the daemon's process took the session back.
    #expect(h2.prepared.isEmpty)
    #expect(h2.adopted.count == 1)
    #expect(h2.texts == before)
    #expect(h2.state.busy)
    // The question answered before the app quit is not asked again; the open Write is.
    let prompt = try await h2.permission()
    #expect(prompt.tool == "Write")
    try await until { h2.s.phase == .ready }
    h2.allow(prompt)
    try await until { h2.texts.contains("text:Wrote it") && !h2.state.busy }
    try await h2.turn("after", reply: "text:Hello: after")
    await h2.s.end()
    #expect(h2.s.phase == .ended)
    #expect(await second.pipes.list().isEmpty)
    withExtendedLifetime(h) {}
  }

  /// Every protocol: a streaming turn goes on while no app is attached; the next app reattaches mid-turn, interrupts
  /// it and runs another.
  @Test(arguments: [CliAgent.claude, .codex, .grok, .pi])
  func aStreamingTurnIsTakenBackMidway(_ agent: CliAgent) async throws {
    let daemon = PipeDaemon()
    do {
      try await streamingTurnTakenBack(agent, daemon)
    } catch {
      await daemon.stop()
      throw error
    }
    await daemon.stop()
  }

  private func streamingTurnTakenBack(_ agent: CliAgent, _ daemon: PipeDaemon) async throws {
    let first = try await daemon.connect()
    let h = try AgentHarness(agent, link: { first.pipes })
    try await h.ready()
    #expect(await h.s.send("slow") == .ok(queued: false))
    try await until { h.state.busy && h.state.live != nil }
    let before = h.texts
    daemon.disconnect()

    let second = try await daemon.connect()
    let h2 = try h.next({ $0.resumeAgentSessionId = h.s.agentSessionId }, link: { second.pipes })
    guard case .ok(_, exited: false) = await h2.s.start() else {
      Issue.record("reattach failed: \(String(describing: h2.s.failure))")
      return
    }
    #expect(h2.prepared.isEmpty)
    #expect(h2.adopted.count == 1)
    // An ACP agent's stdout carries no row for the prompt the app sent (and its history is not read from a
    // transcript, as in the TS): its user row is not drawn again.
    #expect(h2.texts == (agent == .grok ? [] : before))
    #expect(h2.state.busy)
    try await until { h2.s.phase == .ready && h2.state.live != nil }
    #expect(h2.s.interrupt())
    try await until { !h2.state.busy }
    #expect(await h2.s.send("after") == .ok(queued: false))
    // Codex and ACP ask before the command every turn runs.
    var allowed: Set<String> = []
    try await until {
      if case .permission(let prompt)? = h2.state.prompts.first, allowed.insert(prompt.id).inserted { h2.allow(prompt) }
      return !h2.state.busy && h2.texts.last?.hasPrefix("text:") == true && h2.texts.contains("user:after")
    }
    await h2.s.end()
    #expect(await second.pipes.list().isEmpty)
    withExtendedLifetime(h) {}
  }
}
