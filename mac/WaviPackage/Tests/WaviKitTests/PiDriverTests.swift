// PiDriver (pi-driver.ts) against a fake DriverIO and scheduler, fed Pi's lines as fixtures/fake-pi.mjs sends them
// (Pi 0.84.1, measured 2026-11-08) and as src/main/gui/host.test.ts drives Pi: the handshake, prompts with images or
// paths, extension dialogs answered, abort, model / thinking / permission changes, context readings, a reattach, and
// the process going away.
import Testing

@testable import WaviKit

private let flash =
  #"{"id":"deepseek-v4-flash","name":"DeepSeek V4 Flash","provider":"deepseek","reasoning":true,"input":["text"],"thinkingLevelMap":{"minimal":null,"low":null,"medium":null,"high":"high","max":"max"}}"#
private let pro =
  #"{"id":"deepseek-v4-pro","name":"DeepSeek V4 Pro","provider":"deepseek","reasoning":true,"input":["text","image"],"thinkingLevelMap":{"minimal":null,"low":null,"medium":null,"high":"high","max":"max"}}"#
private let commands =
  #"{"commands":[{"name":"review","description":"Review the diff","source":"prompt"},{"name":"skill:lark","description":"Lark","source":"skill"}]}"#

private func json(_ text: String) -> OrderedJSON { OrderedJSON.parse(text)! }
private func object(_ text: String) -> JSONObject { json(text).object! }

private func state(model: String = flash, session: String? = "fake-pi-session") -> OrderedJSON {
  .fields([
    ("model", json(model)), ("thinkingLevel", .string("high")), ("isStreaming", .bool(false)),
    ("sessionId", session.map(OrderedJSON.string)),
  ])
}

private func confirm(_ id: String, _ tool: String, _ input: String) -> JSONObject {
  let message = #"{"wavi":1,"tool":"\#(tool)","input":\#(input)}"#
  return JSONObject([
    ("type", .string("extension_ui_request")), ("id", .string(id)), ("method", .string("confirm")),
    ("title", .string("Allow \(tool)?")), ("message", .string(message)),
  ])
}

@MainActor
private final class FakeIO: DriverIO {
  var written: [JSONObject] = []
  var writable = true
  var state = GuiState()
  var emitted: [[GuiEvent]] = []
  var readies = 0
  var sessions: [String] = []
  var contexts: [ContextUsage?] = []
  var turnEnds: [TurnOutcome] = []
  var fails: [String] = []
  var images: [String: ImageBlock] = [:]
  var imageAsks: [String] = []
  var relaunches: [RelaunchChange] = []
  var relaunchOK = true

  func write(_ message: JSONObject) -> Bool {
    guard writable else { return false }
    written.append(message)
    return true
  }
  func emit(_ events: [GuiEvent]) {
    emitted.append(events)
    state.apply(events)
  }
  func ready() { readies += 1 }
  func agentSession(_ id: String) { sessions.append(id) }
  func title(_ title: String) {}
  func context(_ context: ContextUsage?) { contexts.append(context) }
  func turnEnd(_ outcome: TurnOutcome) { turnEnds.append(outcome) }
  func fail(_ reason: String) { fails.append(reason) }
  func image(_ path: String) async -> ImageBlock? {
    imageAsks.append(path)
    return images[path]
  }
  func relaunch(_ change: RelaunchChange) async -> Bool {
    relaunches.append(change)
    return relaunchOK
  }

  var types: [String] { written.compactMap { $0["type"]?.string } }
  func text(_ i: Int) -> String { OrderedJSON.object(written[i]).stringify() }
  var last: String { text(written.count - 1) }
}

@MainActor
private final class Harness {
  let io = FakeIO()
  var timers: [(ms: Int, fire: @MainActor () -> Void, cancelled: Bool)] = []
  let driver: PiDriver

  init(
    permission: GuiPermission? = nil, model: String? = nil, answered: Set<String>? = nil, lang: Lang = .zh,
    keep: KeepImage? = nil
  ) {
    let io = io
    var schedule: RpcScheduler!
    driver = createPiDriver(
      io: io,
      options: DriverOptions(
        cwd: "/w", model: model, clientVersion: "0.26.0", answered: answered, permission: permission,
        keepImage: keep, lang: lang),
      schedule: { ms, fire in schedule(ms, fire) }, randomInt: { 5 })
    schedule = { [unowned self] ms, fire in
      let index = timers.count
      timers.append((ms, fire, false))
      return { [unowned self] in timers[index].cancelled = true }
    }
  }

  /// Pi's answer to the newest request of `type`.
  func respond(_ type: String, _ data: OrderedJSON? = nil, error: String? = nil) {
    guard let request = io.written.last(where: { $0["type"]?.string == type }) else {
      Issue.record("no \(type) was sent")
      return
    }
    line(
      .fields([
        ("id", request["id"]), ("type", .string("response")), ("command", .string(type)),
        ("success", .bool(error == nil)), ("data", data), ("error", error.map(OrderedJSON.string)),
      ]))
  }

  func line(_ message: OrderedJSON, replay: Bool = false) { driver.line(message.object!, replay: replay) }
  func line(_ text: String, replay: Bool = false) { driver.line(object(text), replay: replay) }

  /// The handshake with fake-pi.mjs's answers (it knows no `get_available_thinking_levels`).
  func ready(model: String = flash, levels: [String]? = nil) {
    driver.start()
    respond("get_state", state(model: model))
    respond("get_available_models", .fields([("models", .array([json(flash), json(pro)]))]))
    if let levels {
      respond("get_available_thinking_levels", .fields([("levels", .strings(levels))]))
    } else {
      respond("get_available_thinking_levels", error: "Unknown command: get_available_thinking_levels")
    }
    respond("get_commands", json(commands))
  }

  var shown: [String] {
    io.state.config.map { o in "\(o.id)=\(o.current)[\(o.values.map(\.label).joined(separator: "/"))]" }
  }

  var texts: [String] {
    io.state.items.compactMap { item in
      switch item {
      case .user(let u): "user:\(u.text)"
      case .text(let t): "text:\(t.text)"
      case .system(let s): "system:\(s.text)"
      case .tool(let t): "tool:\(t.name) \(t.state.rawValue)"
      default: nil
      }
    }
  }

  /// A reply turn as fake-pi.mjs streams it.
  func reply(_ text: String, stopReason: String = "stop") {
    line(#"{"type":"message_update","assistantMessageEvent":{"type":"text_start","contentIndex":0}}"#)
    line(
      .fields([
        ("type", .string("message_update")),
        ("assistantMessageEvent", .fields([("type", .string("text_delta")), ("delta", .string(text))])),
      ]))
    line(
      .fields([
        ("type", .string("message_update")),
        ("assistantMessageEvent", .fields([("type", .string("text_end")), ("content", .string(text))])),
      ]))
    line(
      .fields([
        ("type", .string("message_end")),
        (
          "message",
          .fields([
            ("role", .string("assistant")), ("content", .array([])), ("stopReason", .string(stopReason)),
          ])
        ),
      ]))
    line(#"{"type":"agent_end","messages":[]}"#)
  }
}

@MainActor
@Suite struct PiDriverTests {
  @Test func handshakeAsksStateModelsLevelsAndCommandsThenReadsTheContext() {
    let h = Harness()
    h.driver.start()
    #expect(h.io.types == ["get_state", "get_available_models", "get_available_thinking_levels", "get_commands"])
    #expect(h.io.text(0) == #"{"id":"w5-0","type":"get_state"}"#)
    #expect(h.io.text(3) == #"{"id":"w5-3","type":"get_commands"}"#)
    #expect(h.timers.map(\.ms) == [60_000, 60_000, 60_000, 60_000])
    // Answers in any order; nothing happens until all four are in.
    h.respond("get_commands", json(commands))
    h.respond("get_available_thinking_levels", error: "Unknown command: get_available_thinking_levels")
    h.respond("get_available_models", .fields([("models", .array([json(flash), json(pro)]))]))
    #expect(h.io.readies == 0 && h.io.emitted.isEmpty)
    h.respond("get_state", state())
    #expect(h.io.sessions == ["fake-pi-session"])
    #expect(
      h.shown == [
        "model=deepseek/deepseek-v4-flash[DeepSeek V4 Flash/DeepSeek V4 Pro]", "effort=high[关/高/最高]",
        "permission=ask[询问/接受编辑/完全访问]",
      ])
    #expect(h.io.state.commands.map { "\($0.name):\($0.kind!.rawValue)" } == ["review:command", "skill:lark:skill"])
    #expect(h.io.readies == 1)
    #expect(h.timers.prefix(4).allSatisfy { $0.cancelled })
    #expect(h.io.last == #"{"id":"w5-4","type":"get_session_stats"}"#)
    // fake-pi.mjs knows no stats before a measured turn: the reading is left as it was.
    h.respond("get_session_stats", error: "Unknown command: get_session_stats")
    #expect(h.io.contexts.isEmpty)
  }

  @Test func theLevelsPiReportsAndTheChosenModelAndLevelWin() {
    let h = Harness(permission: .fullAccess)
    h.ready(model: pro, levels: ["off", "low", "high"])
    #expect(
      h.shown == [
        "model=deepseek/deepseek-v4-pro[DeepSeek V4 Flash/DeepSeek V4 Pro]", "effort=high[关/低/高]",
        "permission=full-access[询问/接受编辑/完全访问]",
      ])
    let en = Harness(lang: .en)
    en.ready()
    #expect(
      en.shown == [
        "model=deepseek/deepseek-v4-flash[DeepSeek V4 Flash/DeepSeek V4 Pro]", "effort=high[Off/High/Max]",
        "permission=ask[Ask/Accept edits/Full access]",
      ])
  }

  @Test func aHandshakeThatFailsSaysWhy() {
    let refused = Harness()
    refused.driver.start()
    refused.respond("get_state", error: "boom")
    refused.respond("get_available_models", error: "x")
    refused.respond("get_available_thinking_levels", error: "x")
    refused.respond("get_commands", error: "x")
    #expect(refused.io.fails == ["Pi 没有回应：boom"])
    #expect(refused.io.readies == 0 && refused.io.emitted.isEmpty)

    let silent = Harness(lang: .en)
    silent.driver.start()
    for timer in silent.timers { timer.fire() }
    #expect(silent.io.fails == ["Pi didn't respond: get_state timed out"])

    let noSession = Harness()
    noSession.driver.start()
    noSession.respond("get_state", state(session: nil))
    noSession.respond("get_available_models", error: "x")
    noSession.respond("get_available_thinking_levels", error: "x")
    noSession.respond("get_commands", error: "x")
    #expect(noSession.io.fails == ["Pi 没有返回会话 id"])
    #expect(noSession.shown == ["permission=ask[询问/接受编辑/完全访问]"])
    #expect(noSession.io.readies == 0)

    let gone = Harness()
    gone.io.writable = false
    gone.driver.start()
    #expect(gone.io.fails == ["Pi 没有回应：the agent is not running"])
  }

  @Test func promptsSendImagesToAModelThatTakesThemAndPathsOtherwise() async {
    let h = Harness()
    #expect(await h.driver.send("early", attachments: []) == false)
    h.ready()
    h.io.images["/tmp/a.png"] = ImageBlock(mediaType: "image/png", data: "AAAA")
    #expect(await h.driver.send("hello", attachments: ["/tmp/a.png"]))
    // DeepSeek V4 Flash takes no images: the image goes as a path, unread.
    #expect(h.io.imageAsks.isEmpty)
    #expect(h.io.last == #"{"id":"w5-5","type":"prompt","message":"hello\n\n/tmp/a.png"}"#)
    #expect(h.io.state.busy)
    h.respond("prompt")
    h.line(#"{"type":"agent_start"}"#)
    h.line(
      #"{"type":"message_end","message":{"role":"user","content":[{"type":"text","text":"hello\n\n/tmp/a.png"}]}}"#)
    h.reply("Hello: hello\n\n/tmp/a.png (deepseek-v4-flash, high)")
    #expect(h.texts == ["user:hello\n\n/tmp/a.png", "text:Hello: hello\n\n/tmp/a.png (deepseek-v4-flash, high)"])
    #expect(!h.io.state.busy)
    #expect(h.io.turnEnds == [TurnOutcome(failed: false)])
    #expect(h.io.types.last == "get_session_stats")

    let p = Harness()
    p.ready(model: pro)
    p.io.images["/tmp/a.png"] = ImageBlock(mediaType: "image/png", data: "AAAA")
    #expect(await p.driver.send("look", attachments: ["/tmp/a.png", "/tmp/b.txt", "/tmp/c.jpg"]))
    #expect(p.io.imageAsks == ["/tmp/a.png", "/tmp/c.jpg"])
    #expect(
      p.io.last
        == #"{"id":"w5-5","type":"prompt","message":"look\n\n/tmp/b.txt\n/tmp/c.jpg","images":[{"type":"image","data":"AAAA","mimeType":"image/png"}]}"#
    )
  }

  @Test func aRefusedPromptEndsTheTurnAsFailed() async {
    let h = Harness()
    h.ready()
    #expect(await h.driver.send("refuse this", attachments: []))
    h.respond("prompt", error: "No API key for deepseek")
    #expect(h.texts == ["system:No API key for deepseek"])
    #expect(!h.io.state.busy)
    #expect(h.io.turnEnds == [TurnOutcome(failed: true, message: "No API key for deepseek")])

    // An error the model reports ends the turn as failed with its message; a retry does not end it.
    #expect(await h.driver.send("again", attachments: []))
    h.respond("prompt")
    h.line(#"{"type":"agent_start"}"#)
    h.line(
      #"{"type":"message_end","message":{"role":"assistant","content":[],"stopReason":"error","errorMessage":"429"}}"#)
    h.line(#"{"type":"agent_end","willRetry":true}"#)
    #expect(h.io.turnEnds.count == 1)
    h.line(#"{"type":"message_end","message":{"role":"assistant","content":[],"stopReason":"error"}}"#)
    h.line(#"{"type":"agent_end"}"#)
    #expect(h.io.turnEnds.last == TurnOutcome(failed: true, message: "Pi 出错了"))
  }

  @Test func wavisConfirmsAreAskedAndAnsweredAndAlwaysAllowLetsTheSameCallThrough() {
    let h = Harness()
    h.ready()
    h.driver.line(confirm("ui-1", "bash", #"{"command":"ls"}"#), replay: false)
    guard case .permission(let prompt)? = h.io.state.prompts.first else {
      Issue.record("no permission card")
      return
    }
    #expect(prompt.tool == "Bash" && prompt.detail == "ls")
    #expect(prompt.options.map(\.label) == ["拒绝", "总是允许", "允许"])
    #expect(!h.driver.answer(.question(id: "ui-1", answers: JSRecord())))
    #expect(h.driver.answer(.permission(id: "ui-1", optionId: "allow", message: nil)))
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"ui-1","confirmed":true}"#)
    #expect(h.io.state.prompts.isEmpty)
    #expect(!h.driver.answer(.permission(id: "ui-1", optionId: "allow", message: nil)))

    h.driver.line(confirm("ui-2", "bash", #"{"command":"ls"}"#), replay: false)
    #expect(h.driver.answer(.permission(id: "ui-2", optionId: "always", message: nil)))
    let before = h.io.emitted.count
    h.driver.line(confirm("ui-3", "bash", #"{"command":"ls"}"#), replay: false)
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"ui-3","confirmed":true}"#)
    #expect(h.io.emitted.count == before)
    // Another call is still asked; 拒绝 answers false.
    h.driver.line(confirm("ui-4", "bash", #"{"command":"rm -rf build"}"#), replay: false)
    #expect(h.io.state.prompts.map(\.id) == ["ui-4"])
    #expect(h.driver.answer(.permission(id: "ui-4", optionId: "reject", message: nil)))
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"ui-4","confirmed":false}"#)
  }

  @Test func otherExtensionsDialogsAreQuestions() {
    let h = Harness()
    h.ready()
    h.line(#"{"type":"extension_ui_request","id":"s","method":"select","title":"Pick one","options":["A","B"]}"#)
    h.line(#"{"type":"extension_ui_request","id":"c","method":"confirm","title":"Trust?","message":"Load .pi/ext.ts"}"#)
    h.line(#"{"type":"extension_ui_request","id":"n","method":"notify","message":"hi"}"#)
    #expect(h.io.state.prompts.map(\.id) == ["s", "c"])
    var answers = JSRecord<String>()
    answers["Pick one"] = "B"
    #expect(h.driver.answer(.question(id: "s", answers: answers)))
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"s","value":"B"}"#)
    var yes = JSRecord<String>()
    yes["Trust?\n\nLoad .pi/ext.ts"] = "是"
    #expect(h.driver.answer(.question(id: "c", answers: yes)))
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"c","confirmed":true}"#)
    #expect(h.io.state.prompts.isEmpty)
    // A write that fails leaves the card up.
    h.line(#"{"type":"extension_ui_request","id":"i","method":"input","title":"Name?"}"#)
    h.io.writable = false
    #expect(!h.driver.answer(.question(id: "i", answers: JSRecord())))
    #expect(h.io.state.prompts.map(\.id) == ["i"])
  }

  @Test func interruptCancelsTheDialogsAndAborts() async {
    let h = Harness()
    #expect(!h.driver.interrupt())
    h.ready()
    #expect(await h.driver.send("bash slow", attachments: []))
    h.respond("prompt")
    h.line(#"{"type":"agent_start"}"#)
    h.line(#"{"type":"tool_execution_start","toolCallId":"call1","toolName":"bash","args":{"command":"ls"}}"#)
    h.driver.line(confirm("ui-1", "bash", #"{"command":"ls"}"#), replay: false)
    #expect(h.io.state.prompts.count == 1)
    let timers = h.timers.count
    #expect(h.driver.interrupt())
    #expect(Array(h.io.types.suffix(2)) == ["extension_ui_response", "abort"])
    #expect(h.io.text(h.io.written.count - 2) == #"{"type":"extension_ui_response","id":"ui-1","cancelled":true}"#)
    #expect(h.timers.count == timers + 1 && h.timers.last?.ms == 15_000)
    #expect(h.io.state.prompts.isEmpty)
    h.respond("abort")
    #expect(h.timers.last?.cancelled == true)
    h.line(#"{"type":"message_end","message":{"role":"assistant","content":[],"stopReason":"aborted"}}"#)
    h.line(#"{"type":"agent_end","messages":[]}"#)
    #expect(h.texts.last == "system:已中断")
    #expect(!h.io.state.busy)
    #expect(h.io.turnEnds == [TurnOutcome(failed: false)])
  }

  @Test func acceptEditsIsWavisOwnAndLetsAWaitingEditThrough() async {
    let h = Harness()
    h.ready()
    h.driver.line(
      confirm("ui-1", "edit", #"{"path":"a.txt","edits":[{"oldText":"hello","newText":"hi"}]}"#), replay: false)
    h.driver.line(confirm("ui-2", "bash", #"{"command":"ls"}"#), replay: false)
    guard case .permission(let edit)? = h.io.state.prompts.first else {
      Issue.record("no permission card")
      return
    }
    #expect(edit.tool == "Edit" && edit.detail == "a.txt" && edit.diff?.added == 1 && edit.diff?.removed == 1)
    #expect(await h.driver.setConfig("permission", value: "auto") == false)
    #expect(await h.driver.setConfig("permission", value: "ask"))
    #expect(await h.driver.setConfig("permission", value: "accept-edits"))
    #expect(h.io.relaunches.isEmpty)
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"ui-1","confirmed":true}"#)
    #expect(h.io.state.prompts.map(\.id) == ["ui-2"])
    #expect(h.shown.last == "permission=accept-edits[询问/接受编辑/完全访问]")
    // A new edit goes through without asking; a command is still asked.
    h.driver.line(confirm("ui-3", "write", #"{"path":"b.txt","content":"x"}"#), replay: false)
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"ui-3","confirmed":true}"#)
    #expect(await h.driver.setConfig("permission", value: "full-access"))
    #expect(h.io.last == #"{"type":"extension_ui_response","id":"ui-2","confirmed":true}"#)
    #expect(h.io.state.prompts.isEmpty)

    let full = Harness(permission: .fullAccess)
    full.ready()
    full.driver.line(confirm("ui-1", "bash", #"{"command":"ls"}"#), replay: false)
    #expect(full.io.last == #"{"type":"extension_ui_response","id":"ui-1","confirmed":true}"#)
    #expect(full.io.state.prompts.isEmpty)
  }

  @Test func aModelOrThinkingChangeRelaunchesPiAndIsRevertedWhenItCannot() async {
    let h = Harness()
    h.ready(levels: ["off", "high"])
    #expect(h.shown[1] == "effort=high[关/高]")
    #expect(await h.driver.setConfig("effort", value: "high"))
    #expect(await h.driver.setConfig("effort", value: "max") == false)
    #expect(await h.driver.setConfig("effort", value: "off"))
    #expect(h.io.relaunches == [RelaunchChange(permission: .ask, plan: false)])
    #expect(h.shown[1] == "effort=off[关/高]")
    // Another model's levels are its own until Pi runs it; the level is kept when it takes it.
    #expect(await h.driver.setConfig("model", value: "deepseek/deepseek-v4-pro"))
    #expect(h.shown[0] == "model=deepseek/deepseek-v4-pro[DeepSeek V4 Flash/DeepSeek V4 Pro]")
    #expect(h.shown[1] == "effort=off[关/高/最高]")
    h.io.relaunchOK = false
    #expect(await h.driver.setConfig("effort", value: "max") == false)
    #expect(h.io.relaunches.count == 3)
    #expect(h.shown[1] == "effort=off[关/高/最高]")
    #expect(await h.driver.setConfig("model", value: "deepseek/deepseek-v4-flash") == false)
    #expect(h.shown[0] == "model=deepseek/deepseek-v4-pro[DeepSeek V4 Flash/DeepSeek V4 Pro]")
    #expect(await h.driver.setConfig("model", value: "nope/none") == false)
    #expect(await h.driver.setConfig("plan", value: "on") == false)
  }

  @Test func theContextIsAskedAfterATurnAndAfterACompaction() {
    let h = Harness()
    h.ready()
    h.respond("get_session_stats", error: "Unknown command: get_session_stats")
    h.line(#"{"type":"agent_end","messages":[]}"#)
    h.respond(
      "get_session_stats",
      json(
        #"{"sessionId":"fake-pi-session","tokens":{"total":70000},"cost":0,"contextUsage":{"tokens":60000,"contextWindow":200000,"percent":30}}"#
      ))
    #expect(h.io.contexts == [ContextUsage(percent: 30, usedTokens: 60000, windowTokens: 200000)])
    h.line(#"{"type":"compaction_end"}"#)
    h.respond("get_session_stats", json(#"{"contextUsage":{"tokens":null,"contextWindow":200000,"percent":null}}"#))
    #expect(h.io.contexts.count == 2 && h.io.contexts[1] == nil)
    let sent = h.io.written.count
    h.line(#"{"type":"agent_end","willRetry":true}"#)
    h.line(#"{"type":"agent_end"}"#, replay: true)
    #expect(h.io.written.count == sent)
  }

  @Test func aReattachReadsTheEarlierAnswersAndReleasesWhatTheLevelAllows() {
    let h = Harness(permission: .acceptEdits, answered: ["ui-0"])
    h.line(
      #"{"id":"w1-0","type":"response","command":"get_state","success":true,"data":{"sessionId":"pi-1","model":{"provider":"deepseek","id":"deepseek-v4-flash"},"thinkingLevel":"high"}}"#,
      replay: true)
    h.line(
      .fields([
        ("id", .string("w1-1")), ("type", .string("response")), ("command", .string("get_available_models")),
        ("success", .bool(true)), ("data", .fields([("models", .array([json(flash), json(pro)]))])),
      ]), replay: true)
    h.line(
      #"{"id":"w1-3","type":"response","command":"get_commands","success":true,"data":\#(commands)}"#, replay: true)
    // An earlier turn's end: no turn end and no context reading while replaying.
    h.line(#"{"type":"agent_end"}"#, replay: true)
    h.driver.line(confirm("ui-0", "bash", #"{"command":"pwd"}"#), replay: true)
    h.driver.line(confirm("ui-1", "edit", #"{"path":"a.txt","edits":[]}"#), replay: true)
    h.driver.line(confirm("ui-2", "bash", #"{"command":"ls"}"#), replay: true)
    #expect(h.io.sessions == ["pi-1"])
    #expect(h.io.written.isEmpty && h.io.turnEnds.isEmpty)
    h.driver.replayed()
    #expect(h.io.types == ["extension_ui_response", "get_session_stats"])
    #expect(h.io.text(0) == #"{"type":"extension_ui_response","id":"ui-1","confirmed":true}"#)
    #expect(h.io.state.prompts.map(\.id) == ["ui-2"])
    #expect(h.io.readies == 1)
    #expect(h.shown[0] == "model=deepseek/deepseek-v4-flash[DeepSeek V4 Flash/DeepSeek V4 Pro]")
    #expect(h.io.state.commands.count == 2)

    // No earlier get_state among the kept lines: the handshake runs again.
    let fresh = Harness()
    fresh.driver.replayed()
    #expect(fresh.io.types == ["get_state", "get_available_models", "get_available_thinking_levels", "get_commands"])
  }

  @Test func whenTheProcessGoesWaitingRequestsFail() async {
    let h = Harness()
    h.ready()
    #expect(await h.driver.send("slow", attachments: []))
    h.driver.closed()
    #expect(h.texts == ["system:the agent is not running"])
    #expect(!h.io.state.busy)
    #expect(h.io.turnEnds == [TurnOutcome(failed: true, message: "the agent is not running")])
    #expect(h.timers.allSatisfy { $0.cancelled })
    // A response after that is nobody's.
    h.respond("prompt")
    #expect(h.io.turnEnds.count == 1)
  }
}

extension PiDriverTests {
  @Test func holdsItsHostWeakly() async {
    var io: FakeIO? = FakeIO()
    weak var gone = io
    let driver = createPiDriver(
      io: io!, options: DriverOptions(cwd: "/w", clientVersion: "0.26.0", lang: .zh), schedule: { _, _ in {} })
    io = nil
    #expect(gone == nil)
    driver.start()
    #expect(!(await driver.send("x", attachments: [])))
  }
}
