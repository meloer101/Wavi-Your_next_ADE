// ClaudeDriver (src/main/gui/claude-driver.ts) against a fake DriverIO that records what the driver writes and reports,
// fed the agent's replies in fixtures/fake-claude.mjs's shapes: the handshake, send with images and paths, answers to
// permissions, questions and plans, interrupt, the pickers, stop_task, rewind_files, background work, a replayed
// session, the context readings, turn ends and closing. The cases of claude-driver.test.ts are among them.
import Testing

@testable import WaviKit

@MainActor
private final class FakeIO: DriverIO {
  var writes: [JSONObject] = []
  var writable = true
  var events: [GuiEvent] = []
  var readies = 0
  var sessions: [String] = []
  var contexts: [ContextUsage?] = []
  var runs: [[WorkflowRun]] = []
  var backgroundChanges = 0
  var turnEnds: [TurnOutcome] = []
  var failures: [String] = []
  var images: [String: ImageBlock] = [:]
  var relaunches: [RelaunchChange] = []
  var timers: [(ms: Int, fire: @MainActor () -> Void, cancelled: Bool)] = []

  func write(_ message: JSONObject) -> Bool {
    guard writable else { return false }
    writes.append(message)
    return true
  }
  func emit(_ events: [GuiEvent]) { self.events += events }
  func ready() { readies += 1 }
  func agentSession(_ id: String) { sessions.append(id) }
  func title(_ title: String) {}
  func context(_ context: ContextUsage?) { contexts.append(context) }
  func workflows(_ runs: [WorkflowRun]) { self.runs.append(runs) }
  func backgroundChanged() { backgroundChanges += 1 }
  func turnEnd(_ outcome: TurnOutcome) { turnEnds.append(outcome) }
  func fail(_ reason: String) { failures.append(reason) }
  func image(_ path: String) async -> ImageBlock? { images[path] }
  func relaunch(_ change: RelaunchChange) async -> Bool {
    relaunches.append(change)
    return true
  }

  var schedule: RpcScheduler {
    { [unowned self] ms, fire in
      let index = timers.count
      timers.append((ms, fire, false))
      return { [unowned self] in timers[index].cancelled = true }
    }
  }

  var last: JSONObject { writes.last! }
  func text(_ i: Int) -> String { OrderedJSON.object(writes[i]).stringify() }
  var lastText: String { OrderedJSON.object(last).stringify() }
  /// The request id of the last control request written.
  var lastId: String { last["request_id"]!.string! }

  var configs: [[GuiConfigOption]] {
    events.compactMap {
      if case .config(let c) = $0 { return c }
      return nil
    }
  }
  var lastConfig: [GuiConfigOption] { configs.last ?? [] }
  func current(_ id: String) -> String? { lastConfig.first { $0.id == id }?.current }

  var commandKinds: [String] {
    for event in events.reversed() {
      if case .commands(let list) = event { return list.map { "\($0.name):\($0.kind?.rawValue ?? "")" } }
    }
    return []
  }
}

private func json(_ text: String) -> JSONObject { OrderedJSON.parse(text)!.object! }

/// fake-claude.mjs's `initialize` answer.
private let fakeInit = #"""
  {"commands":[{"name":"review","description":"Review the diff (project)","argumentHint":"[path]"},
  {"name":"research","description":"Research a topic and write a report (user)","argumentHint":"<topic>"}],
  "models":[{"value":"default","displayName":"Default (recommended)","resolvedModel":"claude-opus-fake","supportsEffort":true,"supportedEffortLevels":["low","high","max"],"supportsFastMode":true},
  {"value":"opus","displayName":"Opus","resolvedModel":"claude-opus-fake","supportsEffort":true,"supportedEffortLevels":["low","high","max"],"supportsFastMode":true},
  {"value":"haiku","displayName":"Haiku"}],"current_permission_mode":"default"}
  """#
private let fakeSettings =
  #"{"effective":{"effortLevel":"max"},"sources":[],"applied":{"ultracode":false,"ultracodeRequested":false,"ultracodeAvailable":true}}"#

@MainActor
private final class Harness {
  let io = FakeIO()
  let driver: ClaudeDriver

  init(model: String? = nil, permission: GuiPermission? = nil, answered: Set<String>? = nil, lang: Lang = .zh) {
    driver = createClaudeDriver(
      io: io,
      options: DriverOptions(
        cwd: "/w", model: model, clientVersion: "0", answered: answered, permission: permission, lang: lang),
      schedule: io.schedule, now: { 1_700_000_000_000 })
  }

  func line(_ text: String, replay: Bool = false) { driver.line(json(text), replay: replay) }

  /// Answers the last control request.
  func respond(_ body: String = "{}") {
    line(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(io.lastId)","response":\#(body)}}"#)
  }

  func respondError(_ error: String) {
    line(
      #"{"type":"control_response","response":{"subtype":"error","request_id":"\#(io.lastId)","error":"\#(error)"}}"#)
  }

  /// `start()` and the handshake with fake-claude's answers.
  func ready() {
    driver.start()
    respond(fakeInit)
    respond(fakeSettings)
  }

  /// Waits for the driver's async work to write `count` messages in all.
  func writes(_ count: Int) async {
    for _ in 0..<1000 where io.writes.count < count { await Task.yield() }
  }
}

@MainActor
@Suite struct ClaudeDriverTests {
  @Test func handshakeAsksInitializeThenSettingsAndIsReady() {
    let h = Harness()
    h.driver.start()
    #expect(
      h.io.text(0) == #"{"type":"control_request","request_id":"wavi-loyw3v28-1","request":{"subtype":"initialize"}}"#)
    #expect(h.io.timers.map(\.ms) == [60_000])
    #expect(h.io.readies == 0)
    h.respond(fakeInit)
    #expect(h.io.timers[0].cancelled)
    #expect(h.io.commandKinds == ["review:command", "research:command"])
    #expect(h.io.lastConfig.map(\.id) == ["model", "effort", "permission", "plan", "fast"])
    #expect(h.io.current("model") == "opus")
    #expect(
      h.io.text(1) == #"{"type":"control_request","request_id":"wavi-loyw3v28-2","request":{"subtype":"get_settings"}}"#
    )
    #expect(h.io.timers[1].ms == 10_000)
    h.respond(fakeSettings)
    #expect(h.io.readies == 1)
    #expect(h.io.current("effort") == "max")
    #expect(h.io.lastConfig.map(\.id) == ["model", "effort", "permission", "plan", "fast", "ultracode"])
    // An older Claude without get_settings is ready all the same.
    let old = Harness()
    old.driver.start()
    old.respond(fakeInit)
    old.respondError("unknown")
    #expect(old.io.readies == 1)
    #expect(old.io.current("effort") == "high")
  }

  @Test func aFailedHandshakeIsShown() {
    let timedOut = Harness(lang: .en)
    timedOut.driver.start()
    timedOut.io.timers[0].fire()
    #expect(timedOut.io.failures == ["Claude didn't finish starting up: initialize timed out"])
    let refused = Harness()
    refused.driver.start()
    refused.respondError("unknown")
    #expect(refused.io.failures == ["Claude 没有完成初始化：unknown"])
    let gone = Harness()
    gone.io.writable = false
    gone.driver.start()
    #expect(gone.io.failures == ["Claude 没有完成初始化：the agent is not running"])
    #expect([timedOut, refused, gone].allSatisfy { $0.io.readies == 0 })
  }

  @Test func sendInlinesImagesUpTo20MBAndNamesTheRestByPath() async {
    let h = Harness()
    // 5 MB each, the most Claude takes per image.
    let fiveMb = ImageBlock(mediaType: "image/png", data: String(repeating: "A", count: 6_990_506))
    let shots = (0..<6).map { "/tmp/shot-\($0).png" }
    for shot in shots { h.io.images[shot] = fiveMb }
    #expect(await h.driver.send("look", attachments: shots))
    let content = h.io.last["message"]!["content"]!.array!
    #expect(content.filter { $0["type"] == .string("image") }.count == 4)
    #expect(
      content[0] == .fields([("type", .string("text")), ("text", .string("look\n\n/tmp/shot-4.png\n/tmp/shot-5.png"))]))
    #expect(
      content[1]["source"]
        == .fields([("type", .string("base64")), ("media_type", .string("image/png")), ("data", .string(fiveMb.data))]))
  }

  @Test func sendMarksEveryMessageAsTypedByAPerson() async {
    let h = Harness()
    #expect(await h.driver.send("/archify draw this project", attachments: []))
    #expect(
      h.io.lastText
        == #"{"type":"user","message":{"role":"user","content":"/archify draw this project"},"origin":{"kind":"human"}}"#
    )
    h.io.images["/a.png"] = ImageBlock(mediaType: "image/png", data: "AAAA")
    #expect(await h.driver.send("", attachments: ["/a.png", "/notes.txt"]))
    #expect(h.io.lastText.contains(#""content":[{"type":"text","text":"/notes.txt"},{"type":"image""#))
    #expect(await h.driver.send("", attachments: ["/a.png"]))
    #expect(h.io.lastText.contains(#""content":[{"type":"image""#))
    // Only an empty text is left out next to images (the TS tests `body` for truth).
    #expect(await h.driver.send("  ", attachments: ["/a.png"]))
    #expect(h.io.lastText.contains(#""content":[{"type":"text","text":"  "},{"type":"image""#))
    h.io.writable = false
    #expect(await h.driver.send("x", attachments: []) == false)
  }

  @Test func marksSkillsFromEachTurnsInitOnTheCommands() {
    let h = Harness()
    // A reattached session's kept `initialize` answer.
    h.line(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"old","response":{"commands":[{"name":"compact","description":""},{"name":"research","description":""}],"models":[]}}}"#,
      replay: true)
    #expect(h.io.commandKinds == ["compact:command", "research:command"])
    h.line(
      #"{"type":"system","subtype":"init","session_id":"s","skills":["research"],"slash_commands":["compact","research"]}"#
    )
    #expect(h.io.commandKinds == ["compact:command", "research:skill"])
    let before = h.io.events.count
    h.line(#"{"type":"system","subtype":"init","session_id":"s","skills":["research"]}"#)
    #expect(h.io.events.count == before, "the same skills say nothing new")
    h.line(
      #"{"type":"system","subtype":"commands_changed","commands":[{"name":"research","description":""},{"name":"review","description":""}]}"#
    )
    #expect(h.io.commandKinds == ["research:skill", "review:command"])
    #expect(h.io.sessions == ["s"])
  }

  @Test func reportsTheContextOnceAResultNamesTheWindow() {
    let h = Harness()
    func reply(_ used: Int, _ parent: String = "null") -> String {
      #"{"type":"assistant","parent_tool_use_id":\#(parent),"message":{"id":"m\#(used)","role":"assistant","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":\#(used),"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}}}"#
    }
    h.line(reply(20_000))
    #expect(h.io.contexts.isEmpty)
    h.line(
      #"{"type":"result","subtype":"success","session_id":"s","modelUsage":{"claude-opus-5-5":{"contextWindow":200000}}}"#
    )
    #expect(h.io.contexts.last??.percent == 10)
    #expect(h.io.contexts.last??.usedTokens == 20_000)
    #expect(h.io.contexts.last??.windowTokens == 200_000)
    #expect(h.io.contexts.last??.compactAt == 167_000)
    h.line(reply(5_000, #""toolu_1""#))
    h.line(reply(50_000))
    #expect(h.io.contexts.map { $0?.usedTokens } == [20_000, 50_000])
    h.line(
      #"{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual","pre_tokens":50000}}"#)
    #expect(h.io.contexts.last! == nil)
    // The /compact turn ends with no reply: its result names no model for the window, so the window stays Opus's.
    h.line(
      #"{"type":"result","subtype":"success","session_id":"s","modelUsage":{"claude-haiku-5-5":{"contextWindow":1000000}}}"#
    )
    h.line(reply(30_000))
    #expect(h.io.contexts.last??.percent == 15)
    #expect(h.io.contexts.last??.windowTokens == 200_000)
  }

  @Test func theCompactRuleComesFromTheHost() {
    let io = FakeIO()
    let driver = createClaudeDriver(
      io: io, options: DriverOptions(cwd: "/w", clientVersion: "0", lang: .zh), schedule: io.schedule,
      compactRule: SessionMeta.autoCompactRuleFromEnv(["DISABLE_AUTO_COMPACT": "1"]))
    driver.line(json(#"{"type":"assistant","message":{"model":"m","usage":{"input_tokens":10}}}"#), replay: false)
    driver.line(json(#"{"type":"result","modelUsage":{"m":{"contextWindow":100}}}"#), replay: false)
    #expect(io.contexts == [ContextUsage(percent: 10, usedTokens: 10, windowTokens: 100)])
  }

  @Test func answersAPermissionOnceAndSettlesIt() {
    let h = Harness()
    h.ready()
    h.line(
      #"{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"a.txt","content":"hi"},"permission_suggestions":[{"type":"addRules"}],"tool_use_id":"tu1"}}"#
    )
    guard case .prompt(.permission(let prompt))? = h.io.events.last else {
      Issue.record("no permission prompt")
      return
    }
    #expect(prompt.options.map(\.label) == ["拒绝", "总是允许", "允许"])
    #expect(h.driver.answer(.permission(id: "req-1", optionId: "allow_always", message: nil)))
    #expect(
      h.io.lastText
        == #"{"type":"control_response","response":{"subtype":"success","request_id":"req-1","response":{"behavior":"allow","updatedInput":{"file_path":"a.txt","content":"hi"},"updatedPermissions":[{"type":"addRules"}]}}}"#
    )
    #expect(h.io.events.last == .promptDone(id: "req-1"))
    #expect(h.driver.answer(.permission(id: "req-1", optionId: "allow_once", message: nil)) == false)
    // The tool result that follows settles nothing more.
    let before = h.io.events.count
    h.line(
      #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu1","content":"File created"}]},"parent_tool_use_id":null}"#
    )
    #expect(!h.io.events[before...].contains(.promptDone(id: "req-1")))
    // A write that fails leaves the prompt open.
    h.line(
      #"{"type":"control_request","request_id":"req-2","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"}}}"#
    )
    h.io.writable = false
    #expect(h.driver.answer(.permission(id: "req-2", optionId: "reject_once", message: "no")) == false)
    h.io.writable = true
    #expect(h.driver.answer(.permission(id: "req-2", optionId: "reject_once", message: " not now ")))
    #expect(h.io.lastText.contains(#""response":{"behavior":"deny","message":"not now"}"#))
  }

  @Test func answersAQuestionAndAPlan() {
    let h = Harness(permission: .auto)
    h.ready()
    h.line(
      #"{"type":"control_request","request_id":"req-ask","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"用哪个数据库","multiSelect":false,"options":[{"label":"Postgres"},{"label":"SQLite"}]}]},"permission_suggestions":[],"tool_use_id":"tu-ask"}}"#
    )
    var answers = JSRecord<String>()
    answers["用哪个数据库"] = "Postgres"
    #expect(h.driver.answer(.question(id: "req-ask", answers: answers)))
    #expect(
      h.io.lastText.contains(
        #""response":{"behavior":"allow","updatedInput":{"questions":[{"question":"用哪个数据库","multiSelect":false,"options":[{"label":"Postgres"},{"label":"SQLite"}]}],"answers":{"用哪个数据库":"Postgres"}}}"#
      ))

    h.line(#"{"type":"system","subtype":"init","session_id":"s","model":"claude-opus-fake","permissionMode":"plan"}"#)
    #expect(h.io.current("plan") == "on")
    #expect(h.io.current("permission") == "auto")
    #expect(h.io.current("model") == "opus", "the resolved model is the alias's")
    h.line(
      ###"{"type":"control_request","request_id":"req-plan","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"## 计划"},"permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}],"tool_use_id":"tu-plan"}}"###
    )
    #expect(h.io.events.last == .prompt(.plan(id: "req-plan", plan: "## 计划")))
    #expect(h.driver.answer(.plan(id: "req-plan", decision: .approveAuto, message: nil)))
    #expect(
      h.io.lastText.contains(
        ###""response":{"behavior":"allow","updatedInput":{"plan":"## 计划"},"updatedPermissions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]}"###
      ))
    #expect(h.io.current("plan") == "off")
    #expect(h.io.current("permission") == "accept-edits")
  }

  @Test func interruptsOnlyOnceReady() {
    let h = Harness()
    #expect(h.driver.interrupt() == false)
    #expect(h.io.writes.isEmpty)
    h.ready()
    let timers = h.io.timers.count
    #expect(h.driver.interrupt())
    #expect(h.io.last["request"] == .fields([("subtype", .string("interrupt"))]))
    #expect(h.io.timers.count == timers, "no timeout")
    h.respond()
  }

  @Test func setConfigSendsTheRequestAndReadsUltracodeBack() async {
    let h = Harness()
    h.ready()
    #expect(await h.driver.setConfig("model", value: "gone") == false)
    #expect(await h.driver.setConfig("nope", value: "x") == false)

    let model = Task { await h.driver.setConfig("model", value: "haiku") }
    await h.writes(3)
    #expect(h.io.last["request"] == .fields([("subtype", .string("set_model")), ("model", .string("haiku"))]))
    #expect(h.io.timers.last?.ms == 15_000)
    h.respond()
    await h.writes(4)
    #expect(h.io.last["request"] == .fields([("subtype", .string("get_settings"))]))
    h.respond(#"{"applied":{"ultracode":false,"ultracodeAvailable":false}}"#)
    #expect(await model.value)
    #expect(h.io.current("model") == "haiku")
    #expect(h.io.lastConfig.map(\.id) == ["model", "permission", "plan"])

    // Claude refuses: nothing changes.
    let refused = Task { await h.driver.setConfig("permission", value: "auto") }
    await h.writes(5)
    #expect(h.io.last["request"] == .fields([("subtype", .string("set_permission_mode")), ("mode", .string("auto"))]))
    h.respondError("no")
    #expect(await refused.value == false)
    #expect(h.io.current("permission") == "ask")

    let auto = Task { await h.driver.setConfig("permission", value: "auto") }
    await h.writes(6)
    h.respond()
    #expect(await auto.value)
    #expect(h.io.current("permission") == "auto")

    // 计划 on, a level chosen while planning is where it returns to, 计划 off goes there.
    let planOn = Task { await h.driver.setConfig("plan", value: "on") }
    await h.writes(7)
    #expect(h.io.last["request"] == .fields([("subtype", .string("set_permission_mode")), ("mode", .string("plan"))]))
    h.respond()
    #expect(await planOn.value)
    #expect(h.io.current("plan") == "on")
    #expect(await h.driver.setConfig("permission", value: "full-access"))
    #expect(h.io.writes.count == 7, "no request while planning")
    #expect(h.io.current("permission") == "full-access")
    let planOff = Task { await h.driver.setConfig("plan", value: "off") }
    await h.writes(8)
    #expect(
      h.io.last["request"]
        == .fields([("subtype", .string("set_permission_mode")), ("mode", .string("bypassPermissions"))]))
    h.respond()
    #expect(await planOff.value)
    #expect(h.io.current("plan") == "off")
    #expect(h.io.current("permission") == "full-access")
    // A level or 计划 is a control request, never a relaunch, for Claude.
    #expect(h.io.relaunches.isEmpty)
  }

  @Test func effortKeepsUltracodeAndFastShowsWhyItIsNotServing() async {
    let h = Harness()
    h.ready()
    let on = Task { await h.driver.setConfig("ultracode", value: "on") }
    await h.writes(3)
    #expect(h.io.lastText.contains(#""request":{"subtype":"apply_flag_settings","settings":{"ultracode":true}}"#))
    h.respond()
    await h.writes(4)
    h.respond(#"{"applied":{"ultracode":true,"ultracodeAvailable":true}}"#)
    #expect(await on.value)
    #expect(h.io.current("ultracode") == "on")

    let effort = Task { await h.driver.setConfig("effort", value: "low") }
    await h.writes(5)
    #expect(
      h.io.lastText.contains(
        #""request":{"subtype":"apply_flag_settings","settings":{"effortLevel":"low","ultracode":true}}"#))
    h.respond()
    await h.writes(6)
    h.respond(#"{"applied":{"ultracode":false,"ultracodeAvailable":false}}"#)
    #expect(await effort.value)
    #expect(h.io.current("effort") == "low")
    #expect(h.io.current("ultracode") == nil)

    let fast = Task { await h.driver.setConfig("fast", value: "on") }
    await h.writes(7)
    #expect(h.io.lastText.contains(#""settings":{"fastMode":true}"#))
    h.respond()
    #expect(await fast.value)
    #expect(h.io.current("fast") == "on")
    h.line(
      #"{"type":"result","subtype":"success","session_id":"s","fast_mode_state":"off","fast_mode_disabled_reason":"free"}"#
    )
    #expect(h.io.lastConfig.first { $0.id == "fast" }?.hint == "快速没有生效：免费账户不能用")
    let configs = h.io.configs.count
    h.line(#"{"type":"result","subtype":"success","fast_mode_state":"off","fast_mode_disabled_reason":"free"}"#)
    #expect(h.io.configs.count == configs, "the same reason says nothing new")
    h.line(#"{"type":"result","subtype":"success","fast_mode_state":"on","fast_mode_disabled_reason":"free"}"#)
    #expect(h.io.lastConfig.first { $0.id == "fast" }?.hint == nil)
  }

  @Test func stopTaskAndRewindFiles() async {
    let h = Harness()
    #expect(await h.driver.stopTask("w1") == false)
    #expect(await h.driver.rewindFiles("u1", dryRun: true) == .failed(reason: "the agent is not running"))
    h.ready()

    let stop = Task { await h.driver.stopTask("wtask0001") }
    await h.writes(3)
    #expect(h.io.last["request"] == .fields([("subtype", .string("stop_task")), ("task_id", .string("wtask0001"))]))
    #expect(h.io.timers.last?.ms == 10_000)
    h.respond()
    #expect(await stop.value)

    let dry = Task { await h.driver.rewindFiles("u1", dryRun: true) }
    await h.writes(4)
    #expect(
      h.io.last["request"]
        == .fields([("subtype", .string("rewind_files")), ("user_message_id", .string("u1")), ("dry_run", .bool(true))])
    )
    #expect(h.io.timers.last?.ms == 30_000)
    h.respond(#"{"canRewind":true,"filesChanged":["/tmp/fake/a.txt"],"insertions":1,"deletions":1}"#)
    #expect(await dry.value == .ok(files: 1))

    let real = Task { await h.driver.rewindFiles("u1", dryRun: false) }
    await h.writes(5)
    #expect(
      h.io.last["request"] == .fields([("subtype", .string("rewind_files")), ("user_message_id", .string("u1"))]))
    h.respond(#"{"canRewind":true,"skippedLinks":0}"#)
    #expect(await real.value == .ok(files: 0))

    let none = Task { await h.driver.rewindFiles("u2", dryRun: false) }
    await h.writes(6)
    h.respond(#"{"canRewind":false}"#)
    #expect(await none.value == .failed(reason: "no checkpoint for this message"))
    let said = Task { await h.driver.rewindFiles("u2", dryRun: false) }
    await h.writes(7)
    h.respond(#"{"canRewind":false,"error":"No file checkpoint found"}"#)
    #expect(await said.value == .failed(reason: "No file checkpoint found"))
    let failed = Task { await h.driver.rewindFiles("u2", dryRun: false) }
    await h.writes(8)
    h.respondError("unknown")
    #expect(await failed.value == .failed(reason: "unknown"))
    let late = Task { await h.driver.rewindFiles("u2", dryRun: false) }
    await h.writes(9)
    h.io.timers.last!.fire()
    #expect(await late.value == .failed(reason: "rewind_files timed out"))
  }

  @Test func closingFailsTheRequestsStillWaiting() async {
    let h = Harness()
    h.ready()
    let stop = Task { await h.driver.stopTask("w1") }
    let model = Task { await h.driver.setConfig("model", value: "haiku") }
    await h.writes(4)
    h.driver.closed()
    #expect(await stop.value == false)
    #expect(await model.value == false)
    let cancelled = h.io.timers.suffix(2).allSatisfy(\.cancelled)
    #expect(cancelled)
  }

  @Test func workflowRunsAndBackgroundTasks() {
    let h = Harness()
    h.ready()
    #expect(h.driver.backgroundWork() == false)
    h.line(
      #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"tu-wf","name":"Workflow","input":{"script":"export const meta = { name: 'auth', phases: [{ title: '调研' }] }"}}]},"parent_tool_use_id":null}"#
    )
    h.line(
      #"{"type":"system","subtype":"task_started","task_id":"wtask0001","tool_use_id":"tu-wf","task_type":"local_workflow","workflow_name":"auth"}"#
    )
    #expect(h.driver.backgroundWork())
    #expect(h.io.backgroundChanges == 1)
    #expect(h.io.runs.last?.map(\.name) == ["auth"])
    #expect(h.io.runs.last?.first?.phases == [WorkflowPhase(title: "调研")])
    h.line(#"{"type":"system","subtype":"task_started","task_id":"b1","task_type":"local_bash"}"#)
    #expect(h.io.backgroundChanges == 2)
    #expect(h.io.runs.count == 1)
    h.line(#"{"type":"system","subtype":"task_notification","task_id":"wtask0001","status":"stopped"}"#)
    #expect(h.io.runs.last?.first?.status == .stopped)
    #expect(h.driver.backgroundWork())
    h.line(#"{"type":"system","subtype":"task_updated","task_id":"b1","patch":{"status":"completed"}}"#)
    #expect(h.driver.backgroundWork() == false)
    #expect(h.io.backgroundChanges == 4)
  }

  @Test func turnEnds() {
    let h = Harness()
    h.line(#"{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"s1"}"#)
    h.line(#"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s1"}"#)
    h.line(
      #"{"type":"result","subtype":"error_max_turns","is_error":true,"result":"Reached the limit","session_id":"s2"}"#)
    h.line(#"{"type":"result","subtype":"error","is_error":true,"result":""}"#)
    h.line(#"{"type":"result","subtype":"success","session_id":"s3"}"#, replay: true)
    #expect(
      h.io.turnEnds == [
        TurnOutcome(failed: false), TurnOutcome(failed: false, interrupted: true),
        TurnOutcome(failed: true, message: "Reached the limit"), TurnOutcome(failed: true),
      ])
    #expect(h.io.sessions == ["s1", "s2", "s3"])
    #expect(h.io.events.last == .busy(false, at: nil))
  }

  @Test func aReattachedSessionReplaysWithoutAskingAgain() {
    let h = Harness(answered: ["req-old"])
    // The kept lines: the earlier initialize answer, a prompt already answered, one still open, the turn's message.
    h.line(
      #"{"type":"control_response","response":{"subtype":"success","request_id":"wavi-x-1","response":\#(fakeInit)}}"#,
      replay: true)
    h.line(
      #"{"type":"user","message":{"role":"user","content":"write it"},"uuid":"u1","parent_tool_use_id":null}"#,
      replay: true)
    #expect(h.io.events.contains(.busy(true, at: nil)))
    h.line(
      #"{"type":"control_request","request_id":"req-old","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"tool_use_id":"tu0"}}"#,
      replay: true)
    #expect(!h.io.events.contains { if case .prompt = $0 { return true } else { return false } })
    h.line(
      #"{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"a.txt"},"tool_use_id":"tu1"}}"#,
      replay: true)
    #expect(h.driver.answer(.permission(id: "req-1", optionId: "allow_once", message: nil)))
    h.line(
      #"{"type":"control_request","request_id":"req-2","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"b.txt"},"tool_use_id":"tu2"}}"#,
      replay: true)
    // Its tool result came before we saw it answered: the prompt goes.
    h.line(
      #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu2","content":"done"}]},"parent_tool_use_id":null}"#,
      replay: true)
    #expect(h.io.events.contains(.promptDone(id: "req-2")))
    // Another request type is refused, not on replay.
    let writes = h.io.writes.count
    h.line(#"{"type":"control_request","request_id":"cb-1","request":{"subtype":"hook_callback"}}"#, replay: true)
    #expect(h.io.writes.count == writes)
    h.line(#"{"type":"control_request","request_id":"cb-2","request":{"subtype":"mcp_message"}}"#)
    #expect(
      h.io.lastText
        == #"{"type":"control_response","response":{"subtype":"error","request_id":"cb-2","error":"not supported by Wavi"}}"#
    )
    // The earlier handshake had finished: ready without asking again.
    h.driver.replayed()
    #expect(h.io.readies == 1)
    #expect(h.io.current("model") == "opus")
    // Without it, the handshake runs now.
    let fresh = Harness()
    fresh.driver.replayed()
    #expect(fresh.io.last["request"] == .fields([("subtype", .string("initialize"))]))
  }

  @Test func theStreamReachesTheChat() {
    let h = Harness()
    h.line(
      #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"s"}"#
    )
    h.line(
      #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}},"session_id":"s"}"#
    )
    #expect(h.io.events.last == .live(GuiLive(kind: .text, text: "Hel")))
    h.line(
      #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Hello"}]},"parent_tool_use_id":null}"#
    )
    var state = GuiState()
    state.apply(h.io.events)
    #expect(state.live == nil)
    #expect(state.items == [.text(ChatText(id: "t0", at: 1_700_000_000_000, text: "Hello"))])
  }
}
