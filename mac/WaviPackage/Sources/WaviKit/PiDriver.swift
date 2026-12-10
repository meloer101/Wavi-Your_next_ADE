// Drives one `pi --mode rpc` (PRD F23 v1.160; protocol: pi-mono modes/rpc @ ccbb224, as Paseo `27872a8` and T3 Code
// `6417151` drive it): the port of src/main/gui/pi-driver.ts. `get_state` + `get_available_models` +
// `get_available_thinking_levels` + `get_commands` at start, one `prompt` per message, `abort` to stop,
// `extension_ui_response` to answer a dialog. Pi has no approvals of its own: Wavi's extension
// (resources/hooks/wavi-pi-gui.js) confirms each call that is not read-only, and this driver answers 接受编辑's file
// changes and 总是允许's repeats itself. Model and thinking are launch arguments (rpc `set_model` would save them as
// Pi's defaults): a change restarts Pi on its conversation. Pi's requests are `{ id, type, … }` and its responses
// `{ id, type: 'response', command, success, data | error }` (not JSON-RPC, so not RpcClient). Pure: timers come from
// the host's scheduler.

/// The driver of a Pi GUI session (`createPiDriver`).
@MainActor
public final class PiDriver: GuiDriver {
  static let handshakeTimeoutMs = 60_000
  static let abortTimeoutMs = 15_000

  private enum Outcome {
    case ok(OrderedJSON?)
    case failed(String)
  }

  private struct Waiting {
    /// The order it was sent in (a JavaScript Map's order).
    let seq: Int
    let complete: (Outcome) -> Void
    var cancel: (@MainActor () -> Void)?
  }

  /// Held weakly: the host session is the IO and holds the driver.
  private weak var io: (any DriverIO)?
  private let options: DriverOptions
  private let schedule: RpcScheduler
  private let normalizer: PiNormalizer
  /// Ids start at a random prefix per client: a reattached session's new client must not take the earlier one's
  /// answers.
  private let prefix: String
  private var next = 0
  private var waiting: [String: Waiting] = [:]
  private var models: [OrderedJSON] = []
  /// The levels Pi says the running model takes; unknown for a model chosen but not yet running.
  private var levels: [String]?
  private var picks: PiPicks
  private var config: [GuiConfigOption] = []
  /// 总是允许: the same call again goes through for the rest of this process.
  private var allowed = Set<String>()
  private var sessionId: String?
  private var isReady = false
  /// The turn's error, from its last assistant message (agent_end carries none).
  private var turnError: String?

  /// `randomInt`: the id prefix's number, in [1, 2^31) (the TS `randomInt(1, 2 ** 31)`).
  public init(
    io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler,
    randomInt: () -> Int = { Int.random(in: 1..<(1 << 31)) }
  ) {
    self.io = io
    self.options = options
    self.schedule = schedule
    normalizer = PiNormalizer(cwd: options.cwd, keep: options.keepImage, lang: options.lang)
    prefix = "w\(randomInt())-"
    let model = options.model.flatMap { $0.isEmpty ? nil : $0 }
    picks = PiPicks(model: model, permission: PiRpc.levels.first { $0 == options.permission } ?? .ask)
  }

  private var lang: Lang { options.lang }

  // MARK: Requests

  private func request(
    _ type: String, _ fields: [(String, OrderedJSON)] = [], timeoutMs: Int? = nil,
    complete: @escaping (Outcome) -> Void = { _ in }
  ) {
    let id = "\(prefix)\(next)"
    waiting[id] = Waiting(seq: next, complete: complete)
    next += 1
    if let timeoutMs, timeoutMs != 0 {
      let cancel = schedule(timeoutMs) { [weak self] in self?.finish(id, .failed("\(type) timed out")) }
      if waiting[id] != nil { waiting[id]?.cancel = cancel } else { cancel() }
    }
    var message = JSONObject([("id", .string(id)), ("type", .string(type))])
    for (key, value) in fields { message[key] = value }
    if io?.write(message) != true { finish(id, .failed("the agent is not running")) }
  }

  private func finish(_ id: String, _ outcome: Outcome) {
    guard let entry = waiting.removeValue(forKey: id) else { return }
    entry.cancel?()
    entry.complete(outcome)
  }

  private func emitConfig() {
    config = PiRpc.config(models, picks, levels: levels, lang: lang)
    // What `config` settled on (the first model, the model's default level) is what Pi runs with.
    for option in config {
      if option.id == "model" { picks.model = option.current }
      if option.id == "effort" { picks.effort = option.current }
    }
    io?.emit([.config(config)])
  }

  private func takeState(_ data: OrderedJSON?) {
    guard let data = data?.object else { return }
    if let model = PiRpc.modelValue(data["model"]) { picks.model = model }
    if let level = data["thinkingLevel"]?.string { picks.effort = level }
    if let id = data["sessionId"]?.string, !id.isEmpty, id != sessionId {
      sessionId = id
      io?.agentSession(id)
    }
  }

  private func takeModels(_ data: OrderedJSON?) {
    if let list = data?.object?["models"]?.array { models = list }
  }

  private func takeLevels(_ data: OrderedJSON?) {
    if let list = data?.object?["levels"]?.array { levels = list.compactMap(\.string) }
  }

  private func takeCommands(_ data: OrderedJSON?) {
    if let data = data?.object { io?.emit([.commands(PiRpc.commands(data["commands"]))]) }
  }

  private func handshake() {
    let asks = ["get_state", "get_available_models", "get_available_thinking_levels", "get_commands"]
    var outcomes: [Outcome?] = Array(repeating: nil, count: asks.count)
    var left = asks.count
    for (i, type) in asks.enumerated() {
      request(type, timeoutMs: Self.handshakeTimeoutMs) { [weak self] outcome in
        outcomes[i] = outcome
        left -= 1
        if left == 0 { self?.handshakeDone(outcomes.map { $0! }) }
      }
    }
  }

  private func handshakeDone(_ outcomes: [Outcome]) {
    guard case .ok(let state) = outcomes[0] else {
      if case .failed(let message) = outcomes[0] { io?.fail(localized("Pi 没有回应：\(message)", lang)) }
      return
    }
    takeState(state)
    if case .ok(let list) = outcomes[1] { takeModels(list) }
    if case .ok(let thinking) = outcomes[2] { takeLevels(thinking) }
    if case .ok(let commands) = outcomes[3] { takeCommands(commands) }
    emitConfig()
    guard sessionId != nil else {
      io?.fail(localized("Pi 没有返回会话 id", lang))
      return
    }
    isReady = true
    io?.ready()
    readContext()
  }

  /// How full the window is (Figma 52G): Pi says it only when asked; a failed ask leaves the last reading.
  private func readContext() {
    request("get_session_stats", timeoutMs: Self.handshakeTimeoutMs) { [weak self] outcome in
      guard let self, case .ok(let data) = outcome, let context = SessionMeta.parsePiContextUsage(data) else { return }
      io?.context(context)
    }
  }

  /// 完全访问 lets every call through, 接受编辑 file changes; 总是允许 the same call.
  private func allowedNow(_ call: PiCall) -> Bool {
    picks.permission == .fullAccess
      || (picks.permission == .acceptEdits && PiRpc.fileChangeTools.contains(call.tool))
      || allowed.contains(PiRpc.callKey(call.tool, call.input))
  }

  @discardableResult
  private func respond(_ id: String, _ fields: JSONObject) -> Bool {
    var message = JSONObject([("type", .string("extension_ui_response")), ("id", .string(id))])
    for entry in fields.entries { message[entry.key] = entry.value }
    return io?.write(message) ?? false
  }

  /// Shown confirms the level now lets through (接受编辑 chosen while an edit waits; a reattach found one asked while
  /// no app was attached) are answered. While no app is attached, an edit under 接受编辑 waits, as with ACP agents.
  private func releaseAllowed() {
    for pending in normalizer.waitingCalls() {
      guard let call = pending.call, allowedNow(call), respond(pending.id, JSONObject([("confirmed", .bool(true))]))
      else { continue }
      io?.emit(normalizer.settle(pending.id))
    }
  }

  /// A model or thinking level is a launch argument: shown at once, then Pi restarts with it (reverted if it cannot).
  private func relaunchWith(model: String? = nil, effort: String? = nil) async -> Bool {
    let before = picks
    let levelsBefore = levels
    if let model { picks.model = model }
    if let effort { picks.effort = effort }
    // Another model's levels are its own until Pi runs it.
    if let model, !model.isEmpty { levels = nil }
    emitConfig()
    if await io?.relaunch(RelaunchChange(permission: picks.permission, plan: false)) == true { return true }
    picks = before
    levels = levelsBefore
    emitConfig()
    return false
  }

  private func imagesTaken() -> Bool {
    let model = models.filter { $0.object != nil }.first { PiRpc.modelValue($0) == picks.model }
    return model?["input"]?.array?.contains(.string("image")) == true
  }

  // MARK: GuiDriver

  public func start() { handshake() }

  public func line(_ message: JSONObject, replay: Bool) {
    let type = message["type"]?.string
    if type == "response" {
      if let id = message["id"]?.string, !id.isEmpty, waiting[id] != nil {
        let success = message["success"] == .bool(true)
        finish(id, success ? .ok(message["data"]) : .failed(message["error"]?.string ?? "error"))
        return
      }
      // The kept lines of a reattached session: the earlier client's answers, read by their command.
      if replay && message["success"] == .bool(true) {
        switch message["command"]?.string {
        case "get_state": takeState(message["data"])
        case "get_available_models": takeModels(message["data"])
        case "get_available_thinking_levels": takeLevels(message["data"])
        case "get_commands": takeCommands(message["data"])
        default: break
        }
      }
      return
    }
    if type == "extension_ui_request" {
      // Answered before the app quit: not asked again.
      guard let id = message["id"]?.string, !id.isEmpty, !(replay && options.answered?.contains(id) == true) else {
        return
      }
      if let call = PiRpc.waviConfirm(message), !replay, allowedNow(call) {
        respond(id, JSONObject([("confirmed", .bool(true))]))
        return
      }
      io?.emit(normalizer.request(message))
      return
    }
    if type == "message_end", let m = message["message"]?.object, m["role"]?.string == "assistant" {
      turnError =
        m["stopReason"]?.string == "error" ? (m["errorMessage"]?.string ?? localized("Pi 出错了", lang)) : nil
    }
    let events = normalizer.event(message)
    if !events.isEmpty { io?.emit(events) }
    let turnEnded = type == "agent_end" && message["willRetry"] != .bool(true)
    if turnEnded {
      if !replay { io?.turnEnd(TurnOutcome(failed: turnError != nil, message: turnError)) }
      turnError = nil
    }
    if !replay && (turnEnded || type == "compaction_end") { readContext() }
  }

  public func replayed() {
    if sessionId != nil {
      if !models.isEmpty { emitConfig() }
      releaseAllowed()
      isReady = true
      io?.ready()
      readContext()
    } else {
      handshake()
    }
  }

  public func send(_ text: String, attachments: [String]) async -> Bool {
    guard isReady else { return false }
    var image: (@MainActor (String) async -> ImageBlock?)?
    if imagesTaken() { image = { [weak io] in await io?.image($0) } }
    let split = await GuiAttachments.split(attachments, image: image)
    let images: [OrderedJSON] = split.images.map { image in
      .fields([("type", .string("image")), ("data", .string(image.data)), ("mimeType", .string(image.mediaType))])
    }
    io?.emit([.busy(true, at: nil)])
    var fields: [(String, OrderedJSON)] = [("message", .string(GuiAttachments.withPaths(text, split.paths)))]
    if !images.isEmpty { fields.append(("images", .array(images))) }
    request("prompt", fields) { [weak self] outcome in
      guard let self, case .failed(let message) = outcome else { return }
      // Refused before it began: there is no agent_end to end it.
      io?.emit(normalizer.failed(message))
      io?.turnEnd(TurnOutcome(failed: true, message: message))
    }
    return true
  }

  public func answer(_ answer: GuiAnswer) -> Bool {
    guard let pending = normalizer.pending(answer.id), let response = PiRpc.answerResponse(pending, answer),
      respond(answer.id, response)
    else { return false }
    if let call = pending.call, case .permission(_, "always", _) = answer {
      allowed.insert(PiRpc.callKey(call.tool, call.input))
    }
    io?.emit(normalizer.settle(answer.id))
    return true
  }

  public func interrupt() -> Bool {
    guard isReady else { return false }
    // Abort also cancels the dialogs' signal; answered here so none is left waiting.
    let dropped = normalizer.dropPrompts()
    for event in dropped {
      if case .promptDone(let id) = event { respond(id, JSONObject([("cancelled", .bool(true))])) }
    }
    if !dropped.isEmpty { io?.emit(dropped) }
    request("abort", timeoutMs: Self.abortTimeoutMs)
    return true
  }

  public func setConfig(_ id: String, value: String) async -> Bool {
    guard let option = config.first(where: { $0.id == id }), option.values.contains(where: { $0.value == value })
    else { return false }
    if option.current == value { return true }
    switch id {
    case "permission":
      guard let level = PiRpc.levels.first(where: { $0.rawValue == value }) else { return false }
      picks.permission = level
      emitConfig()
      releaseAllowed()
      return true
    // Another model has its own levels: `PiRpc.config` keeps the level when the new model takes it.
    case "model": return await relaunchWith(model: value)
    case "effort": return await relaunchWith(effort: value)
    default: return false
    }
  }

  public func closed() {
    for id in waiting.sorted(by: { $0.value.seq < $1.value.seq }).map(\.key) {
      finish(id, .failed("the agent is not running"))
    }
  }
}

/// `createPiDriver(io, options)`: `schedule` runs the request timeouts; `randomInt` picks the id prefix (tests).
@MainActor
public func createPiDriver(
  io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler,
  randomInt: () -> Int = { Int.random(in: 1..<(1 << 31)) }
) -> PiDriver {
  PiDriver(io: io, options: options, schedule: schedule, randomInt: randomInt)
}
