// Replays Vectors/session-state-machine.json (src/shared/session-state-machine.vectors.test.ts): every scenario step by
// step in both languages, and the helpers the reducer calls (replyLine, readScreen / blockedAction, toolCallKey,
// workflowLine / isLiveRun).
import Testing

@testable import WaviKit

@Suite struct SessionStateMachineTests {
  static let t0 = Vectors.load("session-state-machine", as: JSONValue.self)["t0"]!.number!
  static let scenarios = VectorCase.list("session-state-machine", "scenarios") { v, _ in v["name"]?.string ?? "" }
  static let replies = VectorCase.list("session-state-machine", "replyLine") { _, i in "reply \(i)" }
  static let screens = VectorCase.list("session-state-machine", "readScreen") { v, i in
    "\(v["kind"]?.string ?? "") screen \(i)"
  }
  static let keys = VectorCase.list("session-state-machine", "toolCallKey") { v, i in "\(v["tool"]?.string ?? "") \(i)"
  }
  static let runs = VectorCase.list("session-state-machine", "workflowLine") { v, _ in v["run"]?["name"]?.string ?? "" }

  /// The TS leaves these flags undefined until they are first set and only reads them as truthy, so a false one is
  /// the same as a missing one.
  static func normalized(_ state: JSONValue) -> JSONValue {
    guard var o = state.object else { return state }
    for key in sessionFlagsUndefinedUntilSet where o[key] == .bool(false) { o[key] = nil }
    return .object(o)
  }

  static func options(_ json: JSONValue?) -> SessionState.Options {
    SessionState.Options(
      status: json?["status"]?.string.flatMap(SessionStatus.init(rawValue:)),
      currentAction: json?["currentAction"]?.string, viewing: json?["viewing"]?.bool,
      lastActivityAt: json?["lastActivityAt"]?.number,
      phase: json?["phase"]?.string.flatMap(AgentPhase.init(rawValue:)), lastReply: json?["lastReply"]?.string,
      finishedAt: json?["finishedAt"]?.number, statusSince: json?["statusSince"]?.number)
  }

  @Test(arguments: scenarios) func scenario(_ c: VectorCase) throws {
    let v = c.value
    let kind = try #require(AgentKind(rawValue: v["kind"]!.string!))
    let initial = SessionState(kind: kind, now: Self.t0, options: Self.options(v["options"]))
    #expect(Self.normalized(initial.json) == Self.normalized(v["initial"]!))
    var zh = initial
    var en = initial
    for (i, step) in (v["steps"]?.array ?? []).enumerated() {
      let signal = try #require(Signal(json: step["signal"]!), "step \(i): signal")
      let at = step["at"]!.number!
      zh = SessionStateMachine.reduce(zh, signal, now: at, lang: .zh)
      en = SessionStateMachine.reduce(en, signal, now: at, lang: .en)
      let expectedZh = Self.normalized(step["state"]!)
      var expectedEn = expectedZh.object!
      for (key, value) in step["en"]?.object ?? [:] { expectedEn[key] = value }
      #expect(Self.normalized(zh.json) == expectedZh, "step \(i) zh")
      #expect(Self.normalized(en.json) == Self.normalized(.object(expectedEn)), "step \(i) en")
      #expect(SessionStateMachine.askKindOf(zh)?.rawValue == step["askKind"]?.string, "step \(i) askKind")
      #expect(SessionStateMachine.healsOnTick(zh) == step["healsOnTick"]?.bool, "step \(i) healsOnTick")
      #expect(SessionStateMachine.ticksFast(zh) == step["ticksFast"]?.bool, "step \(i) ticksFast")
      #expect(SessionStateMachine.watchesScreen(zh) == step["watchesScreen"]?.bool, "step \(i) watchesScreen")
      if Self.normalized(zh.json) != expectedZh { break }
    }
  }

  @Test(arguments: replies) func replyLine(_ c: VectorCase) {
    #expect(SessionStateMachine.replyLine(c.value["text"]?.string).map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: screens) func readScreen(_ c: VectorCase) throws {
    let v = c.value
    let kind = try #require(AgentKind(rawValue: v["kind"]!.string!))
    let reading = StartupScreen.readScreen(kind, v["text"]!.string!)
    #expect(reading.json == v["out"]!)
    let reason = StartupScreen.blockedReasonOf(reading)
    #expect(reason?.json ?? .null == v["reason"]!)
    #expect(reason.map { JSONValue.string(StartupScreen.blockedAction($0, lang: .zh)) } ?? .null == v["zh"]!)
    #expect(reason.map { JSONValue.string(StartupScreen.blockedAction($0, lang: .en)) } ?? .null == v["en"]!)
  }

  @Test(arguments: keys) func toolCallKey(_ c: VectorCase) {
    let v = c.value
    #expect(ToolCall.toolCallKey(v["tool"]!.string!, v["input"]?.object ?? [:]) == v["out"]!.string!)
  }

  @Test(arguments: runs) func workflowLine(_ c: VectorCase) throws {
    let run = try #require(WorkflowRun(json: c.value["run"]!))
    #expect(run.isLive == c.value["live"]!.bool!)
    #expect(Workflows.workflowLine(run) == c.value["out"]!.string!)
  }

  /// Cuts inside a surrogate pair (PRD §6.21 known difference): the vectors hold the Swift result, U+FFFD where the TS
  /// keeps the lone surrogate, so a call key over such an input differs from the TS one (`ts`).
  @Test func loneSurrogateCuts() throws {
    let v = Vectors.load("session-state-machine", as: JSONValue.self)["loneSurrogates"]!.expandingRuns
    let reply = v["replyLine"]!
    #expect(SessionStateMachine.replyLine(reply["text"]!.string!) == reply["out"]!.string!)
    let key = v["toolCallKey"]!
    let input = try #require(HookPayload.trimHookPayload(key["payload"]!)["tool_input"]?.object)
    let out = ToolCall.toolCallKey(key["tool"]!.string!, input)
    #expect(out == key["out"]!.string!)
    #expect(out != key["ts"]!.string!)
  }
}
