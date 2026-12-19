// HookRelay against src/main/hooks/bridge.test.ts: holds, the exact reply bodies, timeouts on a manual clock, answers at
// once. Payloads are Claude Code 2.1.299 captures (src/main/hooks/fixtures.ts); the expected bodies are what Electron's
// own code printed (Samples/electron-hooks.json, see HookLaunchTests.swift).
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// Fires timers only when the test advances it.
@MainActor
final class ManualScheduler: HookScheduler {
  private final class Pending {
    let due: Int
    let fire: @MainActor () -> Void
    var live = true
    init(due: Int, fire: @escaping @MainActor () -> Void) {
      self.due = due
      self.fire = fire
    }
  }

  private var now = 0
  private var pending: [Pending] = []

  func schedule(afterMs ms: Int, _ fire: @escaping @MainActor () -> Void) -> HookTimer {
    let timer = Pending(due: now + ms, fire: fire)
    pending.append(timer)
    return HookTimer { timer.live = false }
  }

  func advance(_ ms: Int) {
    now += ms
    for timer in pending where timer.live && timer.due <= now {
      timer.live = false
      timer.fire()
    }
  }

  var live: Int { pending.filter(\.live).count }
}

/// One hook's answer.
@MainActor
final class Reply {
  var status: Int?
  var body: String?
  var count = 0
}

/// What Electron printed for the same inputs (Samples/electron-hooks.json).
func electron(_ key: String) throws -> OrderedJSON {
  let url = try #require(
    Bundle.module.url(forResource: "electron-hooks.json", withExtension: nil, subdirectory: "Samples"))
  let json = try #require(OrderedJSON.parse(String(decoding: try Data(contentsOf: url), as: UTF8.self)))
  return try #require(json[key])
}

func electronText(_ key: String) throws -> String { try #require(try electron(key).string) }

enum Fixture {
  static let userPromptSubmit = #"""
    {"session_id":"00000000-0000-4000-8000-000000000000","cwd":"/work/project","prompt_id":"00000000-0000-4000-8000-000000000000","permission_mode":"auto","hook_event_name":"UserPromptSubmit","prompt":"Reply with only the word OK."}
    """#
  static let permissionBash = #"""
    {"session_id":"00000000-0000-4000-8000-000000000000","cwd":"/work/project","prompt_id":"00000000-0000-4000-8000-000000000000","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"echo hooks-lab-ran > /work/project/ran.txt","description":"Write marker text to ran.txt"},"permission_suggestions":[{"type":"addDirectories","directories":["/work/project"],"destination":"session"}]}
    """#
  static let postBash = #"""
    {"session_id":"00000000-0000-4000-8000-000000000000","cwd":"/work/project","prompt_id":"00000000-0000-4000-8000-000000000000","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"echo hooks-lab-ran > /work/project/ran.txt","description":"Write marker text to ran.txt"},"tool_response":{"stdout":"","stderr":"","interrupted":false,"isImage":false,"noOutputExpected":false},"tool_use_id":"toolu_FIXTURE","duration_ms":365}
    """#
  static let questionInput = #"""
    {"questions":[{"question":"Which option do you prefer?","header":"Pick","options":[{"label":"A","description":"Option A"},{"label":"B","description":"Option B"}],"multiSelect":false}]}
    """#
  static let preQuestion = #"""
    {"session_id":"00000000-0000-4000-8000-000000000000","cwd":"/work/project","permission_mode":"default","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":\#(questionInput),"tool_use_id":"toolu_FIXTURE"}
    """#
  static let permissionQuestion = #"""
    {"session_id":"00000000-0000-4000-8000-000000000000","cwd":"/work/project","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":\#(questionInput)}
    """#
}

@MainActor
private final class Harness {
  let scheduler = ManualScheduler()
  let relay: HookRelay
  var signals: [HookSignal] = []

  init(hold: Bool = true, relayMs: Int? = 125_000, scripts: ScriptsLookup? = nil) {
    var ids = 0
    relay = HookRelay(
      endpoint: HookEndpointInfo(socketPath: "/tmp/h.sock", token: "t", permissionRelayMs: relayMs), lang: .zh,
      rule: AutoCompactRule(enabled: true),
      // The file watchers look only here, never in the real ~/.claude or ~/.codex.
      dataDirs: AgentDataDirs(
        claudeProjects: [NSTemporaryDirectory() + "wavi-no-agent/projects"],
        codexHome: NSTemporaryDirectory() + "wavi-no-agent/codex"), scheduler: scheduler, scripts: scripts,
      now: { 1000 },
      newId: {
        ids += 1
        return "p\(ids)"
      })
    relay.holdPermissions = { agent, _ in hold && agent == .claude }
    relay.onSignal = { [unowned self] in self.signals.append($0) }
    relay.attach("s1")
  }

  @discardableResult
  func send(_ event: String, _ payload: String, session: String = "s1", agent: String = "claude") -> Reply {
    let reply = Reply()
    let hook = RelayedHook(
      sessionId: session, event: event, agent: agent, payload: JSONValue.parse(payload) ?? .null)
    relay.handle(hook) { status, body in
      reply.status = status
      reply.body = body
      reply.count += 1
    }
    return reply
  }

  var prompts: [PendingPrompt] {
    signals.compactMap {
      if case .prompt(let prompt) = $0 { return prompt }
      return nil
    }
  }

  var resolutions: [PromptResolution] {
    signals.compactMap {
      if case .resolved(let resolution) = $0 { return resolution }
      return nil
    }
  }

  var events: [AgentEvent] {
    signals.compactMap {
      if case .event(let envelope) = $0 { return envelope.event }
      return nil
    }
  }
}

private func sameJSON(_ a: String?, _ b: String) -> Bool {
  guard let a, let left = JSONValue.parse(a) else { return false }
  return left == JSONValue.parse(b)
}

@MainActor
@Suite struct HookRelayTests {
  @Test func holdsAPermissionRequestUntilAnsweredThenSendsElectronsAllowBody() throws {
    let h = Harness()
    let reply = h.send("PermissionRequest", Fixture.permissionBash)
    #expect(reply.count == 0)
    guard case .permission(let prompt)? = h.prompts.first else {
      Issue.record("no permission prompt")
      return
    }
    #expect(prompt.tool == "Bash" && prompt.sessionId == "s1" && prompt.createdAt == 1000)
    #expect(prompt.summary == "运行 echo hooks-lab-ran > /work/project/ran.txt")
    #expect(prompt.canAllowAlways)
    #expect(h.relay.isHeld(prompt.id) && h.relay.pendingPermissions == 1)
    #expect(h.relay.respond(prompt.id, .allowOnce))
    #expect(reply.status == 200 && reply.count == 1)
    #expect(reply.body == (try electronText("allow")))
    #expect(h.resolutions == [PromptResolution(id: prompt.id, sessionId: "s1", by: .gui)])
    #expect(h.scheduler.live == 0)
    #expect(!h.relay.respond(prompt.id, .deny))
  }

  @Test func denyAndAllowAlwaysSendElectronsBodies() throws {
    let h = Harness()
    let denied = h.send("PermissionRequest", Fixture.permissionBash)
    h.relay.respond(h.prompts[0].id, .deny)
    #expect(denied.body == (try electronText("deny")))

    let always = h.send("PermissionRequest", Fixture.permissionBash)
    h.relay.respond(h.prompts[1].id, .allowAlways)
    // The suggestion object's keys come back in UTF-16 order (the daemon relays unordered JSON); the JSON is Electron's.
    #expect(
      always.body
        == #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow","updatedPermissions":[{"destination":"session","directories":["/work/project"],"type":"addDirectories"}]}}}"#
    )
    #expect(sameJSON(always.body, try electronText("always")))
  }

  @Test func codexDecisionsCarryOnlyBehaviorAndMessage() throws {
    #expect(PermissionBody.decision(.deny, suggestions: [], agent: .codex) == (try electronText("codexDeny")))
    #expect(
      PermissionBody.decision(.allowAlways, suggestions: [.object(["type": .string("x")])], agent: .codex)
        == (try electronText("codexAlways")))
  }

  @Test func anUnansweredHoldTimesOutWithElectronsEmptyBody() {
    let h = Harness()
    let reply = h.send("PermissionRequest", Fixture.permissionBash)
    let id = h.prompts[0].id
    h.scheduler.advance(HookRelay.permissionTimeoutMs - 1)
    #expect(reply.count == 0)
    h.scheduler.advance(1)
    #expect(reply.status == 200 && reply.body == "" && reply.count == 1)
    #expect(h.resolutions == [PromptResolution(id: id, sessionId: "s1", by: .timeout)])
    #expect(!h.relay.respond(id, .allowOnce) && reply.count == 1)
  }

  @Test func aHeldQuestionAnsweredSendsTheAnswersBody() throws {
    let h = Harness()
    #expect(h.send("PreToolUse", Fixture.preQuestion).body == "")
    guard case .question(let question)? = h.prompts.first else {
      Issue.record("no question prompt")
      return
    }
    #expect(question.questions.map(\.question) == ["Which option do you prefer?"])
    #expect(!h.relay.questionHeld(question.id))
    let reply = h.send("PermissionRequest", Fixture.permissionQuestion)
    #expect(reply.count == 0)
    #expect(h.signals.contains(.held(promptId: question.id, sessionId: "s1")))
    #expect(h.relay.questionHeld(question.id) && h.relay.sessionOfPrompt(question.id) == "s1")
    #expect(h.relay.answer(question.id, answers: [("Which option do you prefer?", "B")]))
    #expect(reply.status == 200 && reply.count == 1)
    #expect(sameJSON(reply.body, try electronText("answer")))
    #expect(
      reply.body
        == #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow","updatedInput":{"questions":[{"header":"Pick","multiSelect":false,"options":[{"description":"Option A","label":"A"},{"description":"Option B","label":"B"}],"question":"Which option do you prefer?"}],"answers":{"Which option do you prefer?":"B"}}}}}"#
    )
    #expect(h.resolutions == [PromptResolution(id: question.id, sessionId: "s1", by: .gui)])
    #expect(!h.relay.answer(question.id, answers: [("x", "y")]))
  }

  /// The phone's 跳过 (Figma C10): the held call is declined, as Esc in the TUI declines it, and the agent goes on.
  @Test func aHeldQuestionSkippedIsDeclined() throws {
    let h = Harness()
    h.send("PreToolUse", Fixture.preQuestion)
    guard case .question(let question)? = h.prompts.first else {
      Issue.record("no question prompt")
      return
    }
    let reply = h.send("PermissionRequest", Fixture.permissionQuestion)
    #expect(h.relay.answer(question.id, answers: []))
    #expect(
      reply.status == 200
        && reply.body
          == #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"The user skipped these questions in Wavi.","interrupt":false}}}"#
    )
    #expect(h.resolutions == [PromptResolution(id: question.id, sessionId: "s1", by: .gui)])
  }

  @Test func aHeldQuestionNobodyAnswersLetsGoEmpty() {
    let h = Harness()
    h.send("PreToolUse", Fixture.preQuestion)
    let reply = h.send("PermissionRequest", Fixture.permissionQuestion)
    h.scheduler.advance(HookRelay.permissionTimeoutMs)
    #expect(reply.body == "" && reply.count == 1)
    #expect(!h.relay.questionHeld(h.prompts[0].id))
  }

  @Test func hooksThatDoNotHoldAreAnsweredAtOnce() {
    let h = Harness()
    let reply = h.send("UserPromptSubmit", Fixture.userPromptSubmit)
    #expect(reply.status == 200 && reply.body == "" && reply.count == 1)
    // The subagent watcher reports the session's (empty) list once, before the hook's own events.
    #expect(
      h.events == [
        .subagents([]),
        .promptSubmit(prompt: "Reply with only the word OK."),
        .agentSettings(model: nil, effort: nil, permission: "auto"),
      ])
    // The same permission mode again is not sent again, nor the same subagent list.
    h.send("UserPromptSubmit", Fixture.userPromptSubmit)
    #expect(h.events.count == 4)
  }

  @Test func withoutHoldsAPermissionRequestIsAnnouncedAndAnsweredEmptyAtOnce() {
    let h = Harness(hold: false)
    let reply = h.send("PermissionRequest", Fixture.permissionBash)
    #expect(reply.body == "" && reply.count == 1)
    #expect(h.prompts.count == 1 && h.relay.pendingPermissions == 0)
  }

  @Test func behindADaemonThatAnswersFirstNothingIsHeld() {
    let h = Harness(hold: true, relayMs: nil)
    let reply = h.send("PermissionRequest", Fixture.permissionBash)
    #expect(reply.body == "" && reply.count == 1)
  }

  @Test func theTerminalAnsweringReleasesTheHoldEmpty() {
    let h = Harness()
    let reply = h.send("PermissionRequest", Fixture.permissionBash)
    let other = h.send("PostToolUse", #"{"tool_name":"Read","tool_input":{"file_path":"/x"}}"#)
    #expect(other.body == "" && reply.count == 0)
    h.send("PostToolUse", Fixture.postBash)
    #expect(reply.body == "" && reply.count == 1)
    #expect(h.resolutions == [PromptResolution(id: h.prompts[0].id, sessionId: "s1", by: .terminal)])
  }

  @Test func detachingReleasesHoldsAndQuestionsAsSessionEnded() {
    let h = Harness()
    let reply = h.send("PermissionRequest", Fixture.permissionBash)
    h.send("PreToolUse", Fixture.preQuestion)
    h.relay.detach("s1")
    #expect(reply.body == "" && reply.count == 1)
    #expect(h.resolutions.map(\.by) == [.sessionEnded, .sessionEnded])
    #expect(h.send("Stop", "{}").status == 404)
  }

  @Test func strangersAndOtherAgentsAreRefusedAndDispatchIsAnsweredEmpty() {
    let h = Harness()
    #expect(h.send("Stop", "{}", session: "stranger").status == 404)
    #expect(h.send("Stop", "{}", agent: "copilot").status == 400)
    let dispatch = h.send("WaviInbox", #"{"socket":"/tmp/x","token":"t"}"#)
    #expect(dispatch.status == 200 && dispatch.body == "")
    #expect(h.signals.isEmpty)
  }

  @Test func theTodoToolsKeepTheListAndAClearOrAnExitEmptiesIt() {
    let h = Harness()
    let write =
      #"{"tool_name":"TodoWrite","tool_input":{"todos":[{"content":"Read","status":"completed"},{"content":"Write","status":"in_progress","activeForm":"Writing"}]},"tool_response":{}}"#
    h.send("PostToolUse", write)
    let list = [
      TodoItem(id: "1", text: "Read", status: .completed),
      TodoItem(id: "2", text: "Write", activeText: "Writing", status: .inProgress),
    ]
    #expect(h.events.contains(.todos(list)))
    // The same list again is not announced again.
    h.signals.removeAll()
    h.send("PostToolUse", write)
    #expect(!h.events.contains { if case .todos = $0 { true } else { false } })
    h.send(
      "PostToolUse",
      #"{"tool_name":"TaskUpdate","tool_input":{"taskId":"2","status":"completed"},"tool_response":{}}"#)
    #expect(
      h.events.last { if case .todos = $0 { true } else { false } }
        == .todos([list[0], TodoItem(id: "2", text: "Write", activeText: "Writing", status: .completed)]))
    // A reattached window gets the list again.
    h.signals.removeAll()
    h.relay.attach("s1", adopt: true)
    #expect(h.events.contains { if case .todos(let items) = $0 { items.count == 2 } else { false } })
    h.signals.removeAll()
    h.send("SessionStart", #"{"source":"clear"}"#)
    #expect(h.events.contains(.todos([])))
    h.send("PostToolUse", write)
    h.signals.removeAll()
    h.send("AgentExit", "{}")
    #expect(h.events.contains(.todos([])))
  }

  @Test func aPermissionPromptDescribesWhatAllowAlwaysWouldAllow() {
    let h = Harness()
    h.send("PermissionRequest", Fixture.permissionBash)
    guard case .permission(let prompt)? = h.prompts.first else {
      Issue.record("no permission prompt")
      return
    }
    #expect(prompt.allowAlways?.scope == .session && prompt.allowAlways?.rules == [])
    #expect(prompt.allowAlways?.directories == ["/work/project"])
  }

  @Test func aReattachedSessionKeepsItsReadingsAndReplaysThem() {
    let h = Harness()
    h.send("AgentBilling", #"{"plan":false}"#)
    h.send("UserPromptSubmit", Fixture.userPromptSubmit)
    h.signals.removeAll()
    h.relay.attach("s1", adopt: true)
    #expect(
      h.events == [.billing(plan: false), .agentSettings(model: nil, effort: nil, permission: "auto")])
  }
}

/// The turn's checks (bridge.test.ts · turn checks, PRD F9 / F4): prompts start a turn, edits and Bash calls fill it.
@MainActor
@Suite struct HookRelayTurnCheckTests {
  private func bash(_ command: String, _ extra: String = "") -> String {
    #"{"tool_name":"Bash","tool_input":{"command":"\#(command)"},"cwd":"/repo"\#(extra)}"#
  }

  private func latest(_ h: Harness) -> TurnChecks? {
    h.events.compactMap { if case .checks(let checks) = $0 { checks } else { nil } }.last
  }

  private func shown(_ h: Harness) -> String? {
    latest(h)?.view.map { "\($0.turn.rawValue) \($0.text(.zh))" }
  }

  @Test func followsATurnThroughEditsATestAndAPackageScript() {
    var record = JSRecord<String>()
    record["check"] = "tsc --noEmit && eslint ."
    let h = Harness(scripts: { $0 == "/repo" ? record : nil })
    h.send("UserPromptSubmit", #"{"prompt":"fix login"}"#)
    // Nothing edited or checked yet: no event.
    #expect(latest(h) == nil)
    h.send("PostToolUse", #"{"tool_name":"Edit","tool_input":{"file_path":"/repo/a.ts"}}"#)
    #expect(shown(h) == "current 没跑检查")
    h.send("PostToolUse", bash("npm test", #","tool_response":{"stdout":"Tests  3 passed (3)"}"#))
    h.send("PostToolUseFailure", bash("npm run check", #","error":"Exit code 2\nsrc/a.ts(1,1): error TS2304""#))
    #expect(shown(h) == "current 测试 ✓ · lint ✗ · 类型 ✗")
    // The same check again replaces its result; a non-check command changes nothing.
    let before = h.events.count
    h.send("PostToolUse", bash("git status"))
    #expect(h.events.count == before + 1)
    h.send("PostToolUse", bash("npm run check"))
    #expect(shown(h) == "current 测试 ✓ · lint ✓ · 类型 ✓")
  }

  @Test func keepsTheTurnWhenWaviItselfSubmitsAMessage() {
    let h = Harness()
    h.send("UserPromptSubmit", #"{"prompt":"fix login"}"#)
    h.send("PostToolUse", bash("npx vitest run", #","tool_response":{"stdout":"Tests  3 passed (3)"}"#))
    #expect(shown(h) == "current 测试 ✓")
    h.send("UserPromptSubmit", #"{"prompt":"（Wavi 写 PR）\n请为分支 x 写 PR 的标题和说明"}"#)
    #expect(shown(h) == "current 测试 ✓")
    h.send("UserPromptSubmit", #"{"prompt":"and now the docs"}"#)
    #expect(shown(h) == "previous 测试 ✓")
  }

  @Test func carriesTheLastTurnWhileTheNextOnlyTalksAndStartsOverOnClear() {
    let h = Harness()
    h.send("UserPromptSubmit", #"{"prompt":"a"}"#)
    h.send("PostToolUseFailure", bash("npx vitest run", #","error":"Exit code 1""#))
    h.send("UserPromptSubmit", #"{"prompt":"commit it"}"#)
    #expect(shown(h) == "previous 测试 ✗")
    // A background task waking Claude is not the user's turn.
    h.send("PostToolUse", #"{"tool_name":"Edit","tool_input":{}}"#)
    h.send("UserPromptSubmit", #"{"prompt":"","source":"system"}"#)
    #expect(shown(h) == "current 测试 未跑")
    h.send("SessionStart", #"{"source":"clear","session_id":"x"}"#)
    #expect(latest(h)?.view == nil)
    #expect(latest(h)?.known == [.test])
  }

  @Test func countsASubagentsChecksAndReplaysThemToAReattachedWindowAndAnExitEmptiesThem() {
    let h = Harness()
    h.send("UserPromptSubmit", #"{"prompt":"a"}"#)
    h.send("PostToolUse", bash("cargo test", #","agent_id":"sub-1""#))
    h.signals.removeAll()
    h.relay.attach("s1", adopt: true)
    #expect(shown(h) == "current 测试 ✓")
    h.send("AgentExit", "{}")
    #expect(latest(h) == .empty)
  }
}
