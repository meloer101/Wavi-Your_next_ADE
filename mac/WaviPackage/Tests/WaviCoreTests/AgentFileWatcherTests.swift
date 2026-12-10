// The watchers of the agents' own files against src/main/hooks/agent-title.test.ts, subagents.test.ts and
// workflows.test.ts: real files in a temp folder laid out like Claude's projects folder (`<projects>/<slug>/<id>.jsonl`,
// its `subagents/` and `workflows/` folders) and Codex's home (`session_index.jsonl`), a manual clock and the relay's
// manual scheduler. Never the real ~/.claude or ~/.codex.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private func line(_ object: [(String, OrderedJSON)]) -> String { OrderedJSON.object(JSONObject(object)).stringify() }

/// A temp home with Claude's projects folder and Codex's home as each agent lays them out.
private final class AgentHome {
  let root: String
  let dirs: AgentDataDirs
  let transcript: String
  let sessionDir: String

  init() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-agent-files-\(UUID().uuidString)")
    root = try FileSystem.realPath(
      {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
      }())
    dirs = AgentDataDirs(
      claudeProjects: [NodePath.join(root, ".claude", "projects")], codexHome: NodePath.join(root, ".codex"))
    transcript = NodePath.join(dirs.claudeProjects[0], "-repo", "sess-1.jsonl")
    sessionDir = NodePath.join(dirs.claudeProjects[0], "-repo", "sess-1")
    try FileManager.default.createDirectory(atPath: dirs.codexHome, withIntermediateDirectories: true)
    try write(transcript, "")
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  func write(_ path: String, _ text: String) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  func append(_ path: String, _ text: String) throws {
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
    try handle.close()
  }

  func payload(_ extra: [String: JSONValue] = [:]) -> JSONValue {
    .object(extra.merging(["transcript_path": .string(transcript)]) { a, _ in a })
  }
}

@MainActor
@Suite struct AgentTitleWatcherTests {
  @Test func claudeLooksAgainAfterThePromptAndEmitsOnlyChanges() async throws {
    let home = try AgentHome()
    let scheduler = ManualScheduler()
    var sent: [String] = []
    let watcher = AgentTitleWatcher(dirs: home.dirs, scheduler: scheduler) { _, _, title in sent.append(title) }
    try home.write(home.transcript, line([("type", .string("ai-title")), ("aiTitle", .string("会话标题"))]) + "\n")
    watcher.observe("s1", agent: .claude, event: "UserPromptSubmit", payload: home.payload())
    // Unnamed: the first look is 1.5 s after the prompt.
    #expect(scheduler.live == 7)
    scheduler.advance(1_499)
    await watcher.settled()
    #expect(sent.isEmpty)
    scheduler.advance(1)
    await watcher.settled()
    #expect(sent == ["会话标题"])
    scheduler.advance(20_000)
    await watcher.settled()
    #expect(sent == ["会话标题"])
    // Named: a later prompt looks three times, a Stop once.
    watcher.observe("s1", agent: .claude, event: "UserPromptSubmit", payload: home.payload())
    #expect(scheduler.live == 3)
    watcher.observe("s1", agent: .claude, event: "Stop", payload: home.payload())
    #expect(scheduler.live == 1)
    try home.append(home.transcript, line([("type", .string("custom-title")), ("customTitle", .string("新名字"))]))
    scheduler.advance(0)
    await watcher.settled()
    #expect(sent == ["会话标题", "新名字"])
  }

  @Test func aTurnThatEndsBeforeTheTitleStillGetsIt() async throws {
    let home = try AgentHome()
    let scheduler = ManualScheduler()
    var sent: [String] = []
    let watcher = AgentTitleWatcher(dirs: home.dirs, scheduler: scheduler) { _, _, title in sent.append(title) }
    watcher.observe("s1", agent: .claude, event: "UserPromptSubmit", payload: home.payload())
    watcher.observe("s1", agent: .claude, event: "Stop", payload: home.payload())
    #expect(scheduler.live == 3)
    scheduler.advance(0)
    await watcher.settled()
    #expect(sent.isEmpty)
    try home.write(home.transcript, line([("type", .string("ai-title")), ("aiTitle", .string("会话标题"))]))
    scheduler.advance(3_000)
    await watcher.settled()
    #expect(sent == ["会话标题"])
  }

  @Test func neverReadsATranscriptOutsideClaudesProjects() async throws {
    let home = try AgentHome()
    let outside = NodePath.join(home.root, "elsewhere", "t.jsonl")
    try home.write(outside, line([("type", .string("ai-title")), ("aiTitle", .string("secret"))]))
    let scheduler = ManualScheduler()
    var sent: [String] = []
    let watcher = AgentTitleWatcher(dirs: home.dirs, scheduler: scheduler) { _, _, title in sent.append(title) }
    watcher.observe("s1", agent: .claude, event: "Stop", payload: .object(["transcript_path": .string(outside)]))
    scheduler.advance(60_000)
    await watcher.settled()
    #expect(sent.isEmpty)
  }

  @Test func codexReadsTheSessionIndexByTheHooksSessionId() async throws {
    let home = try AgentHome()
    let thread = "01a14f0b-cdfa-7870-bb4c-f75f727cb4ae"
    try home.write(
      NodePath.join(home.dirs.codexHome, "session_index.jsonl"),
      [
        line([("id", .string(thread)), ("thread_name", .string("梳理会话标题思路"))]),
        line([("id", .string("other")), ("thread_name", .string("x"))]),
      ].joined(separator: "\n") + "\n")
    let scheduler = ManualScheduler()
    var sent: [(HookAgent, String)] = []
    let watcher = AgentTitleWatcher(dirs: home.dirs, scheduler: scheduler) { _, agent, title in
      sent.append((agent, title))
    }
    watcher.observe("s2", agent: .codex, event: "SessionStart", payload: .object(["session_id": .string(thread)]))
    watcher.observe("s2", agent: .codex, event: "Stop", payload: .object(["session_id": .string(thread)]))
    #expect(scheduler.live == 5)
    scheduler.advance(30_000)
    await watcher.settled()
    #expect(sent.map(\.0) == [.codex] && sent.map(\.1) == ["梳理会话标题思路"])
    // Agents the TS reads no title for are followed but never read.
    watcher.observe("s3", agent: .gemini, event: "Stop", payload: .object(["session_id": .string(thread)]))
    #expect(scheduler.live == 0)
  }

  @Test func forgetCancelsPendingLooksAndDropsLateAnswers() async throws {
    let home = try AgentHome()
    try home.write(home.transcript, line([("type", .string("ai-title")), ("aiTitle", .string("会话标题"))]))
    let scheduler = ManualScheduler()
    var sent: [String] = []
    let watcher = AgentTitleWatcher(dirs: home.dirs, scheduler: scheduler) { _, _, title in sent.append(title) }
    watcher.observe("s1", agent: .claude, event: "UserPromptSubmit", payload: home.payload())
    watcher.forget("s1")
    #expect(scheduler.live == 0)
    // A look already reading when the session goes is dropped.
    watcher.observe("s1", agent: .claude, event: "SessionStart", payload: home.payload())
    scheduler.advance(0)
    watcher.forget("s1")
    await watcher.settled()
    #expect(sent.isEmpty)
  }
}

private let meta = line([
  ("agentType", .string("Explore")), ("description", .string("Map ship/merge code paths")),
  ("requestShape", .string("background")),
])
private let assistant = line([
  ("type", .string("assistant")),
  ("message", .object(JSONObject([("role", .string("assistant")), ("model", .string("claude-fable-5-1"))]))),
])

@MainActor
private final class SubagentHarness {
  let home: AgentHome
  let scheduler = ManualScheduler()
  var now = 0.0
  var sent: [[SubagentInfo]] = []
  var watcher: SubagentWatcher!

  init() throws {
    home = try AgentHome()
    watcher = SubagentWatcher(
      dirs: home.dirs, scheduler: scheduler, now: { [unowned self] in self.now },
      isTeammate: { _, id in id.hasPrefix("amate-") }, emit: { [unowned self] _, _, items in self.sent.append(items) })
  }

  var dir: String { NodePath.join(home.sessionDir, "subagents") }

  func hook(_ event: String, _ extra: [String: JSONValue] = [:]) {
    watcher.observe("s1", agent: .claude, event: event, payload: home.payload(extra))
  }
}

@MainActor
@Suite struct SubagentWatcherTests {
  @Test func listsASubagentFromItsMetaAndDropsItAtSubagentStop() async throws {
    let h = try SubagentHarness()
    try h.home.write(NodePath.join(h.dir, "agent-ab1.meta.json"), meta)
    try h.home.write(NodePath.join(h.dir, "agent-ab1.jsonl"), assistant + "\n")
    h.hook("SessionStart")
    #expect(h.sent == [[]])
    h.hook("PreToolUse", ["agent_id": .string("ab1"), "tool_name": .string("Grep")])
    // A second hook while the first read runs starts no second read.
    h.hook("PostToolUse", ["agent_id": .string("ab1"), "tool_name": .string("Grep")])
    await h.watcher.settled()
    #expect(h.sent.last == [SubagentInfo(id: "ab1", title: "Map ship/merge code paths", model: "Fable 5.1")])
    #expect(h.sent.count == 2)
    h.hook("SubagentStop", ["agent_id": .string("ab1")])
    #expect(h.sent.last == [])
    // A late PostToolUse of a stopped subagent does not bring it back.
    h.hook("PostToolUse", ["agent_id": .string("ab1"), "tool_name": .string("Grep")])
    await h.watcher.settled()
    #expect(h.sent.last == [])
    // Codex and other agents are not followed.
    h.watcher.observe("s9", agent: .codex, event: "SessionStart", payload: .object([:]))
    #expect(h.sent.count == 3)
  }

  @Test func neverListsATeammateOrAWorkflowAgent() async throws {
    let h = try SubagentHarness()
    let teammate = line([
      ("agentType", .string("coder")), ("name", .string("coder")), ("taskKind", .string("in_process_teammate")),
    ])
    try h.home.write(NodePath.join(h.dir, "agent-acoder-1.meta.json"), teammate)
    try h.home.write(NodePath.join(h.dir, "agent-amate-1.meta.json"), meta)
    h.hook("SessionStart")
    h.hook("SubagentStart", ["agent_id": .string("acoder-1"), "agent_type": .string("coder")])
    h.hook("PreToolUse", ["agent_id": .string("amate-1"), "tool_name": .string("Grep")])
    h.hook("PreToolUse", ["agent_id": .string("awf-1"), "agent_type": .string("workflow-subagent")])
    await h.watcher.settled()
    h.hook("SubagentStop", ["agent_id": .string("acoder-1")])
    h.hook("SubagentStart", ["agent_id": .string("acoder-1"), "agent_type": .string("coder")])
    await h.watcher.settled()
    #expect(h.sent.allSatisfy { $0.isEmpty })
  }

  @Test func forgettingTheSessionCancelsTheReadScheduledAgain() async throws {
    let h = try SubagentHarness()
    h.hook("SessionStart")
    h.hook("PreToolUse", ["agent_id": .string("ab1"), "tool_name": .string("Grep")])
    await h.watcher.settled()
    #expect(h.scheduler.live == 1)
    h.watcher.forget("s1")
    #expect(h.scheduler.live == 0)
  }

  @Test func readsAgainOnItsOwnWhileTheMetaIsMissing() async throws {
    let h = try SubagentHarness()
    h.hook("SessionStart")
    h.hook("PreToolUse", ["agent_id": .string("ab1"), "tool_name": .string("Grep")])
    await h.watcher.settled()
    #expect(h.sent == [[]])
    #expect(h.scheduler.live == 1)
    try h.home.write(NodePath.join(h.dir, "agent-ab1.meta.json"), meta)
    try h.home.write(NodePath.join(h.dir, "agent-ab1.jsonl"), assistant)
    h.now += 2_000
    h.scheduler.advance(2_000)
    await h.watcher.settled()
    #expect(h.sent.last == [SubagentInfo(id: "ab1", title: "Map ship/merge code paths", model: "Fable 5.1")])
    // A foreground subagent is gone at the turn's end; a background one stays.
    h.hook("Stop")
    #expect(h.sent.last?.count == 1)
  }

  @Test func aSubagentsOwnTranscriptDoesNotMoveTheFolder() async throws {
    let h = try SubagentHarness()
    try h.home.write(NodePath.join(h.dir, "agent-ab1.meta.json"), meta)
    h.hook("SessionStart")
    h.watcher.observe(
      "s1", agent: .claude, event: "PreToolUse",
      payload: .object([
        "transcript_path": .string(NodePath.join(h.dir, "agent-ab1.jsonl")), "agent_id": .string("ab1"),
      ]))
    await h.watcher.settled()
    #expect(h.sent.last?.map(\.title) == ["Map ship/merge code paths"])
  }
}

private let script =
  "export const meta = { name: 'auth', phases: [{ title: '调研' }, { title: '改写' }] }\nphase('调研')"

private func started(_ key: String, _ id: String, _ label: String, _ phase: String) -> String {
  line([
    ("type", .string("started")), ("key", .string(key)), ("agentId", .string(id)), ("label", .string(label)),
    ("phase", .string(phase)),
  ])
}

@MainActor
private final class WorkflowHarness {
  let home: AgentHome
  let scheduler = ManualScheduler()
  var now = 0.0
  var sent: [[WorkflowRun]] = []
  var watcher: WorkflowWatcher!

  init() throws {
    home = try AgentHome()
    watcher = WorkflowWatcher(
      dirs: home.dirs, scheduler: scheduler, now: { [unowned self] in self.now }, skip: { $0 == "gui" },
      emit: { [unowned self] _, _, runs in self.sent.append(runs) })
  }

  var runDir: String { NodePath.join(home.sessionDir, "subagents", "workflows", "wf_abcdef12") }
  var journal: String { NodePath.join(runDir, "journal.jsonl") }
  var snapshot: String { NodePath.join(home.sessionDir, "workflows", "wf_abcdef12.json") }

  var launch: [String: JSONValue] {
    [
      "tool_name": .string("Workflow"), "tool_use_id": .string("toolu_1"),
      "tool_input": .object(["script": .string(script)]),
      "tool_response": .object([
        "status": .string("async_launched"), "taskId": .string("w1"), "workflowName": .string("auth"),
        "runId": .string("wf_abcdef12"),
      ]),
    ]
  }

  func hook(_ event: String, _ extra: [String: JSONValue] = [:], session: String = "s1") {
    watcher.observe(session, agent: .claude, event: event, payload: home.payload(extra))
  }

  var agent: [String: JSONValue] { ["agent_id": .string("a1"), "agent_type": .string("workflow-subagent")] }
}

@MainActor
@Suite struct WorkflowWatcherTests {
  @Test func listsARunAtLaunchFollowsItsJournalAndTakesTheSnapshotAtItsEnd() async throws {
    let h = try WorkflowHarness()
    h.hook("PostToolUse", h.launch)
    let first = try #require(h.sent.last?.first)
    #expect(first.key == "wf_abcdef12" && first.toolUseId == "toolu_1" && first.name == "auth")
    #expect(first.phases.map(\.title) == ["调研", "改写"] && first.status == .running && first.startedAt == 0)
    try h.home.write(
      h.journal,
      [#"{"type":"launched"}"#, started("k1", "a1", "登录", "改写"), started("k2", "a2", "刷新", "改写"), ""].joined(
        separator: "\n"))
    h.now = 2_000
    h.hook("PreToolUse", h.agent)
    await h.watcher.settled()
    #expect(
      h.sent.last?.first?.agents.map { "\($0.label) \($0.phase) \($0.state)" } == ["登录 1 running", "刷新 1 running"])
    // Many hooks a second: the journal is read at most every 1.5 s; a result line keeps only its key fields.
    let count = h.sent.count
    let result = line([
      ("type", .string("result")), ("key", .string("k1")), ("agentId", .string("a1")),
      ("result", .string(String(repeating: "x", count: 200_000))),
    ])
    try h.home.append(h.journal, result + "\n")
    h.hook("PostToolUse", h.agent)
    await h.watcher.settled()
    #expect(h.sent.count == count)
    h.now = 4_000
    h.hook("PostToolUse", h.agent)
    await h.watcher.settled()
    #expect(h.sent.last?.first?.agents.map(\.state) == [.done, .running])
    try h.home.write(
      h.snapshot,
      #"{"runId":"wf_abcdef12","workflowName":"auth","status":"completed","totalTokens":5000,"durationMs":9000,"#
        + #""phases":[{"title":"调研"},{"title":"改写"}],"workflowProgress":[{"type":"workflow_agent","label":"登录","#
        + #""phaseTitle":"改写","agentId":"a1","state":"done","startedAt":1,"durationMs":5}]}"#)
    h.hook("UserPromptSubmit", ["source": .string("system")])
    await h.watcher.settled()
    let done = try #require(h.sent.last?.first)
    #expect(done.status == .completed && done.tokens == 5000 && done.toolUseId == "toolu_1" && done.startedAt == 0)
    // Ended: later hooks read nothing more.
    h.now = 10_000
    h.hook("PostToolUse", h.agent)
    await h.watcher.settled()
    #expect(h.sent.last?.first == done)
  }

  @Test func aJournalWrittenAnewIsReadFromItsStart() async throws {
    let h = try WorkflowHarness()
    h.hook("PostToolUse", h.launch)
    try h.home.write(
      h.journal, [started("k1", "a1", "登录", "改写"), started("k2", "a2", "刷新", "改写"), ""].joined(separator: "\n"))
    h.now = 2_000
    h.hook("PreToolUse", h.agent)
    await h.watcher.settled()
    #expect(h.sent.last?.first?.agents.map(\.label) == ["登录", "刷新"])
    try h.home.write(h.journal, started("k3", "a3", "合并", "改写") + "\n")
    h.now = 4_000
    h.hook("PreToolUse", h.agent)
    await h.watcher.settled()
    #expect(h.sent.last?.first?.agents.map(\.label) == ["合并"])
  }

  @Test func readsAgainAFewTimesWhenTheEndIsHeardBeforeTheSnapshot() async throws {
    let h = try WorkflowHarness()
    try h.home.write(h.journal, started("k1", "a1", "登录", "改写") + "\n")
    h.hook("PostToolUse", h.launch)
    h.hook("Stop")
    await h.watcher.settled()
    #expect(h.sent.last?.first?.status == .running)
    #expect(h.scheduler.live == 1)
    try h.home.write(
      h.snapshot, #"{"runId":"wf_abcdef12","workflowName":"auth","status":"killed","workflowProgress":[]}"#)
    h.scheduler.advance(1_500)
    await h.watcher.settled()
    #expect(h.sent.last?.first?.status == .stopped)
  }

  @Test func findsAMissedRunSkipsGuiSessionsAndClearsOnANewConversation() async throws {
    let h = try WorkflowHarness()
    try h.home.write(h.journal, started("k1", "a1", "登录", "改写") + "\n")
    try FileManager.default.createDirectory(
      atPath: NodePath.join(h.home.sessionDir, "subagents", "workflows", "junk"), withIntermediateDirectories: true)
    h.hook("PreToolUse", h.agent, session: "gui")
    await h.watcher.settled()
    #expect(h.sent.isEmpty)
    h.hook("SubagentStart", h.agent)
    await h.watcher.settled()
    #expect(h.sent.last?.map { "\($0.key) \($0.agents.count)" } == ["wf_abcdef12 1"])
    // A compaction keeps the runs; a cleared conversation drops them.
    h.hook("SessionStart", ["source": .string("compact")])
    #expect(h.sent.last?.count == 1)
    h.hook("SessionStart", ["source": .string("clear")])
    #expect(h.sent.last == [])
  }

  @Test func aJournalLineLongerThanAChunkIsSkipped() async throws {
    let h = try WorkflowHarness()
    let huge = line([
      ("type", .string("result")), ("key", .string("k1")),
      ("result", .string(String(repeating: "y", count: WorkflowWatcher.journalChunk + 10))),
    ])
    try h.home.write(
      h.journal, [started("k1", "a1", "登录", "改写"), huge, started("k2", "a2", "刷新", "改写"), ""].joined(separator: "\n"))
    h.hook("PostToolUse", h.launch)
    h.hook("PreToolUse", h.agent)
    await h.watcher.settled()
    // The huge line is dropped whole: k1 stays running, k2 is read after it.
    #expect(h.sent.last?.first?.agents.map { "\($0.label) \($0.state)" } == ["登录 running", "刷新 running"])
  }
}

@MainActor
@Suite struct HookRelayWatcherTests {
  /// The relay hands every hook of an attached session to the watchers and emits what they find as AgentEvents.
  @Test func titlesTeamsAndSubagentsComeOutAsAgentEvents() async throws {
    let home = try AgentHome()
    try home.write(home.transcript, line([("type", .string("ai-title")), ("aiTitle", .string("会话标题"))]))
    let scheduler = ManualScheduler()
    let relay = HookRelay(endpoint: nil, lang: .zh, dataDirs: home.dirs, scheduler: scheduler, now: { 1_000 })
    var events: [AgentEvent] = []
    relay.onSignal = {
      if case .event(let envelope) = $0 { events.append(envelope.event) }
    }
    relay.attach("s1")
    func send(_ event: String, _ payload: JSONValue) {
      relay.handle(RelayedHook(sessionId: "s1", event: event, agent: "claude", payload: payload)) { _, _ in }
    }
    send("SessionStart", home.payload(["session_id": .string("abc")]))
    scheduler.advance(0)
    await relay.watchersSettled()
    #expect(events.contains(.agentTitle(title: "会话标题")))
    #expect(events.contains(.subagents([])))
    send(
      "PostToolUse",
      home.payload([
        "tool_name": .string("Agent"),
        "tool_response": .object([
          "status": .string("teammate_spawned"), "name": .string("coder"), "agent_id": .string("acoder-1"),
        ]),
      ]))
    let teams = events.compactMap { event -> TeamState?? in
      if case .team(let team) = event { return team }
      return nil
    }
    #expect(teams.count == 1)
    #expect(teams.first??.members.map(\.name) == [AgentTeam.lead, "coder"])
    // Detaching forgets the session in every watcher: a new attach starts without a team.
    relay.detach("s1")
    relay.attach("s1")
    events.removeAll()
    send("SubagentStop", home.payload(["agent_id": .string("acoder-1")]))
    #expect(events == [.subagents([]), .subagentStop(agentId: "acoder-1")])
  }
}

@Suite struct AgentFilesTests {
  /// A FIFO or a device in the agent's folder is not read: opening one must not wait for a writer.
  @Test func onlyRegularFilesAreRead() throws {
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent(
      "wavi-agentfiles-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let fifo = NodePath.join(dir, "agent-x.jsonl")
    try #require(mkfifo(fifo, 0o600) == 0)
    #expect(AgentFiles.from(fifo, offset: 0, maxBytes: 64) == nil)
    #expect(AgentFiles.head(fifo, maxBytes: 64) == "")
    #expect(AgentFiles.from("/dev/zero", offset: 0, maxBytes: 64) == nil)
    let file = NodePath.join(dir, "meta.json")
    try "abc\n".write(toFile: file, atomically: false, encoding: .utf8)
    #expect(AgentFiles.head(file, maxBytes: 2) == "ab")
    #expect(AgentFiles.chunk(file, offset: 9, maxBytes: 64).map { $0.size } == 4)
  }
}
