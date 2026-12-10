// CodexDriver (codex-driver.ts) against a fake DriverIO and scheduler, with the messages fixtures/fake-codex.mjs sends
// and the sequences src/main/gui/host.test.ts drives: the handshake (thread/start or thread/resume), turn/start params
// as the pickers change, approvals, interrupt, titles and context, a refused turn, replay and close.
import Testing

@testable import WaviKit

@MainActor
private final class FakeIO: DriverIO {
  var written: [JSONObject] = []
  var writable = true
  var events: [GuiEvent] = []
  var readies = 0
  var sessions: [String] = []
  var titles: [String] = []
  var contexts: [ContextUsage?] = []
  var turnEnds: [TurnOutcome] = []
  var failures: [String] = []

  func write(_ message: JSONObject) -> Bool {
    guard writable else { return false }
    written.append(message)
    return true
  }
  func emit(_ events: [GuiEvent]) { self.events += events }
  func ready() { readies += 1 }
  func agentSession(_ id: String) { sessions.append(id) }
  func title(_ title: String) { titles.append(title) }
  func context(_ context: ContextUsage?) { contexts.append(context) }
  func turnEnd(_ outcome: TurnOutcome) { turnEnds.append(outcome) }
  func fail(_ reason: String) { failures.append(reason) }
  func image(_ path: String) async -> ImageBlock? { nil }
  func relaunch(_ change: RelaunchChange) async -> Bool { false }
}

private let fakeModels = #"""
  {"data":[{"id":"gpt-a","displayName":"GPT A","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"}],"defaultReasoningEffort":"low","serviceTiers":[{"id":"priority","name":"Fast","description":""}]},{"id":"gpt-b","displayName":"GPT B","supportedReasoningEfforts":[{"reasoningEffort":"medium"}],"defaultReasoningEffort":"medium"}]}
  """#

@MainActor
private final class Harness {
  let io = FakeIO()
  var timers: [(ms: Int, fire: @MainActor () -> Void, cancelled: Bool)] = []
  private(set) var driver: CodexDriver!

  init(
    resume: String? = nil, model: String? = nil, permission: GuiPermission? = nil, answered: Set<String>? = nil,
    lang: Lang = .zh
  ) {
    let options = DriverOptions(
      cwd: "/w", resume: resume, model: model, clientVersion: "9.9.9", answered: answered, permission: permission,
      lang: lang)
    driver = createCodexDriver(
      io: io, options: options,
      schedule: { [unowned self] ms, fire in
        let index = timers.count
        timers.append((ms, fire, false))
        return { [unowned self] in timers[index].cancelled = true }
      }, firstRpcId: 1, now: { 7 })
  }

  func feed(_ text: String, replay: Bool = false) {
    guard let message = OrderedJSON.parse(text)?.object else {
      Issue.record("not a JSON object: \(text)")
      return
    }
    driver.line(message, replay: replay)
  }

  func sent(_ i: Int) -> String { OrderedJSON.object(io.written[i]).stringify() }
  var last: String { io.written.last.map { OrderedJSON.object($0).stringify() } ?? "" }
  var count: Int { io.written.count }

  var state: GuiState {
    var s = GuiState()
    s.apply(io.events)
    return s
  }

  var pickers: [String] { state.config.map { "\($0.id)=\($0.current)" } }

  /// initialize (id 1), model/list (id 2), thread/start (id 3) answered as fake-codex does.
  func ready() {
    driver.start()
    feed(#"{"id":1,"result":{"userAgent":"fake-codex/0.0","clientName":"wavi"}}"#)
    feed(#"{"id":2,"result":\#(fakeModels)}"#)
    feed(
      #"{"id":3,"result":{"thread":{"id":"thr-new","cwd":"/w"},"approvalPolicy":"on-request","sandbox":"workspace-write"}}"#
    )
  }

  /// Sends a message and answers its turn/start, returning the params it carried.
  func turn(_ text: String, attachments: [String] = []) async -> String {
    #expect(await driver.send(text, attachments: attachments))
    let request = io.written.last!
    feed(#"{"id":\#(JSNumber.string(request["id"]!.number!)),"result":{"turn":{"id":"turn-x","status":"inProgress"}}}"#)
    return request["params"].map { $0.stringify() } ?? ""
  }
}

@MainActor
@Suite struct CodexDriverTests {
  @Test func handshakeStartsAThreadWithTheDefaultPickers() {
    let h = Harness()
    h.driver.start()
    #expect(
      h.sent(0)
        == #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"wavi","title":"Wavi","version":"9.9.9"},"capabilities":null}}"#
    )
    #expect(h.timers.map(\.ms) == [60_000])
    h.feed(#"{"id":1,"result":{"userAgent":"fake-codex/0.0","clientName":"wavi"}}"#)
    #expect(h.sent(1) == #"{"method":"initialized"}"#)
    #expect(h.sent(2) == #"{"id":2,"method":"model/list","params":{}}"#)
    h.feed(#"{"id":2,"result":\#(fakeModels)}"#)
    // gpt-a has the priority tier: 快速 (Figma 65).
    #expect(h.pickers == ["model=gpt-a", "effort=low", "permission=accept-edits", "fast=off"])
    #expect(
      h.sent(3)
        == #"{"id":3,"method":"thread/start","params":{"cwd":"/w","approvalPolicy":"on-request","sandbox":"workspace-write","model":"gpt-a"}}"#
    )
    #expect(h.io.readies == 0)
    h.feed(#"{"id":3,"result":{"thread":{"id":"thr-new","cwd":"/w","name":null}}}"#)
    #expect(h.io.sessions == ["thr-new"])
    #expect(h.io.titles == [])
    #expect(h.io.readies == 1)
    #expect(h.timers.map(\.cancelled) == [true, true, true])
    #expect(h.io.failures == [])
  }

  @Test func startsWithTheSavedLevelAndModel() {
    func threadStart(_ permission: GuiPermission?, model: String? = nil) -> String {
      let h = Harness(model: model, permission: permission)
      h.driver.start()
      h.feed(#"{"id":1,"result":{}}"#)
      h.feed(#"{"id":2,"result":\#(fakeModels)}"#)
      return h.sent(3)
    }
    #expect(
      threadStart(.fullAccess, model: "gpt-b")
        == #"{"id":3,"method":"thread/start","params":{"cwd":"/w","approvalPolicy":"never","sandbox":"danger-full-access","model":"gpt-b"}}"#
    )
    #expect(threadStart(.ask).contains(#""approvalPolicy":"untrusted","sandbox":"workspace-write""#))
    #expect(
      threadStart(.auto).contains(#""approvalPolicy":"on-request","approvalsReviewer":"auto_review","sandbox""#))
    // A model the list does not have: the default one.
    #expect(threadStart(nil, model: "gone").contains(#""model":"gpt-a""#))
  }

  @Test func aFailedInitializeStopsUnlessItWasInitializedBefore() {
    let h = Harness()
    h.driver.start()
    h.feed(#"{"id":1,"error":{"code":-32600,"message":"boom"}}"#)
    #expect(h.io.failures == ["Codex 没有完成初始化：boom"])
    #expect(h.count == 1)
    let en = Harness(lang: .en)
    en.driver.start()
    en.feed(#"{"id":1,"error":{"message":"boom"}}"#)
    #expect(en.io.failures == ["Codex didn't finish starting up: boom"])
    // A reattached server that was initialized before says so; it still works.
    let again = Harness()
    again.driver.start()
    again.feed(#"{"id":1,"error":{"message":"Already Initialised"}}"#)
    #expect(again.io.failures == [])
    #expect(again.sent(1) == #"{"method":"initialized"}"#)
  }

  @Test func aThreadThatDoesNotStartFails() {
    let refused = Harness()
    refused.driver.start()
    refused.feed(#"{"id":1,"result":{}}"#)
    // No models: the pickers still show 权限, and thread/start goes without a model.
    refused.feed(#"{"id":2,"error":{"message":"no list"}}"#)
    #expect(refused.pickers == ["model=", "permission=accept-edits"])
    #expect(refused.sent(3).contains(#""sandbox":"workspace-write"}}"#))
    refused.feed(#"{"id":3,"error":{"message":"nope"}}"#)
    #expect(refused.io.failures == ["Codex 没能开始对话：nope"])
    for (lang, reason) in [
      (Lang.zh, "Codex 没能开始对话：没有返回 thread"), (.en, "Codex couldn't start a conversation: no thread returned"),
    ] {
      let h = Harness(lang: lang)
      h.driver.start()
      h.feed(#"{"id":1,"result":{}}"#)
      h.feed(#"{"id":2,"result":{"data":[]}}"#)
      h.feed(#"{"id":3,"result":{"thread":{"id":""}}}"#)
      #expect(h.io.failures == [reason])
      #expect(h.io.readies == 0)
    }
  }

  @Test func resumesAThreadAndPutsTheSandboxBack() async {
    let h = Harness(resume: "thr-full", permission: .acceptEdits)
    h.driver.start()
    h.feed(#"{"id":1,"result":{}}"#)
    h.feed(#"{"id":2,"result":\#(fakeModels)}"#)
    #expect(h.sent(3) == #"{"id":3,"method":"thread/resume","params":{"threadId":"thr-full"}}"#)
    h.feed(
      #"{"id":3,"result":{"thread":{"id":"thr-full","name":"Named earlier"},"sandbox":{"type":"dangerFullAccess"}}}"#)
    #expect(h.io.sessions == ["thr-full"])
    #expect(h.io.titles == ["Named earlier"])
    #expect(h.io.readies == 1)
    // PRD v1.205: a thread that runs without a sandbox gets workspace-write back on its next turn below 完全访问.
    #expect(await h.turn("go").hasSuffix(#""approvalPolicy":"on-request","sandboxPolicy":{"type":"workspaceWrite"}}"#))

    // A thread that cannot be resumed: a new one.
    let gone = Harness(resume: "thr-old")
    gone.driver.start()
    gone.feed(#"{"id":1,"result":{}}"#)
    gone.feed(#"{"id":2,"result":\#(fakeModels)}"#)
    gone.feed(#"{"id":3,"error":{"message":"no rollout found"}}"#)
    #expect(gone.sent(4).contains(#""method":"thread/start""#))
    gone.feed(#"{"id":4,"result":{"thread":{"id":"thr-new"},"sandbox":{"type":"workspaceWrite"}}}"#)
    #expect(gone.io.sessions == ["thr-new"])
    #expect(await gone.turn("go").hasSuffix(#""approvalPolicy":"on-request"}"#))
  }

  @Test func runsATurnWithACommandApproval() async {
    let h = Harness()
    #expect(await h.driver.send("early", attachments: []) == false)
    h.ready()
    // Codex reads pictures from their path; other files go into the text.
    #expect(await h.driver.send("go", attachments: ["/x.png", "/notes.txt"]))
    #expect(
      h.last
        == #"{"id":4,"method":"turn/start","params":{"threadId":"thr-new","input":[{"type":"text","text":"go\n\n/notes.txt","text_elements":[]},{"type":"localImage","path":"/x.png"}],"model":"gpt-a","effort":"low","serviceTier":null,"approvalPolicy":"on-request"}}"#
    )
    h.feed(#"{"id":4,"result":{"turn":{"id":"turn-1","status":"inProgress"}}}"#)
    h.feed(#"{"method":"turn/started","params":{"threadId":"thr-new","turn":{"id":"turn-1"}}}"#)
    h.feed(
      #"{"method":"item/completed","params":{"item":{"type":"userMessage","id":"u1","content":[{"type":"text","text":"go\n\n/notes.txt","text_elements":[]},{"type":"localImage","path":"/x.png"}]}}}"#
    )
    h.feed(#"{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Work"}}"#)
    h.feed(#"{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"ing"}}"#)
    #expect(h.state.live == GuiLive(kind: .text, text: "Working"))
    h.feed(
      #"{"method":"item/started","params":{"item":{"type":"commandExecution","id":"c1","command":"ls","status":"inProgress"}}}"#
    )
    h.feed(
      #"{"id":100,"method":"item/commandExecution/requestApproval","params":{"threadId":"thr-new","turnId":"turn-1","itemId":"c1","command":"ls","cwd":"/","availableDecisions":["accept","acceptForSession","decline"]}}"#
    )
    let state = h.state
    #expect(state.busy)
    guard case .permission(let prompt)? = state.prompts.first else {
      Issue.record("no permission prompt")
      return
    }
    #expect(prompt.id == "100")
    #expect(prompt.tool == "Bash")
    #expect(prompt.detail == "ls")
    #expect(prompt.options.map(\.id) == ["decline", "acceptForSession", "accept"])
    #expect(h.driver.answer(.permission(id: "100", optionId: "accept", message: nil)))
    #expect(h.last == #"{"id":100,"result":{"decision":"accept"}}"#)
    #expect(h.state.prompts.isEmpty)
    #expect(h.driver.answer(.permission(id: "100", optionId: "accept", message: nil)) == false)
    h.feed(#"{"method":"serverRequest/resolved","params":{"requestId":100}}"#)
    h.feed(
      #"{"method":"item/completed","params":{"item":{"type":"commandExecution","id":"c1","command":"ls","status":"completed","exitCode":0,"aggregatedOutput":"a.txt\n"}}}"#
    )
    h.feed(#"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Done"}}}"#)
    #expect(h.io.turnEnds.isEmpty)
    h.feed(#"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"completed"}}}"#)
    #expect(h.io.turnEnds == [TurnOutcome(failed: false)])
    let end = h.state
    #expect(!end.busy)
    #expect(end.live == nil)
    #expect(end.items.map(\.kind) == ["user", "tool", "text"])
    if case .tool(let tool) = end.items[1] {
      #expect(tool.state == .ok)
      #expect(tool.exit == 0)
      #expect(tool.output == "a.txt\n")
    }
  }

  @Test func answersAQuestionWithItsIds() {
    let h = Harness()
    h.ready()
    h.feed(
      #"{"id":"q-7","method":"item/tool/requestUserInput","params":{"questions":[{"id":"q1","header":"Color","question":"Which?","options":[{"label":"Red","description":""}]}]}}"#
    )
    guard case .question(let id, let questions)? = h.state.prompts.first else {
      Issue.record("no question")
      return
    }
    #expect(id == "q-7")
    #expect(questions.map(\.question) == ["Which?"])
    var answers = JSRecord<String>()
    answers["Which?"] = "Red"
    #expect(h.driver.answer(.question(id: "q-7", answers: answers)))
    #expect(h.last == #"{"id":"q-7","result":{"answers":{"q1":{"answers":["Red"]}}}}"#)
    #expect(h.state.prompts.isEmpty)
    // Not one of ours.
    #expect(h.driver.answer(.permission(id: "nope", optionId: "accept", message: nil)) == false)
  }

  @Test func refusesARequestItDoesNotKnow() {
    let h = Harness()
    h.ready()
    let before = h.io.events.count
    h.feed(#"{"id":"x7","method":"item/permissions/requestApproval","params":{}}"#)
    #expect(
      h.last
        == #"{"id":"x7","error":{"code":-32601,"message":"item/permissions/requestApproval is not supported by Wavi"}}"#
    )
    #expect(h.io.events.count == before)
  }

  @Test func carriesThePickersAndPutsTheReviewerAndSandboxBack() async {
    let h = Harness()
    h.ready()
    #expect(await h.driver.setConfig("effort", value: "high"))
    #expect(await h.driver.setConfig("fast", value: "on"))
    #expect(h.pickers == ["model=gpt-a", "effort=high", "permission=accept-edits", "fast=on"])
    #expect(
      await h.turn("a")
        == #"{"threadId":"thr-new","input":[{"type":"text","text":"a","text_elements":[]}],"model":"gpt-a","effort":"high","serviceTier":"priority","approvalPolicy":"on-request"}"#
    )
    // Another model starts from its own default effort; it has no 快速.
    #expect(await h.driver.setConfig("model", value: "gpt-b"))
    #expect(await h.driver.setConfig("permission", value: "auto"))
    #expect(h.pickers == ["model=gpt-b", "effort=medium", "permission=auto"])
    #expect(await h.driver.setConfig("fast", value: "on") == false)
    #expect(await h.driver.setConfig("model", value: "gpt-z") == false)
    #expect(await h.driver.setConfig("plan", value: "on") == false)
    #expect(
      await h.turn("b").hasSuffix(
        #""model":"gpt-b","effort":"medium","serviceTier":null,"approvalPolicy":"on-request","approvalsReviewer":"auto_review"}"#
      ))
    // 完全访问 (PRD v1.205): never asks, no sandbox; a later level puts workspace-write back.
    #expect(await h.driver.setConfig("permission", value: "full-access"))
    #expect(
      await h.turn("c").hasSuffix(
        #""approvalPolicy":"never","sandboxPolicy":{"type":"dangerFullAccess"},"approvalsReviewer":"user"}"#))
    #expect(await h.driver.setConfig("permission", value: "accept-edits"))
    #expect(
      await h.turn("d").hasSuffix(
        #""approvalPolicy":"on-request","approvalsReviewer":"user","sandboxPolicy":{"type":"workspaceWrite"}}"#))
  }

  @Test func aFailedTurnAndARefusedOneEndTheTurn() async {
    let h = Harness()
    h.ready()
    _ = await h.turn("fail")
    h.feed(#"{"method":"turn/started","params":{"threadId":"thr-new","turn":{"id":"turn-1"}}}"#)
    h.feed(
      #"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"failed","error":{"message":"quota exceeded"}}}}"#
    )
    #expect(h.io.turnEnds == [TurnOutcome(failed: true, message: "quota exceeded")])
    #expect(h.state.items.last == .system(ChatSystem(id: "s0", at: 7, text: "quota exceeded")))
    // turn/start refused: no turn/completed comes, so the driver ends it.
    #expect(await h.driver.send("again", attachments: []))
    h.feed(#"{"id":5,"error":{"code":-32600,"message":"model not supported"}}"#)
    #expect(h.io.turnEnds.last == TurnOutcome(failed: true, message: "model not supported"))
    #expect(h.state.items.last == .system(ChatSystem(id: "s1", at: 7, text: "model not supported")))
    #expect(!h.state.busy)
  }

  @Test func interruptsTheTurnOnceItKnowsWhichOne() {
    let h = Harness()
    #expect(h.driver.interrupt() == false)
    h.ready()
    let before = h.count
    #expect(h.driver.interrupt())
    #expect(h.count == before)
    h.feed(#"{"method":"turn/started","params":{"threadId":"thr-new","turn":{"id":"turn-1"}}}"#)
    #expect(h.last == #"{"id":4,"method":"turn/interrupt","params":{"threadId":"thr-new","turnId":"turn-1"}}"#)
    #expect(h.driver.interrupt())
    #expect(h.last == #"{"id":5,"method":"turn/interrupt","params":{"threadId":"thr-new","turnId":"turn-1"}}"#)
    h.feed(#"{"id":4,"result":{}}"#)
    h.feed(#"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"interrupted"}}}"#)
    #expect(h.io.turnEnds == [TurnOutcome(failed: false)])
    #expect(h.state.items.last == .system(ChatSystem(id: "s0", at: 7, text: "已中断")))
    // The turn is over: the next interrupt waits for the next turn.
    let after = h.count
    #expect(h.driver.interrupt())
    #expect(h.count == after)
  }

  @Test func reportsItsOwnThreadsNameAndContext() {
    let h = Harness()
    h.ready()
    h.feed(#"{"method":"thread/name/updated","params":{"threadId":"thr-other","threadName":"Not this one"}}"#)
    h.feed(#"{"method":"thread/name/updated","params":{"threadId":"thr-new","threadName":"Fake\nthread   name"}}"#)
    h.feed(#"{"method":"thread/name/updated","params":{"threadId":"thr-new","threadName":""}}"#)
    #expect(h.io.titles == ["Fake\nthread   name"])
    let usage = { (thread: String, total: Int) in
      #"{"method":"thread/tokenUsage/updated","params":{"threadId":"\#(thread)","turnId":"turn-1","tokenUsage":{"total":{"totalTokens":\#(total)},"last":{"totalTokens":\#(total),"inputTokens":\#(total),"cachedInputTokens":0},"modelContextWindow":258400}}}"#
    }
    h.feed(usage("thr-other", 1))
    h.feed(usage("thr-new", 135_200))
    #expect(
      h.io.contexts == [
        ContextUsage(percent: 50, usedTokens: 135_200, windowTokens: 258_400, compactAt: 244_800, compactPercent: 94)
      ])
  }

  @Test func closingFailsTheRequestsStillWaiting() async {
    let h = Harness()
    h.driver.start()
    h.driver.closed()
    #expect(h.io.failures == ["Codex 没有完成初始化：the agent is not running"])

    let running = Harness()
    running.ready()
    #expect(await running.driver.send("go", attachments: []))
    running.driver.closed()
    #expect(running.io.turnEnds == [TurnOutcome(failed: true, message: "the agent is not running")])
    // A write that fails ends the turn at once.
    running.io.writable = false
    #expect(await running.driver.send("go", attachments: []))
    #expect(running.io.turnEnds.count == 2)
  }

  @Test func replaysAReattachedSession() async {
    let h = Harness(answered: ["0"])
    // Not knowing its thread yet, a name could be another thread's.
    h.feed(#"{"method":"thread/name/updated","params":{"threadId":"thr-1","threadName":"Early"}}"#, replay: true)
    h.feed(#"{"id":7,"result":{"thread":{"id":"thr-1","name":null}}}"#, replay: true)
    h.feed(#"{"id":8,"result":\#(fakeModels)}"#, replay: true)
    h.feed(#"{"id":9,"result":{"thread":{"id":"thr-2"}}}"#, replay: true)
    #expect(h.io.sessions == ["thr-1"])
    #expect(h.io.titles == [])
    #expect(h.pickers == ["model=gpt-a", "effort=low", "permission=accept-edits", "fast=off"])
    h.feed(#"{"method":"turn/started","params":{"threadId":"thr-1","turn":{"id":"turn-1"}}}"#, replay: true)
    // Answered before the app quit: not asked again; one still open is.
    h.feed(#"{"id":0,"method":"item/commandExecution/requestApproval","params":{"command":"ls"}}"#, replay: true)
    h.feed(#"{"id":5,"method":"item/commandExecution/requestApproval","params":{"command":"pwd"}}"#, replay: true)
    h.feed(#"{"id":6,"method":"item/unknown","params":{}}"#, replay: true)
    #expect(h.state.prompts.map(\.id) == ["5"])
    #expect(h.count == 0)
    h.feed(#"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"completed"}}}"#, replay: true)
    #expect(h.io.turnEnds.isEmpty)
    #expect(h.io.readies == 0)
    h.driver.replayed()
    #expect(h.io.readies == 1)
    #expect(h.count == 0)
    // Its sandbox is not known: the next turn below 完全访问 sends workspace-write.
    #expect(await h.turn("go").hasSuffix(#""approvalPolicy":"on-request","sandboxPolicy":{"type":"workspaceWrite"}}"#))

    // No thread among the kept lines: the handshake runs.
    let fresh = Harness()
    fresh.driver.replayed()
    #expect(fresh.sent(0).contains(#""method":"initialize""#))
  }
}
