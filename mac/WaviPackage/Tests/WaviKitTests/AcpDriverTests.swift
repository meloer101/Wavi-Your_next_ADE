// AcpDriver (src/main/gui/acp-driver.ts) against a fake host and a scripted agent whose messages have the shapes of
// src/main/gui/fixtures/fake-acp.mjs; the cases follow src/main/gui/host.test.ts 「GuiHost · ACP」: the handshake
// (session/new, session/load, session/resume), prompts with image blocks or paths, permission requests (asked,
// auto-allowed by level), launch-argument levels that relaunch, plan mode, pickers, cancel, usage, titles, replay, close.
import Testing

@testable import WaviKit

@MainActor
private final class FakeIO: DriverIO {
  var written: [JSONObject] = []
  var writable = true
  var state = GuiState()
  var busyEvents: [Bool] = []
  var readies = 0
  var sessions: [String] = []
  var titles: [String] = []
  var contexts: [ContextUsage?] = []
  var noReplays = 0
  var turns: [TurnOutcome] = []
  var failures: [String] = []
  var relaunches: [RelaunchChange] = []
  var relaunchResult = true
  var pictures: [String: ImageBlock] = [:]

  func write(_ message: JSONObject) -> Bool {
    guard writable else { return false }
    written.append(message)
    return true
  }
  func emit(_ events: [GuiEvent]) {
    for case .busy(let on, _) in events { busyEvents.append(on) }
    state.apply(events)
  }
  func ready() { readies += 1 }
  func agentSession(_ id: String) { sessions.append(id) }
  func title(_ title: String) { titles.append(title) }
  func context(_ context: ContextUsage?) { contexts.append(context) }
  func noReplay() { noReplays += 1 }
  func turnEnd(_ outcome: TurnOutcome) { turns.append(outcome) }
  func fail(_ reason: String) { failures.append(reason) }
  func image(_ path: String) async -> ImageBlock? { pictures[path] }
  func relaunch(_ change: RelaunchChange) async -> Bool {
    relaunches.append(change)
    return relaunchResult
  }
}

/// fake-acp.mjs's `configOptions()` with `picked`.
private func configOptions(model: String = "m1", effort: String = "high", mode: String = "agent") -> String {
  """
  [{"id":"model","type":"select","category":"model","name":"Model","currentValue":"\(model)","options":[{"group":"fast","name":"Fast","options":[{"value":"m1","name":"M1"}]},{"value":"m2","name":"M2"}]},\
  {"id":"reasoning_effort","type":"select","name":"Reasoning Effort","currentValue":"\(effort)","options":[{"value":"high","name":"High"},{"value":"low","name":"Low"}]},\
  {"id":"mode","type":"select","category":"mode","name":"Mode","currentValue":"\(mode)","options":[{"value":"agent","name":"Agent"},{"value":"plan","name":"Plan"},{"value":"ask","name":"Ask"}]}]
  """
}

private let loadCaps =
  #"{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":false}},"authMethods":[]}"#
private let resumeCaps =
  #"{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"close":{},"list":{},"resume":{}},"promptCapabilities":{"image":false}},"authMethods":[]}"#
private let imageCaps = #"{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":true}}}"#
private let permissionOptions =
  #"[{"optionId":"yes","name":"Allow","kind":"allow_once"},{"optionId":"no","name":"Reject","kind":"reject_once"}]"#

private func options(
  resume: String? = nil, model: String? = nil, permission: GuiPermission? = nil, plan: Bool? = nil,
  launch: GuiLaunchPermissionSupport? = nil, answered: Set<String>? = nil, lang: Lang = .zh
) -> DriverOptions {
  DriverOptions(
    cwd: "/repo", resume: resume, model: model, clientVersion: "1.2.3", answered: answered, permission: permission,
    plan: plan, launchPermission: launch, lang: lang)
}

@MainActor
private final class Harness {
  let io = FakeIO()
  var timers: [(ms: Int, fire: @MainActor () -> Void)] = []
  private(set) var driver: AcpDriver!

  init(_ options: DriverOptions = options(), label: String = "Grok") {
    driver = createAcpDriver(
      io: io, options: options, label: label,
      schedule: { [unowned self] ms, fire in
        timers.append((ms, fire))
        return {}
      }, now: { 5 }, firstRpcId: 1)
  }

  /// Lets the driver's tasks run until `condition` holds.
  func until(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<2000 {
      if condition() { return true }
      await Task.yield()
    }
    return condition()
  }

  func settle() async { for _ in 0..<100 { await Task.yield() } }

  func last(_ method: String) -> JSONObject? { io.written.last { $0["method"]?.string == method } }

  func text(_ message: JSONObject?) -> String { message.map { OrderedJSON.object($0).stringify() } ?? "nil" }

  /// One line from the agent.
  func agent(_ json: String, replay: Bool = false) {
    driver.line(OrderedJSON.parse(json)!.object!, replay: replay)
  }

  func update(_ update: String, replay: Bool = false) {
    agent(
      #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"acp-session-1","update":\#(update)}}"#,
      replay: replay)
  }

  /// Waits for the driver's `method` request and answers it.
  func reply(_ method: String, _ result: String) async {
    #expect(await until { last(method) != nil }, "\(method) sent")
    guard let id = last(method)?["id"]?.number else { return }
    agent(#"{"jsonrpc":"2.0","id":\#(JSNumber.string(id)),"result":\#(result)}"#)
  }

  func replyError(_ method: String, _ message: String) async {
    #expect(await until { last(method) != nil }, "\(method) sent")
    guard let id = last(method)?["id"]?.number else { return }
    agent(#"{"jsonrpc":"2.0","id":\#(JSNumber.string(id)),"error":{"code":-32000,"message":"\#(message)"}}"#)
  }

  /// start → initialize → session/new, answered as fake-acp.mjs does.
  func handshake(caps: String = loadCaps, session: String? = nil) async {
    driver.start()
    await reply("initialize", caps)
    await reply("session/new", session ?? #"{"sessionId":"acp-session-1","configOptions":\#(configOptions())}"#)
    #expect(await until { io.readies == 1 }, "ready")
  }

  var pickers: [String] {
    io.state.config.map {
      "\($0.category.rawValue):\($0.id)=\($0.current)[\($0.values.map(\.label).joined(separator: "/"))]"
    }
  }

  var texts: [String] {
    io.state.items.compactMap {
      switch $0 {
      case .user(let u): "user:\(u.text)"
      case .text(let t): "text:\(t.text)"
      case .system(let s): "system:\(s.text)"
      default: nil
      }
    }
  }

  var tools: [ChatTool] {
    io.state.items.compactMap {
      if case .tool(let t) = $0 { return t }
      return nil
    }
  }

  var permission: GuiPermissionPrompt? {
    if case .permission(let p)? = io.state.prompts.first { return p }
    return nil
  }
}

@MainActor
@Suite struct AcpDriverTests {
  @Test func handshakesAndShowsOneSetOfPickers() async {
    let h = Harness()
    h.driver.start()
    #expect(await h.until { h.last("initialize") != nil })
    #expect(
      h.text(h.last("initialize"))
        == #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false},"clientInfo":{"name":"wavi","title":"Wavi","version":"1.2.3"}}}"#
    )
    await h.reply("initialize", loadCaps)
    #expect(await h.until { h.last("session/new") != nil })
    #expect(
      h.text(h.last("session/new"))
        == #"{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/repo","mcpServers":[]}}"#)
    #expect(h.timers.map(\.ms) == [60_000, 60_000])
    await h.reply("session/new", #"{"sessionId":"acp-session-1","configOptions":\#(configOptions())}"#)
    h.update(
      #"{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"plan","description":"Make a plan","input":{"hint":"what"}}]}"#
    )
    #expect(await h.until { h.io.readies == 1 })
    #expect(h.io.sessions == ["acp-session-1"])
    #expect(h.io.noReplays == 0)
    #expect(
      h.io.state.commands == [
        GuiCommand(name: "plan", description: "Make a plan", argumentHint: "what", kind: .command)
      ])
    // The model list comes flat out of its group; plan leaves the mode list for 计划; no 自动 (no launch argument).
    #expect(
      h.pickers == [
        "model:model=m1[M1/M2]", "thought_level:reasoning_effort=high[高/低]", "mode:mode=agent[Agent/Ask]",
        "permission:permission=ask[询问/接受编辑/完全访问]", "plan:plan=off[关/开]",
      ])
  }

  @Test func refusesFsAndTerminalRequests() async {
    let h = Harness()
    await h.handshake()
    let before = h.io.written.count
    h.agent(
      #"{"jsonrpc":"2.0","id":1001,"method":"fs/read_text_file","params":{"sessionId":"acp-session-1","path":"/etc/hosts"}}"#
    )
    h.agent(#"{"jsonrpc":"2.0","id":1002,"method":"terminal/create","params":{}}"#, replay: true)
    #expect(h.io.written.count == before + 1)
    #expect(
      h.text(h.io.written.last)
        == #"{"jsonrpc":"2.0","id":1001,"error":{"code":-32601,"message":"fs/read_text_file is not supported by Wavi"}}"#
    )
  }

  @Test func sendsAPromptWithItsAttachmentsAsPathsWhenTheAgentTakesNoImages() async {
    let h = Harness()
    await h.handshake()
    h.io.pictures["/tmp/a.png"] = ImageBlock(mediaType: "image/png", data: "AAAA")
    #expect(await h.driver.send("fs please", attachments: ["/tmp/a.png"]))
    #expect(
      h.text(h.last("session/prompt"))
        == #"{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"acp-session-1","prompt":[{"type":"text","text":"fs please\n\n/tmp/a.png"}]}}"#
    )
    #expect(h.io.state.busy)
    #expect(h.texts == ["user:fs please\n\n/tmp/a.png"])
    if case .user(let u)? = h.io.state.items.first {
      #expect(u.images == 0)
      #expect(u.attachments == nil)
    }
  }

  @Test func sendsPicturesAsImageBlocksWhenTheAgentTakesThem() async {
    let h = Harness()
    await h.handshake(caps: imageCaps)
    h.io.pictures["/tmp/a.png"] = ImageBlock(mediaType: "image/png", data: "AAAA")
    #expect(await h.driver.send("look", attachments: ["/tmp/a.png", "/tmp/notes.txt"]))
    #expect(
      h.text(h.last("session/prompt"))
        == #"{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"acp-session-1","prompt":[{"type":"text","text":"look\n\n/tmp/notes.txt"},{"type":"image","mimeType":"image/png","data":"AAAA"}]}}"#
    )
    if case .user(let u)? = h.io.state.items.first {
      #expect(u.id == "u-sent-1")
      #expect(u.images == 1)
      #expect(u.attachments == ["/tmp/a.png"])
    } else {
      Issue.record("no user item")
    }
  }

  @Test func notReadyNothingIsSent() async {
    let h = Harness()
    #expect(!(await h.driver.send("x", attachments: [])))
    #expect(!h.driver.interrupt())
    #expect(!(await h.driver.setConfig("model", value: "m2")))
    #expect(h.io.written.isEmpty)
  }

  @Test func asksAPermissionAndAnswersIt() async {
    let h = Harness()
    await h.handshake()
    #expect(await h.driver.send("run ls", attachments: []))
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi "}}"#)
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"there (m1, agent)"}}"#)
    h.update(#"{"sessionUpdate":"tool_call","toolCallId":"call1","title":"ls","kind":"execute","status":"pending"}"#)
    h.agent(
      #"{"jsonrpc":"2.0","id":1001,"method":"session/request_permission","params":{"sessionId":"acp-session-1","toolCall":{"toolCallId":"call1","title":"ls","kind":"execute"},"options":\#(permissionOptions)}}"#
    )
    let prompt = h.permission
    #expect(prompt?.id == "1001")
    #expect(prompt?.tool == "Bash")
    #expect(prompt?.detail == "ls")
    #expect(prompt?.options.map(\.id) == ["no", "yes"])
    #expect(!h.driver.answer(.permission(id: "other", optionId: "yes", message: nil)))
    #expect(h.driver.answer(.permission(id: "1001", optionId: "yes", message: nil)))
    #expect(
      h.text(h.io.written.last)
        == #"{"jsonrpc":"2.0","id":1001,"result":{"outcome":{"outcome":"selected","optionId":"yes"}}}"#)
    #expect(h.io.state.prompts.isEmpty)
    #expect(!h.driver.answer(.permission(id: "1001", optionId: "yes", message: nil)), "answered once")
    h.update(
      #"{"sessionUpdate":"tool_call_update","toolCallId":"call1","status":"completed","content":[{"type":"content","content":{"type":"text","text":"a.txt"}}]}"#
    )
    await h.reply("session/prompt", #"{"stopReason":"end_turn"}"#)
    #expect(h.io.turns == [TurnOutcome(failed: false)])
    #expect(!h.io.state.busy)
    #expect(h.texts == ["user:run ls", "text:Hi there (m1, agent)"])
    #expect(h.tools.first?.name == "Bash")
    #expect(h.tools.first?.state == .ok)
    #expect(h.tools.first?.output == "a.txt")
  }

  @Test func answersFileChangesItselfUnderAcceptEditsAndEverythingUnderFullAccess() async {
    let h = Harness()
    await h.handshake()
    #expect(await h.driver.setConfig("permission", value: "accept-edits"))
    #expect(!(await h.driver.setConfig("permission", value: "auto")), "no 自动 without a launch argument")
    #expect(h.pickers[3] == "permission:permission=accept-edits[询问/接受编辑/完全访问]")
    #expect(h.io.relaunches.isEmpty)
    let request = { (id: Int, kind: String) in
      #"{"jsonrpc":"2.0","id":\#(id),"method":"session/request_permission","params":{"sessionId":"acp-session-1","toolCall":{"toolCallId":"c\#(id)","title":"x","kind":"\#(kind)"},"options":\#(permissionOptions)}}"#
    }
    h.agent(request(1001, "edit"))
    #expect(
      h.text(h.io.written.last)
        == #"{"jsonrpc":"2.0","id":1001,"result":{"outcome":{"outcome":"selected","optionId":"yes"}}}"#)
    #expect(h.io.state.prompts.isEmpty)
    #expect(h.tools.map(\.id) == ["c1001"])
    h.agent(request(1002, "execute"))
    #expect(h.permission?.id == "1002")
    #expect(h.driver.answer(.permission(id: "1002", optionId: "no", message: nil)))
    #expect(await h.driver.setConfig("permission", value: "full-access"))
    h.agent(request(1003, "execute"))
    #expect(
      h.text(h.io.written.last)
        == #"{"jsonrpc":"2.0","id":1003,"result":{"outcome":{"outcome":"selected","optionId":"yes"}}}"#)
    #expect(h.io.state.prompts.isEmpty)
    // A replayed request is never answered by Wavi: it is shown.
    let count = h.io.written.count
    h.agent(request(1004, "execute"), replay: true)
    #expect(h.io.written.count == count)
    #expect(h.permission?.id == "1004")
  }

  @Test func aRememberedLevelThisAgentLacksStartsAtAsk() async {
    let h = Harness(options(permission: .auto))
    await h.handshake()
    #expect(h.pickers[3] == "permission:permission=ask[询问/接受编辑/完全访问]")
    let edits = Harness(options(permission: .fullAccess))
    await edits.handshake()
    #expect(edits.pickers[3] == "permission:permission=full-access[询问/接受编辑/完全访问]")
  }

  @Test func relaunchesWhenAutoOrPlanIsALaunchArgument() async {
    // Grok: 自动 and 计划 are launch arguments.
    let h = Harness(options(launch: GuiLaunchPermissionSupport(auto: true, plan: true, perLevel: false)))
    await h.handshake()
    #expect(Array(h.pickers.suffix(2)) == ["permission:permission=ask[询问/接受编辑/自动/完全访问]", "plan:plan=off[关/开]"])
    // The agent's plan mode still leaves its mode list; 计划 is the launch argument's.
    #expect(h.pickers[2] == "mode:mode=agent[Agent/Ask]")
    // 询问 ↔ 接受编辑 is Wavi's: no restart.
    #expect(await h.driver.setConfig("permission", value: "accept-edits"))
    #expect(h.io.relaunches.isEmpty)
    #expect(await h.driver.setConfig("permission", value: "auto"))
    #expect(h.io.relaunches == [RelaunchChange(permission: .auto, plan: false)])
    h.io.relaunchResult = false
    #expect(!(await h.driver.setConfig("plan", value: "on")))
    #expect(h.io.relaunches.last == RelaunchChange(permission: .acceptEdits, plan: true))
    #expect(await h.driver.setConfig("plan", value: "off"), "already off")
    #expect(h.io.relaunches.count == 2)

    // Planning: the plan argument holds, a level change does not restart.
    let planning = Harness(
      options(
        permission: .auto, plan: true, launch: GuiLaunchPermissionSupport(auto: true, plan: true, perLevel: false)))
    await planning.handshake()
    #expect(Array(planning.pickers.suffix(2)) == ["permission:permission=auto[询问/接受编辑/自动/完全访问]", "plan:plan=on[关/开]"])
    #expect(planning.last("session/set_config_option") == nil, "计划 is not the agent's mode here")
    #expect(await planning.driver.setConfig("permission", value: "ask"))
    #expect(planning.io.relaunches.isEmpty)
  }

  @Test func deepSeekHarnessRelaunchesOnEveryLevelChange() async {
    let h = Harness(
      options(
        resume: "dsh-old",
        launch: GuiLaunchPermissionSupport(auto: false, plan: false, perLevel: true, levels: [.ask, .fullAccess])))
    h.driver.start()
    await h.reply("initialize", resumeCaps)
    #expect(await h.until { h.io.noReplays == 1 })
    await h.reply("session/resume", #"{"configOptions":\#(configOptions())}"#)
    #expect(await h.until { h.io.readies == 1 })
    #expect(h.last("session/new") == nil)
    #expect(
      h.text(h.last("session/resume"))
        == #"{"jsonrpc":"2.0","id":2,"method":"session/resume","params":{"sessionId":"dsh-old","cwd":"/repo","mcpServers":[]}}"#
    )
    #expect(h.io.sessions == ["dsh-old"])
    #expect(h.texts.isEmpty)
    #expect(h.pickers.contains("permission:permission=ask[询问/完全访问]"))
    #expect(await h.driver.setConfig("permission", value: "ask"))
    #expect(h.io.relaunches.isEmpty)
    #expect(await h.driver.setConfig("permission", value: "full-access"))
    #expect(h.io.relaunches == [RelaunchChange(permission: .fullAccess, plan: false)])
    #expect(!(await h.driver.setConfig("permission", value: "accept-edits")))
  }

  @Test func aFailedResumeStartsANewConversationAndSaysSo() async {
    let h = Harness(options(resume: "dsh-gone"))
    h.driver.start()
    await h.reply("initialize", resumeCaps)
    await h.replyError("session/resume", "unknown session")
    await h.reply("session/new", #"{"sessionId":"acp-session-1","configOptions":\#(configOptions())}"#)
    #expect(await h.until { h.io.readies == 1 })
    #expect(h.io.sessions == ["acp-session-1"])
    #expect(h.texts == ["system:没能接上之前的对话，已开始新对话"])
  }

  @Test func resumesWithSessionLoadWhichReplaysTheConversation() async {
    let h = Harness(options(resume: "acp-old"))
    h.driver.start()
    await h.reply("initialize", loadCaps)
    #expect(await h.until { h.last("session/load") != nil })
    #expect(
      h.text(h.last("session/load"))
        == #"{"jsonrpc":"2.0","id":2,"method":"session/load","params":{"sessionId":"acp-old","cwd":"/repo","mcpServers":[]}}"#
    )
    h.update(#"{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"earlier question"}}"#)
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"earlier answer"}}"#)
    await h.reply("session/load", #"{"configOptions":\#(configOptions())}"#)
    #expect(await h.until { h.io.readies == 1 })
    #expect(h.io.sessions == ["acp-old"])
    #expect(h.texts == ["user:earlier question", "text:earlier answer"])
    #expect(h.io.state.live == nil)
    #expect(!h.io.state.busy)
    #expect(h.last("session/new") == nil)
  }

  @Test func aFailedLoadStartsANewConversation() async {
    let h = Harness(options(resume: "acp-old"))
    h.driver.start()
    await h.reply("initialize", loadCaps)
    await h.replyError("session/load", "gone")
    await h.reply("session/new", #"{"sessionId":"acp-session-1","configOptions":\#(configOptions())}"#)
    #expect(await h.until { h.io.readies == 1 })
    #expect(h.io.sessions == ["acp-session-1"])
  }

  @Test func handshakeFailures() async {
    let initFailed = Harness()
    initFailed.driver.start()
    await initFailed.replyError("initialize", "boom")
    #expect(await initFailed.until { !initFailed.io.failures.isEmpty })
    #expect(initFailed.io.failures == ["Grok 没有完成初始化：boom"])

    let timedOut = Harness(options(lang: .en), label: "Gemini")
    timedOut.driver.start()
    #expect(await timedOut.until { !timedOut.timers.isEmpty })
    timedOut.timers[0].fire()
    #expect(await timedOut.until { !timedOut.io.failures.isEmpty })
    #expect(timedOut.io.failures == ["Gemini didn't finish starting up: initialize timed out"])

    let signedOut = Harness()
    signedOut.driver.start()
    await signedOut.reply("initialize", loadCaps)
    await signedOut.replyError("session/new", "Authentication required")
    #expect(await signedOut.until { !signedOut.io.failures.isEmpty })
    #expect(signedOut.io.failures == ["Grok 还没有登录：先在终端里运行它登录一次"])

    let english = Harness(options(lang: .en))
    english.driver.start()
    await english.reply("initialize", loadCaps)
    await english.replyError("session/new", "AUTH needed")
    #expect(await english.until { !english.io.failures.isEmpty })
    #expect(english.io.failures == ["Grok is not signed in: run it once in a terminal to sign in"])

    let noId = Harness()
    noId.driver.start()
    await noId.reply("initialize", loadCaps)
    await noId.reply("session/new", #"{"configOptions":[]}"#)
    #expect(await noId.until { !noId.io.failures.isEmpty })
    #expect(noId.io.failures == ["Grok 没能开始对话：没有返回 sessionId"])

    let other = Harness(options(lang: .en))
    other.driver.start()
    await other.reply("initialize", loadCaps)
    await other.replyError("session/new", "quota")
    #expect(await other.until { !other.io.failures.isEmpty })
    #expect(other.io.failures == ["Grok couldn't start a conversation: quota"])
    #expect(other.io.readies == 0)

    let noIdEnglish = Harness(options(lang: .en))
    noIdEnglish.driver.start()
    await noIdEnglish.reply("initialize", loadCaps)
    await noIdEnglish.reply("session/new", "null")
    #expect(await noIdEnglish.until { !noIdEnglish.io.failures.isEmpty })
    #expect(noIdEnglish.io.failures == ["Grok couldn't start a conversation: no sessionId returned"])
  }

  @Test func setsTheLaunchModelAndTheSavedPlanBeforeReady() async {
    let h = Harness(options(model: "m2", plan: true))
    h.driver.start()
    await h.reply("initialize", loadCaps)
    await h.reply("session/new", #"{"sessionId":"acp-session-1","configOptions":\#(configOptions())}"#)
    #expect(await h.until { h.last("session/set_config_option") != nil })
    #expect(h.io.readies == 0)
    #expect(
      h.text(h.last("session/set_config_option"))
        == #"{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"acp-session-1","configId":"model","value":"m2"}}"#
    )
    #expect(h.timers.last?.ms == 15_000)
    await h.reply("session/set_config_option", #"{"configOptions":\#(configOptions(model: "m2"))}"#)
    #expect(await h.until { h.last("session/set_config_option")?["id"] == .number(4) })
    #expect(
      h.text(h.last("session/set_config_option"))
        == #"{"jsonrpc":"2.0","id":4,"method":"session/set_config_option","params":{"sessionId":"acp-session-1","configId":"mode","value":"plan"}}"#
    )
    await h.reply("session/set_config_option", #"{"configOptions":\#(configOptions(model: "m2", mode: "plan"))}"#)
    #expect(await h.until { h.io.readies == 1 })
    #expect(h.pickers[0] == "model:model=m2[M1/M2]")
    #expect(h.pickers.last == "plan:plan=on[关/开]")
  }

  @Test func theAgentsPlanModeIsThePlanSwitch() async {
    let h = Harness()
    await h.handshake()
    let task = Task { await h.driver.setConfig("plan", value: "on") }
    await h.reply("session/set_config_option", #"{"configOptions":\#(configOptions(mode: "plan"))}"#)
    #expect(await task.value)
    #expect(
      Array(h.pickers.suffix(3)) == [
        "mode:mode=agent[Agent/Ask]", "permission:permission=ask[询问/接受编辑/完全访问]", "plan:plan=on[关/开]",
      ])
    #expect(await h.driver.setConfig("plan", value: "on"), "already on: nothing sent")
    #expect(h.io.written.filter { $0["method"]?.string == "session/set_config_option" }.count == 1)
    // Off returns to the mode it came from; an agent that answers without configOptions is taken at its word.
    h.update(#"{"sessionUpdate":"current_mode_update","currentModeId":"plan"}"#)
    let off = Task { await h.driver.setConfig("plan", value: "off") }
    #expect(await h.until { h.io.written.filter { $0["method"]?.string == "session/set_config_option" }.count == 2 })
    #expect(h.last("session/set_config_option")?["params"]?["value"] == .string("agent"))
    await h.reply("session/set_config_option", "{}")
    #expect(await off.value)
    #expect(h.pickers.last == "plan:plan=off[关/开]")
    #expect(h.pickers[2] == "mode:mode=agent[Agent/Ask]")
  }

  @Test func setsPickersOverTheOlderModesAndModels() async {
    let h = Harness()
    await h.handshake(
      session:
        #"{"sessionId":"s","modes":{"currentModeId":"code","availableModes":[{"id":"code","name":"Code"},{"id":"architect","name":"Architect"}]},"models":{"currentModelId":"a","availableModels":[{"modelId":"a","name":"A"},{"modelId":"b","name":"B"}]}}"#
    )
    #expect(h.pickers == ["model:model=a[A/B]", "permission:permission=ask[询问/接受编辑/完全访问]", "plan:plan=off[关/开]"])
    #expect(!(await h.driver.setConfig("model", value: "zzz")), "not one of its values")
    #expect(!(await h.driver.setConfig("nope", value: "a")))
    let model = Task { await h.driver.setConfig("model", value: "b") }
    await h.reply("session/set_model", "null")
    #expect(await model.value)
    #expect(h.text(h.last("session/set_model")).contains(#""params":{"sessionId":"s","modelId":"b"}"#))
    #expect(h.pickers[0] == "model:model=b[A/B]")
    let plan = Task { await h.driver.setConfig("plan", value: "on") }
    await h.replyError("session/set_mode", "no")
    #expect(!(await plan.value))
    #expect(h.text(h.last("session/set_mode")).contains(#""params":{"sessionId":"s","modeId":"architect"}"#))
  }

  @Test func cancelAnswersOpenRequestsAndEndsTheTurn() async {
    let h = Harness()
    await h.handshake()
    #expect(await h.driver.send("slow", attachments: []))
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi there"}}"#)
    h.agent(
      #"{"jsonrpc":"2.0","id":1001,"method":"session/request_permission","params":{"toolCall":{"toolCallId":"c","kind":"execute","title":"ls"},"options":\#(permissionOptions)}}"#
    )
    h.agent(
      #"{"jsonrpc":"2.0","id":"r-2","method":"session/request_permission","params":{"toolCall":{"toolCallId":"d","kind":"execute","title":"rm"},"options":\#(permissionOptions)}}"#
    )
    #expect(h.io.state.prompts.count == 2)
    let count = h.io.written.count
    #expect(h.driver.interrupt())
    #expect(
      h.io.written[count...].map(h.text) == [
        #"{"jsonrpc":"2.0","id":1001,"result":{"outcome":{"outcome":"cancelled"}}}"#,
        #"{"jsonrpc":"2.0","id":"r-2","result":{"outcome":{"outcome":"cancelled"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"acp-session-1"}}"#,
      ])
    #expect(h.io.state.prompts.isEmpty)
    #expect(!h.driver.answer(.permission(id: "1001", optionId: "yes", message: nil)))
    await h.reply("session/prompt", #"{"stopReason":"cancelled"}"#)
    #expect(h.texts == ["user:slow", "text:Hi there", "system:已中断"])
    #expect(h.io.turns == [TurnOutcome(failed: false)])
    #expect(!h.io.state.busy)
  }

  @Test func refusalsAndFailedPromptsEndTheTurnFailed() async {
    let h = Harness(options(lang: .en))
    await h.handshake()
    #expect(await h.driver.send("refuse this", attachments: []))
    await h.reply("session/prompt", #"{"stopReason":"refusal"}"#)
    #expect(h.io.turns == [TurnOutcome(failed: true, message: "Grok refused this request")])
    #expect(await h.driver.send("again", attachments: []))
    await h.replyError("session/prompt", "Internal error: quota exceeded")
    #expect(h.io.turns.last == TurnOutcome(failed: true, message: "Internal error: quota exceeded"))
    #expect(
      h.texts == [
        "user:refuse this", "system:Grok refused this request", "user:again", "system:Internal error: quota exceeded",
      ])
    #expect(await h.driver.send("third", attachments: []))
    await h.reply("session/prompt", "{}")
    #expect(h.io.turns.last == TurnOutcome(failed: false))
  }

  @Test func usageTitlesModesAndConfigUpdates() async {
    let h = Harness()
    await h.handshake()
    h.update(#"{"sessionUpdate":"usage_update","used":53000,"size":200000,"cost":{"amount":0.045,"currency":"USD"}}"#)
    h.update(#"{"sessionUpdate":"usage_update","used":5,"size":0}"#)
    #expect(h.io.contexts == [ContextUsage(percent: 27, usedTokens: 53000, windowTokens: 200000)])
    h.update(#"{"sessionUpdate":"session_info_update","title":null}"#)
    h.update(#"{"sessionUpdate":"session_info_update","title":"Fake ACP title","updatedAt":"2026-11-08T00:00:00Z"}"#)
    #expect(h.io.titles == ["Fake ACP title"])
    h.update(#"{"sessionUpdate":"current_mode_update","currentModeId":"ask"}"#)
    #expect(h.pickers[2] == "mode:mode=ask[Agent/Ask]")
    h.update(#"{"sessionUpdate":"config_option_update","configOptions":\#(configOptions(model: "m2", effort: "low"))}"#)
    #expect(Array(h.pickers.prefix(2)) == ["model:model=m2[M1/M2]", "thought_level:reasoning_effort=low[高/低]"])
    #expect(h.texts.isEmpty)
    #expect(h.io.busyEvents.isEmpty)
  }

  @Test func reattachesFromTheKeptLines() async {
    // The earlier run's handshake and a turn still running, read back: no new handshake, prompts already answered
    // are not asked again, the turn ends through the earlier prompt request.
    let h = Harness(options(answered: ["1001"]))
    h.agent(#"{"jsonrpc":"2.0","id":901,"result":\#(loadCaps)}"#, replay: true)
    h.agent(
      #"{"jsonrpc":"2.0","id":902,"result":{"sessionId":"acp-session-1","configOptions":\#(configOptions())}}"#,
      replay: true)
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"working"}}"#, replay: true)
    h.update(
      #"{"sessionUpdate":"tool_call","toolCallId":"c1","title":"ls","kind":"execute","status":"pending"}"#, replay: true
    )
    h.agent(
      #"{"jsonrpc":"2.0","id":1001,"method":"session/request_permission","params":{"toolCall":{"toolCallId":"c1"},"options":\#(permissionOptions)}}"#,
      replay: true)
    h.agent(
      #"{"jsonrpc":"2.0","id":1002,"method":"session/request_permission","params":{"toolCall":{"toolCallId":"c1"},"options":\#(permissionOptions)}}"#,
      replay: true)
    #expect(h.io.sessions == ["acp-session-1"])
    #expect(h.io.busyEvents == [true])
    #expect(h.io.state.prompts.map(\.id) == ["1002"])
    #expect(h.permission?.tool == "Bash")
    #expect(h.permission?.detail == "ls")
    #expect(h.io.written.isEmpty)
    h.driver.replayed()
    #expect(h.io.readies == 1)
    #expect(h.io.written.isEmpty)
    #expect(h.driver.answer(.permission(id: "1002", optionId: "yes", message: nil)))
    #expect(
      h.text(h.io.written.last)
        == #"{"jsonrpc":"2.0","id":1002,"result":{"outcome":{"outcome":"selected","optionId":"yes"}}}"#)
    // The earlier prompt's answer arrives live: the turn ends.
    h.agent(#"{"jsonrpc":"2.0","id":903,"result":{"stopReason":"end_turn"}}"#)
    #expect(h.io.turns == [TurnOutcome(failed: false)])
    #expect(!h.io.state.busy)
    #expect(h.texts == ["text:working"])
  }

  @Test func aReplayedTurnEndIsDrawnWithoutATurnEnd() async {
    let h = Harness()
    h.agent(#"{"jsonrpc":"2.0","id":902,"result":{"sessionId":"acp-session-1"}}"#, replay: true)
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"done"}}"#, replay: true)
    h.agent(#"{"jsonrpc":"2.0","id":903,"result":{"stopReason":"end_turn"}}"#, replay: true)
    h.update(#"{"sessionUpdate":"plan","entries":[{"content":"x","status":"pending"}]}"#, replay: true)
    #expect(h.io.turns.isEmpty)
    #expect(h.io.busyEvents == [true, false, true])
    #expect(h.texts == ["text:done"])
  }

  @Test func replayedWithoutAHandshakeRunsIt() async {
    let h = Harness()
    h.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"x"}}"#, replay: true)
    h.driver.replayed()
    #expect(h.io.readies == 0)
    #expect(await h.until { h.last("initialize") != nil })
  }

  @Test func closedFailsTheRequestsStillWaiting() async {
    let h = Harness()
    await h.handshake()
    #expect(await h.driver.send("go", attachments: []))
    let option = Task { await h.driver.setConfig("model", value: "m2") }
    #expect(await h.until { h.last("session/set_config_option") != nil })
    h.driver.closed()
    #expect(!(await option.value))
    #expect(h.io.turns == [TurnOutcome(failed: true, message: "the agent is not running")])
    #expect(h.texts.last == "system:the agent is not running")
  }

  @Test func aWriteThatFailsFailsTheTurn() async {
    let h = Harness()
    await h.handshake()
    h.io.writable = false
    #expect(await h.driver.send("go", attachments: []))
    #expect(h.io.turns == [TurnOutcome(failed: true, message: "the agent is not running")])
    #expect(!h.driver.interrupt())
  }

  @Test func holdsItsHostWeakly() async {
    var io: FakeIO? = FakeIO()
    weak var gone = io
    let driver = createAcpDriver(io: io!, options: options(), label: "Grok", schedule: { _, _ in {} })
    io = nil
    #expect(gone == nil)
    #expect(!(await driver.send("x", attachments: [])))
  }
}
