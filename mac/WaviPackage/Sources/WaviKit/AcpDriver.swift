// Drives one ACP agent over JSON-RPC 2.0 (PRD F23 / §6.17): `initialize`, `session/new` or `session/load` (or
// `session/resume`), one `session/prompt` per message (its response ends the turn), `session/cancel` to interrupt,
// `session/request_permission` answered with the chosen option. Port of src/main/gui/acp-driver.ts. Wavi offers no file
// system or terminal to the agent (`clientCapabilities` say so): those requests get -32601. Figma 56: 权限 is Wavi's —
// 询问 asks every request, 接受编辑 answers those that change files itself, 完全访问 every one; 自动 and 计划 come from a
// launch argument (Grok, a restart) or the agent's own plan mode. Pure: timers come through the injected scheduler.
import Foundation

private let handshakeTimeoutMs = 60_000
private let configTimeoutMs = 15_000
private let updatesThatRun: Set<String> = [
  "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update", "plan",
]

/// `createAcpDriver`: `label` names the agent in what the chat says (Grok, not grok; the TS `options.label`);
/// `schedule` runs the request timeouts; `now` stamps the chat items (epoch ms); `firstRpcId` is the first JSON-RPC id
/// (tests; random otherwise).
@MainActor
public func createAcpDriver(
  io: any DriverIO, options: DriverOptions, label: String, schedule: @escaping RpcScheduler,
  now: @escaping () -> Double = { (Date().timeIntervalSince1970 * 1000).rounded(.down) }, firstRpcId: Int? = nil
) -> AcpDriver {
  AcpDriver(io: io, options: options, label: label, schedule: schedule, now: now, firstId: firstRpcId)
}

/// One ACP agent's GUI session. Holds `io` weakly: the host session is the IO and holds the driver.
@MainActor
public final class AcpDriver: GuiDriver {
  private weak var io: (any DriverIO)?
  private let options: DriverOptions
  private let label: String
  private let normalizer: AcpNormalizer
  private var rpc: RpcClient!
  /// The agent's JSON-RPC ids of the permission requests still open, by `String(id)`, in the order they came.
  private var requestIds: [(id: String, raw: OrderedJSON)] = []
  private var sessionId: String?
  /// The pickers as the agent reports them, and as shown (`Acp.pickers`).
  private var agentConfig: [GuiConfigOption] = []
  private var picks: AcpPickerState
  private var viaConfigOptions = false
  private var images = false
  private var loadSession = false
  /// `sessionCapabilities.resume`: the conversation continues without being replayed (DeepSeek Harness).
  private var resumeSession = false
  private var isReady = false
  private var sent = 0
  /// A reattached session: updates of a turn arrived after the last `stopReason` (it is still running).
  private var replayBusy = false

  init(
    io: any DriverIO, options: DriverOptions, label: String, schedule: @escaping RpcScheduler,
    now: @escaping () -> Double, firstId: Int?
  ) {
    self.io = io
    self.options = options
    self.label = label
    normalizer = AcpNormalizer(cwd: options.cwd, now: now, keep: options.keepImage, lang: options.lang)
    let launch = options.launchPermission
    let levels = launch?.levels ?? GuiAgents.acpPermissionLevels(auto: launch?.auto == true)
    picks = AcpPickerState(
      levels: levels,
      // A level this agent does not offer (a pick remembered from another agent) starts at 询问.
      permission: options.permission.flatMap { levels.contains($0) ? $0 : nil } ?? .ask,
      launchPlan: launch?.plan == true ? (options.plan ?? false) : nil)
    let write: (JSONObject) -> Bool = { [weak io] in io?.write($0) ?? false }
    rpc =
      if let firstId {
        RpcClient(write: write, jsonrpc: true, schedule: schedule, firstId: firstId)
      } else {
        RpcClient(write: write, jsonrpc: true, schedule: schedule)
      }
  }

  private var lang: Lang { options.lang }

  // MARK: Handshake

  private func showConfig() {
    io?.emit([.config(Acp.pickers(agentConfig, picks, lang: lang))])
  }

  private func takeSession(_ result: JSONObject, _ id: String?) -> Bool {
    guard let id, !id.isEmpty else { return false }
    sessionId = id
    io?.agentSession(id)
    takeConfig(result)
    return true
  }

  private func takeConfig(_ result: JSONObject) {
    viaConfigOptions = !(result["configOptions"]?.array ?? []).isEmpty
    agentConfig = Acp.config(result, lang: lang)
    showConfig()
  }

  private func takeCapabilities(_ result: JSONObject) {
    let caps = result["agentCapabilities"]?.object ?? JSONObject()
    loadSession = caps["loadSession"] == .bool(true)
    resumeSession = caps["sessionCapabilities"]?.object?["resume"]?.object != nil
    // Such an agent replays nothing, a new conversation included: the host keeps what the chat drew on a restart.
    if !loadSession && resumeSession { io?.noReplay() }
    images = caps["promptCapabilities"]?.object?["image"] == .bool(true)
  }

  private func ready() async {
    // A model asked for at launch (F21 dispatch, 新建会话) is set once the agent says it offers it.
    if let wanted = options.model, !wanted.isEmpty, let model = agentConfig.first(where: { $0.category == .model }),
      model.current != wanted, model.values.contains(where: { $0.value == wanted })
    {
      _ = await setOption(model, wanted)
    }
    // 计划 saved on (Figma 56) for an agent whose plan is its own mode: back into it.
    if options.plan == true && picks.launchPlan == nil { _ = await setPlan(true) }
    isReady = true
    io?.ready()
  }

  private func sessionParams(_ id: String?) -> OrderedJSON {
    .fields([
      ("sessionId", id.map(OrderedJSON.string)), ("cwd", .string(options.cwd)), ("mcpServers", .array([])),
    ])
  }

  private func handshake() async {
    let initialize = await rpc.request(
      "initialize",
      params: .fields([
        ("protocolVersion", .number(1)),
        (
          "clientCapabilities",
          .fields([
            ("fs", .fields([("readTextFile", .bool(false)), ("writeTextFile", .bool(false))])),
            ("terminal", .bool(false)),
          ])
        ),
        (
          "clientInfo",
          .fields([
            ("name", .string("wavi")), ("title", .string("Wavi")), ("version", .string(options.clientVersion)),
          ])
        ),
      ]), timeoutMs: handshakeTimeoutMs)
    switch initialize {
    case .failed(let why):
      io?.fail(localized("\(label) 没有完成初始化：\(why)", lang))
      return
    case .ok(let result):
      if let result = result?.object { takeCapabilities(result) }
    }
    let resume = options.resume.flatMap { $0.isEmpty ? nil : $0 }
    if let resume, loadSession {
      let loaded = await rpc.request("session/load", params: sessionParams(resume), timeoutMs: handshakeTimeoutMs)
      if case .ok(let result) = loaded, takeSession(result?.object ?? JSONObject(), resume) {
        // The replayed conversation's last block has no end of its own: close it like a finished turn.
        io?.emit(normalizer.promptDone(nil))
        await ready()
        return
      }
    }
    if let resume, !loadSession, resumeSession {
      let resumed = await rpc.request("session/resume", params: sessionParams(resume), timeoutMs: handshakeTimeoutMs)
      if case .ok(let result) = resumed, takeSession(result?.object ?? JSONObject(), resume) {
        await ready()
        return
      }
      // The agent forgot it: a new conversation starts below, and the chat says so.
      io?.emit(normalizer.promptDone(nil, failure: localized("没能接上之前的对话，已开始新对话", lang)))
    }
    let created = await rpc.request("session/new", params: sessionParams(nil), timeoutMs: handshakeTimeoutMs)
    switch created {
    case .ok(let result):
      guard let result = result?.object, takeSession(result, result["sessionId"]?.string) else {
        io?.fail(localized("\(label) 没能开始对话：\(localized("没有返回 sessionId", lang))", lang))
        return
      }
    case .failed(let why):
      // -32000 "Authentication required" (ACP): the agent's own login is needed first.
      io?.fail(
        why.asciiLowercased.contains("auth")
          ? localized("\(label) 还没有登录：先在终端里运行它登录一次", lang)
          : localized("\(label) 没能开始对话：\(why)", lang))
      return
    }
    await ready()
  }

  // MARK: Pickers

  private func setOption(_ option: GuiConfigOption, _ value: String) async -> Bool {
    guard let sessionId else { return false }
    let request = Acp.configRequest(
      sessionId: sessionId, option: option, value: value, viaConfigOptions: viaConfigOptions)
    guard case .ok(let raw) = await rpc.request(request.method, params: request.params, timeoutMs: configTimeoutMs)
    else { return false }
    let result = raw?.object ?? JSONObject()
    if result["configOptions"]?.array != nil {
      takeConfig(result)
    } else {
      agentConfig = agentConfig.map { o in
        var o = o
        if o.id == option.id { o.current = value }
        return o
      }
      showConfig()
    }
    return true
  }

  private func setPermission(_ value: String) async -> Bool {
    guard let level = picks.levels.first(where: { $0.rawValue == value }) else { return false }
    let launch = options.launchPermission
    // 自动 is a launch argument; 询问 and 接受编辑 share one (Wavi tells them apart): only crossing 自动 restarts, and
    // not while planning (the plan argument holds; the level is where 计划 off returns to).
    // An agent whose levels are all launch properties (DeepSeek Harness) restarts on every change.
    if launch?.perLevel == true {
      if level == picks.permission { return true }
      return await io?.relaunch(RelaunchChange(permission: level, plan: false)) ?? false
    }
    if launch != nil && picks.launchPlan != true && (level == .auto) != (picks.permission == .auto) {
      return await io?.relaunch(RelaunchChange(permission: level, plan: false)) ?? false
    }
    picks.permission = level
    showConfig()
    return true
  }

  private func setPlan(_ on: Bool) async -> Bool {
    if let launchPlan = picks.launchPlan {
      if on == launchPlan { return true }
      return await io?.relaunch(RelaunchChange(permission: picks.permission, plan: on)) ?? false
    }
    guard let mode = agentConfig.first(where: { $0.category == .mode }), let plan = Acp.planValue(mode) else {
      return false
    }
    if on {
      if mode.current != plan { picks.modeBefore = mode.current }
      if mode.current == plan { return true }
      return await setOption(mode, plan)
    }
    if mode.current != plan { return true }
    let back =
      mode.values.first { $0.value == picks.modeBefore && $0.value != plan } ?? mode.values.first { $0.value != plan }
    guard let back else { return false }
    return await setOption(mode, back.value)
  }

  // MARK: Turns

  private func turnDone(_ stopReason: String?, error: String? = nil) {
    let failure = error ?? (stopReason == "refusal" ? localized("\(label) 拒绝了这个请求", lang) : nil)
    io?.emit(normalizer.promptDone(stopReason, failure: failure))
    io?.turnEnd(TurnOutcome(failed: failure != nil, message: failure))
  }

  private func update(_ update: JSONObject, replay: Bool) {
    let type = update["sessionUpdate"]?.string
    if type == "config_option_update", update["configOptions"]?.array != nil {
      takeConfig(JSONObject([("configOptions", update["configOptions"]!)]))
      return
    }
    // The agent's own name for the session (ACP `session_info_update`; `title: null` clears it, which Wavi ignores).
    if type == "session_info_update" {
      if let title = update["title"]?.string, !title.isEmpty { io?.title(title) }
      return
    }
    // How full the window is (ACP v1 `usage_update`); agents that do not send it show only the plan rows.
    if type == "usage_update" {
      if let context = SessionMeta.parseAcpUsageUpdate(.object(update)) { io?.context(context) }
      return
    }
    if type == "current_mode_update" {
      if let mode = update["currentModeId"]?.string, !mode.isEmpty {
        agentConfig = agentConfig.map { o in
          var o = o
          if o.category == .mode { o.current = mode }
          return o
        }
        showConfig()
      }
      return
    }
    if replay && updatesThatRun.contains(type ?? "") && !replayBusy {
      replayBusy = true
      io?.emit([.busy(true, at: nil)])
    }
    let events = normalizer.update(update)
    if !events.isEmpty { io?.emit(events) }
  }

  // MARK: GuiDriver

  public func start() {
    Task { await handshake() }
  }

  public func line(_ message: JSONObject, replay: Bool) {
    if rpc.handle(message) { return }
    if RpcClient.isResponse(message) {
      // The kept lines of a reattached session: the earlier run's answers, read by their shape.
      let result = message["result"]?.object
      if let result, replay {
        if result["agentCapabilities"]?.object != nil { takeCapabilities(result) }
        if let id = result["sessionId"]?.string, !id.isEmpty, sessionId == nil { _ = takeSession(result, id) }
      }
      // A prompt the earlier run sent ends here, also live after a reattach.
      if let stopReason = result?["stopReason"]?.string {
        replayBusy = false
        if replay { io?.emit(normalizer.promptDone(stopReason)) } else { turnDone(stopReason) }
      }
      return
    }
    guard let method = message["method"]?.string, !method.isEmpty else { return }
    let params = message["params"]?.object ?? JSONObject()
    if RpcClient.isServerRequest(message), let rawId = message["id"] {
      guard method == "session/request_permission" else {
        if !replay { rpc.respondError(rawId, code: -32601, message: "\(method) is not supported by Wavi") }
        return
      }
      let id = jsKey(rawId)
      // Answered before the app quit (the turn has not ended yet): not asked again.
      if replay && options.answered?.contains(id) == true { return }
      // 接受编辑: a change to files goes through without asking.
      if !replay, let allowed = Acp.autoAllow(params, picks.permission), !allowed.isEmpty {
        rpc.respond(
          rawId,
          result: .fields([("outcome", .fields([("outcome", .string("selected")), ("optionId", .string(allowed))]))]))
        io?.emit(normalizer.allowed(params))
        return
      }
      if let index = requestIds.firstIndex(where: { $0.id == id }) {
        requestIds[index].raw = rawId
      } else {
        requestIds.append((id, rawId))
      }
      io?.emit(normalizer.request(id, params: params))
      return
    }
    if method == "session/update", let u = params["update"]?.object { update(u, replay: replay) }
  }

  public func replayed() {
    if sessionId != nil {
      isReady = true
      io?.ready()
    } else {
      Task { await handshake() }
    }
  }

  public func send(_ text: String, attachments: [String]) async -> Bool {
    guard sessionId != nil else { return false }
    var reader: (@MainActor (String) async -> ImageBlock?)?
    if images { reader = { await self.io?.image($0) ?? nil } }
    let split = await GuiAttachments.split(attachments, image: reader)
    let blocks: [OrderedJSON] = split.images.map { image -> OrderedJSON in
      .fields([
        ("type", .string("image")), ("mimeType", .string(image.mediaType)), ("data", .string(image.data)),
      ])
    }
    let body = GuiAttachments.withPaths(text, split.paths)
    let inline = attachments.filter { !split.paths.contains($0) }
    sent += 1
    io?.emit(normalizer.sent("u-sent-\(sent)", text: body, images: blocks.count, attachments: inline))
    guard let id = sessionId else { return true }
    let prompt: [OrderedJSON] = [.fields([("type", .string("text")), ("text", .string(body))])] + blocks
    rpc.request("session/prompt", params: .fields([("sessionId", .string(id)), ("prompt", .array(prompt))])) {
      [weak self] outcome in
      switch outcome {
      case .ok(let result): self?.turnDone(result?.object?["stopReason"]?.string)
      case .failed(let why): self?.turnDone(nil, error: why)
      }
    }
    return true
  }

  public func answer(_ answer: GuiAnswer) -> Bool {
    guard let pending = normalizer.pending(answer.id),
      let index = requestIds.firstIndex(where: { $0.id == answer.id })
    else { return false }
    guard rpc.respond(requestIds[index].raw, result: Acp.answerResult(pending, answer)) else { return false }
    requestIds.remove(at: index)
    io?.emit(normalizer.settle(answer.id))
    return true
  }

  public func interrupt() -> Bool {
    guard isReady, let sessionId else { return false }
    // Pending permission requests must be answered `cancelled` (ACP prompt-turn cancellation).
    for (id, raw) in requestIds {
      rpc.respond(raw, result: .fields([("outcome", .fields([("outcome", .string("cancelled"))]))]))
      io?.emit(normalizer.settle(id))
    }
    requestIds = []
    return rpc.notify("session/cancel", params: .fields([("sessionId", .string(sessionId))]))
  }

  public func setConfig(_ id: String, value: String) async -> Bool {
    if id == "permission" { return await setPermission(value) }
    if id == "plan" { return await setPlan(value == "on") }
    guard let option = agentConfig.first(where: { $0.id == id }), option.values.contains(where: { $0.value == value })
    else { return false }
    return await setOption(option, value)
  }

  public func closed() {
    rpc.failAll("the agent is not running")
  }
}

/// JavaScript's `String(id)` for a JSON-RPC id (a number or a string; anything else as JavaScript prints it).
private func jsKey(_ value: OrderedJSON) -> String {
  switch value {
  case .null: "null"
  case .bool(let b): b ? "true" : "false"
  case .number(let n): JSNumber.string(n)
  case .string(let s): s
  case .array(let a): a.map { $0 == .null ? "" : jsKey($0) }.joined(separator: ",")
  case .object: "[object Object]"
  }
}
