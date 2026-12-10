// Drives one long-lived `claude -p` over stream-json (PRD F23 / §6.17; message sequences in
// scripts/spikes/53-gui-claude-stream-lab.mjs): `initialize` and `get_settings` for the pickers and the `/` menu, user
// messages in, `can_use_tool` answered with `control_response`, `set_model` / `set_permission_mode` /
// `apply_flag_settings` for the pickers, `interrupt`. Its hooks still fire (§6.17), so status comes from them, not from
// here. Port of src/main/gui/claude-driver.ts; pure: timers come from the host's scheduler, the clock is injected.
import Foundation

/// `createClaudeDriver(io, options)`. `schedule` runs the control requests' timeouts; `compactRule` is where Claude
/// compacts by itself, from the environment the agent inherits (`SessionMeta.autoCompactRuleFromEnv`); `now` (epoch ms)
/// names the control requests and stamps items without a timestamp.
@MainActor
public func createClaudeDriver(
  io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler,
  compactRule: AutoCompactRule = AutoCompactRule(enabled: true),
  now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }
) -> ClaudeDriver {
  ClaudeDriver(io: io, options: options, schedule: schedule, compactRule: compactRule, now: now)
}

@MainActor
public final class ClaudeDriver: GuiDriver {
  private enum ControlOutcome {
    case ok(JSONObject)
    case failed(String)

    var ok: Bool {
      if case .ok = self { return true }
      return false
    }
  }

  private struct Pending {
    let complete: (ControlOutcome) -> Void
    var cancel: (@MainActor () -> Void)?
  }

  static let initTimeoutMs = 60_000

  /// Held weakly: the host session is the IO and holds the driver.
  private weak var io: (any DriverIO)?
  private let options: DriverOptions
  private let schedule: RpcScheduler
  private let compactRule: AutoCompactRule
  private let now: () -> Double
  private let normalizer: ClaudeStreamNormalizer
  /// Ultracode's workflow runs (PRD F25): their cards and the sidebar's WorkflowRow.
  private let workflows: ClaudeWorkflowTracker
  /// Every background task, not only workflow runs: the session is not idle while one is open.
  private let tasks = ClaudeTaskTracker()
  private var pending: [String: Pending] = [:]
  /// `tool_use_id` → the `can_use_tool` request asking for it: a tool result answers it (seen on replay).
  private var asks: [String: String] = [:]
  /// Context (Figma 52G): the last main-thread reply's tokens, and the window its model ran with — only a turn's result
  /// names that, so the first turn's figure comes at its end.
  private var reply: ClaudeStreamTokens?
  private var contextWindow: (model: String?, size: Double)?
  private var n = 0
  private var initialize: JSONObject?
  private var isReady = false
  private var sessionId: String?
  private var current: ClaudePickerState
  private var config: [GuiConfigOption] = []
  /// The / menu (Figma 59H): the latest commands (initialize, commands_changed) and skills (each turn's system/init).
  private var commands: [GuiCommand] = []
  private var skills: Set<String> = []

  init(
    io: any DriverIO, options: DriverOptions, schedule: @escaping RpcScheduler, compactRule: AutoCompactRule,
    now: @escaping () -> Double
  ) {
    self.io = io
    self.options = options
    self.schedule = schedule
    self.compactRule = compactRule
    self.now = now
    normalizer = ClaudeStreamNormalizer(cwd: options.cwd, lang: options.lang, now: now, keep: options.keepImage)
    workflows = ClaudeWorkflowTracker(now: now)
    // A saved level started with (launch.ts --permission-mode) is also where 计划 off returns to.
    current = ClaudePickerState(model: options.model, level: options.permission)
  }

  private func reportContext() {
    guard let reply, let contextWindow, contextWindow.model == reply.model else { return }
    io?.context(SessionMeta.claudeStreamContext(reply, windowTokens: contextWindow.size, rule: compactRule))
  }

  private func commandsEvent(_ list: [GuiCommand]) -> GuiEvent {
    commands = list
    return .commands(ClaudeStream.markSkills(list, skills: skills))
  }

  // MARK: Control requests

  private func control(_ request: JSONObject, timeoutMs: Int? = nil, complete: @escaping (ControlOutcome) -> Void) {
    n += 1
    let id = "wavi-\(String(Int(now()), radix: 36))-\(n)"
    pending[id] = Pending(complete: complete)
    if let timeoutMs, timeoutMs != 0 {
      let subtype = request["subtype"]?.string ?? "undefined"
      let cancel = schedule(timeoutMs) { [weak self] in self?.finish(id, .failed("\(subtype) timed out")) }
      if pending[id] != nil { pending[id]?.cancel = cancel } else { cancel() }
    }
    let message = JSONObject([
      ("type", .string("control_request")), ("request_id", .string(id)), ("request", .object(request)),
    ])
    if io?.write(message) != true { finish(id, .failed("the agent is not running")) }
  }

  private func control(_ request: JSONObject, timeoutMs: Int? = nil) async -> ControlOutcome {
    await withCheckedContinuation { continuation in
      control(request, timeoutMs: timeoutMs) { continuation.resume(returning: $0) }
    }
  }

  private func finish(_ id: String, _ outcome: ControlOutcome) {
    guard let entry = pending.removeValue(forKey: id) else { return }
    entry.cancel?()
    entry.complete(outcome)
  }

  private static func request(_ subtype: String, _ fields: [(String, OrderedJSON?)] = []) -> JSONObject {
    OrderedJSON.fields([("subtype", .string(subtype))] + fields).object!
  }

  // MARK: Pickers

  private func emitConfig() {
    guard let initialize else { return }
    config = ClaudeStream.claudeConfig(initialize, current, lang: options.lang)
    io?.emit([.config(config)])
  }

  private func takeInit(_ response: JSONObject) {
    initialize = response
    if let list = response["commands"]?.array { io?.emit([commandsEvent(ClaudeStream.commandsOf(list))]) }
    emitConfig()
  }

  private func takeUltracode(_ response: JSONObject) {
    guard let ultracode = ClaudeStream.settingsUltracode(response) else { return }
    current.ultracode = ultracode.on
    current.ultracodeAvailable = ultracode.available
  }

  /// Ultracode as Claude applies it now: a set without an error can still leave it off (2.1.322, PRD §6.20).
  private func readUltracode() async {
    if case .ok(let response) = await control(Self.request("get_settings"), timeoutMs: 10_000) {
      takeUltracode(response)
    }
  }

  private static func settingsEffort(_ response: JSONObject) -> String? {
    // Claude 2.1.317 answers `{ effective, sources, applied }`; `effective` is what the session runs with (§6.17).
    let settings = response["effective"]?.object ?? response["settings"]?.object ?? response
    return settings["effortLevel"]?.string ?? settings["effort"]?.string
  }

  private func becomeReady() {
    if isReady { return }
    isReady = true
    io?.ready()
  }

  private func handshake() {
    control(Self.request("initialize"), timeoutMs: Self.initTimeoutMs) { [weak self] outcome in
      guard let self else { return }
      switch outcome {
      case .failed(let error):
        io?.fail(localized("Claude 没有完成初始化：\(error)", options.lang))
      case .ok(let response):
        takeInit(response)
        // The effort the user set (settings, flags) is not in `initialize`; an older Claude may not know get_settings.
        control(Self.request("get_settings"), timeoutMs: 10_000) { [weak self] settings in
          guard let self else { return }
          if case .ok(let response) = settings {
            if let effort = Self.settingsEffort(response) { current.effort = effort }
            takeUltracode(response)
            emitConfig()
          }
          becomeReady()
        }
      }
    }
  }

  // MARK: Messages

  private func controlResponse(_ message: JSONObject, replay: Bool) {
    let response = message["response"]?.object ?? JSONObject()
    let body = response["response"]?.object ?? JSONObject()
    if let id = response["request_id"]?.string, pending[id] != nil {
      finish(
        id,
        response["subtype"] == .string("success") ? .ok(body) : .failed(response["error"]?.string ?? "error"))
      return
    }
    // A reattached session: the earlier run's `initialize` answer is among the kept lines.
    if replay, response["subtype"] == .string("success"), body["commands"]?.array != nil, body["models"]?.array != nil {
      takeInit(body)
    }
  }

  private func noteSession(_ message: JSONObject) {
    guard let id = message["session_id"]?.string, !id.isEmpty, id != sessionId else { return }
    sessionId = id
    io?.agentSession(id)
  }

  /// Tool results in a user message settle the asks for those calls (they were answered before we saw them).
  private func settleAnswered(_ message: JSONObject) {
    for block in message["message"]?.object?["content"]?.array ?? [] {
      guard let block = block.object, block["type"] == .string("tool_result") else { continue }
      let toolUseId = block["tool_use_id"]?.string ?? ""
      guard let requestId = asks[toolUseId] else { continue }
      asks[toolUseId] = nil
      io?.emit(normalizer.settle(requestId))
    }
  }

  /// A replayed message the user typed (not a tool result): a turn was running from here.
  private static func isUserTurn(_ message: JSONObject) -> Bool {
    if message["parent_tool_use_id"]?.string != nil { return false }
    let content = message["message"]?.object?["content"]
    if let text = content?.string { return !JSText.trim(text).isEmpty }
    return (content?.array ?? []).contains {
      $0.object?["type"] == .string("text") || $0.object?["type"] == .string("image")
    }
  }

  private func systemInit(_ message: JSONObject) {
    noteSession(message)
    if let list = message["skills"]?.array {
      let next = Set(list.compactMap(\.string))
      let changed = next != skills
      skills = next
      if changed && !commands.isEmpty { io?.emit([commandsEvent(commands)]) }
    }
    let model = message["model"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    let mode = message["permissionMode"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    // Each turn's init names the resolved model (`claude-haiku-5-5`); the picker holds the alias (`haiku`).
    let chosen = (initialize?["models"]?.array ?? []).first {
      $0.object != nil && $0.object?["value"] == current.model.map(OrderedJSON.string)
    }
    let sameModel =
      model == nil || model == current.model || chosen?.object?["resolvedModel"] == model.map(OrderedJSON.string)
    if !sameModel || (mode != nil && mode != current.mode) {
      if let model, !sameModel { current.model = model }
      if let mode { current.mode = mode }
      emitConfig()
    }
  }

  private func result(_ message: JSONObject, replay: Bool) {
    noteSession(message)
    // A turn with no reply since the last compaction (the /compact turn) says nothing about the reply's window.
    if let reply, let size = SessionMeta.claudeStreamWindow(.object(message), model: reply.model) {
      contextWindow = (reply.model, size)
      reportContext()
    }
    // 快速 on but not serving: the turn's result says why (Figma 65 tooltip).
    if current.fast == true && !replay {
      let blocked = message["fast_mode_state"] == .string("on") ? nil : message["fast_mode_disabled_reason"]?.string
      if blocked != current.fastBlocked {
        current.fastBlocked = blocked
        emitConfig()
      }
    }
    if !replay {
      // An interrupt ends the turn with `error_during_execution`: stopped by the user, not failed.
      let interrupted = message["subtype"] == .string("error_during_execution")
      let failed = message["is_error"] == .bool(true) && !interrupted
      let text = message["result"]?.string.flatMap { $0.isEmpty ? nil : $0 }
      io?.turnEnd(TurnOutcome(failed: failed, message: failed ? text : nil, interrupted: interrupted ? true : nil))
    }
  }

  // MARK: GuiDriver

  public func start() { handshake() }

  public func line(_ message: JSONObject, replay: Bool) {
    switch message["type"]?.string {
    case "control_response":
      controlResponse(message, replay: replay)
      return
    case "control_request":
      let request = message["request"]?.object ?? JSONObject()
      let requestId = message["request_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
      guard request["subtype"] == .string("can_use_tool") else {
        // Hook callbacks and SDK MCP servers are not registered by Wavi: nothing else should ask.
        if let requestId, !replay {
          _ = io?.write(
            JSONObject([
              ("type", .string("control_response")),
              (
                "response",
                .fields([
                  ("subtype", .string("error")), ("request_id", .string(requestId)),
                  ("error", .string("not supported by Wavi")),
                ])
              ),
            ]))
        }
        return
      }
      // Answered before the app quit, its tool still running: not asked again.
      if replay, let requestId, options.answered?.contains(requestId) == true { return }
      if let toolUseId = request["tool_use_id"]?.string, !toolUseId.isEmpty, let requestId {
        asks[toolUseId] = requestId
      }
    case "assistant":
      if let tokens = SessionMeta.claudeStreamTokens(.object(message)) {
        reply = tokens
        reportContext()
      }
    case "system":
      if message["subtype"] == .string("compact_boundary") {
        // Not known again until the next reply (as the statusLine says after /compact).
        reply = nil
        io?.context(nil)
      }
      if message["subtype"] == .string("init") { systemInit(message) }
    case "result":
      result(message, replay: replay)
    case "user":
      settleAnswered(message)
      if replay && Self.isUserTurn(message) { io?.emit([.busy(true, at: nil)]) }
    default:
      break
    }
    if let runs = workflows.push(message) { io?.workflows(runs) }
    if tasks.push(message) { io?.backgroundChanged() }
    // commands_changed: marked with the skills known so far.
    let events = normalizer.push(message).map { event -> GuiEvent in
      if case .commands(let list) = event { return commandsEvent(list) }
      return event
    }
    if !events.isEmpty { io?.emit(events) }
  }

  public func replayed() {
    if initialize != nil { becomeReady() } else { handshake() }
  }

  public func send(_ text: String, attachments: [String]) async -> Bool {
    let split = await GuiAttachments.split(attachments) { [weak self] path in await self?.io?.image(path) ?? nil }
    let images: [OrderedJSON] = split.images.map { image in
      .fields([
        ("type", .string("image")),
        (
          "source",
          .fields([
            ("type", .string("base64")), ("media_type", .string(image.mediaType)), ("data", .string(image.data)),
          ])
        ),
      ])
    }
    let body = GuiAttachments.withPaths(text, split.paths)
    let content: OrderedJSON =
      images.isEmpty
      ? .string(body)
      : .array((body.isEmpty ? [] : [.fields([("type", .string("text")), ("text", .string(body))])]) + images)
    // `origin` says a person typed it, as the TUI's keyboard does (PRD §6.17): without it Claude does not name the
    // session from a first message that is a slash command or skill.
    return io?.write(
      JSONObject([
        ("type", .string("user")), ("message", .fields([("role", .string("user")), ("content", content)])),
        ("origin", .fields([("kind", .string("human"))])),
      ])) ?? false
  }

  public func answer(_ answer: GuiAnswer) -> Bool {
    guard let ask = normalizer.pending(answer.id) else { return false }
    let response = ClaudeStream.claudeAnswerResponse(ask, answer)
    let message = JSONObject([
      ("type", .string("control_response")),
      (
        "response",
        .fields([
          ("subtype", .string("success")), ("request_id", .string(ask.requestId)), ("response", .object(response)),
        ])
      ),
    ])
    guard io?.write(message) == true else { return false }
    asks = asks.filter { $0.value != ask.requestId }
    io?.emit(normalizer.settle(answer.id))
    // Approving a plan switches the permission mode for the rest of the session.
    if case .plan(_, let decision, _) = answer, decision != .keepPlanning {
      current.mode = decision == .approveAuto ? "acceptEdits" : "default"
      current.level = GuiPermission.claudeLevel(current.mode, before: nil)
      emitConfig()
    }
    return true
  }

  public func interrupt() -> Bool {
    guard isReady else { return false }
    control(Self.request("interrupt")) { _ in }
    return true
  }

  public func stopTask(_ taskId: String) async -> Bool {
    guard isReady else { return false }
    return await control(Self.request("stop_task", [("task_id", .string(taskId))]), timeoutMs: 10_000).ok
  }

  // Figma 90G: `rewind_files` (2.1.325, the SDK's file checkpointing; on with the launch env, launch.ts). A dry run
  // answers `{ canRewind, filesChanged: [...] }`, the real one `{ canRewind }`; a message with no checkpoint fails.
  public func rewindFiles(_ messageId: String, dryRun: Bool) async -> RewindFilesResult? {
    guard isReady else { return .failed(reason: "the agent is not running") }
    let request = Self.request(
      "rewind_files", [("user_message_id", .string(messageId)), ("dry_run", dryRun ? .bool(true) : nil)])
    switch await control(request, timeoutMs: 30_000) {
    case .failed(let error):
      return .failed(reason: error)
    case .ok(let response):
      guard response["canRewind"] == .bool(true) else {
        return .failed(reason: response["error"]?.string ?? "no checkpoint for this message")
      }
      return .ok(files: response["filesChanged"]?.array?.count ?? 0)
    }
  }

  public func setConfig(_ id: String, value: String) async -> Bool {
    let option = config.first { $0.id == id }
    let offered = option?.values.contains { $0.value == value } == true
    // The level 计划 returns to: the one chosen before it (or before Claude was put in plan mode some other way).
    let mode = current.mode ?? initialize?["current_permission_mode"]?.string
    let level = GuiPermission.claudeLevel(mode, before: current.level)
    // While planning, a level is only where 计划 off returns to.
    if id == "permission" && mode == "plan" && offered {
      current.level = GuiPermission(rawValue: value)
      emitConfig()
      return true
    }
    guard offered, let request = ClaudeStream.claudeConfigRequest(id, value, level: level, ultracode: current.ultracode)
    else { return false }
    guard await control(request, timeoutMs: 15_000).ok else { return false }
    switch id {
    case "model":
      current.model = value
      // Whether ultracode is on, and can be, depends on the model (xhigh) and the effort change (PRD §6.20).
      await readUltracode()
    case "effort":
      current.effort = value
      await readUltracode()
    case "fast":
      current.fast = value == "on"
      current.fastBlocked = nil
    case "ultracode":
      await readUltracode()
    default:
      if let newMode = request["mode"]?.string {
        current.level = id == "permission" ? GuiPermission(rawValue: value) : level
        current.mode = newMode
      }
    }
    emitConfig()
    return true
  }

  public func backgroundWork() -> Bool { tasks.open() }

  public func closed() {
    for id in Array(pending.keys) { finish(id, .failed("the agent is not running")) }
  }
}
