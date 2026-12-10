// Claude's `-p` stream-json output → GUI events (PRD F23 / §6.17). Port of src/main/gui/claude-stream.ts. Finished
// `assistant` / `user` messages have the transcript's shape and go through the phone's parser (ChatParser) after three
// renames; `stream_event` deltas become the live block; `can_use_tool` requests become prompts. Pure: the session host
// owns the process. Replayed against Vectors/claude-stream.json.
import Foundation

/// What the driver keeps for the pickers: Claude's own permission `mode`, and the level 计划 returns to.
public struct ClaudePickerState: Hashable, Sendable {
  public var model: String?
  public var effort: String?
  public var mode: String?
  public var level: GuiPermission?
  /// Figma 65: 快速 as chosen, and why Claude says it is not serving (a result's `fast_mode_disabled_reason`).
  public var fast: Bool?
  public var fastBlocked: String?
  /// Figma 74A: Ultracode as Claude applies it (`get_settings` `applied.ultracode`), and whether it can be on at all.
  public var ultracode: Bool?
  public var ultracodeAvailable: Bool?

  public init(
    model: String? = nil, effort: String? = nil, mode: String? = nil, level: GuiPermission? = nil, fast: Bool? = nil,
    fastBlocked: String? = nil, ultracode: Bool? = nil, ultracodeAvailable: Bool? = nil
  ) {
    self.model = model
    self.effort = effort
    self.mode = mode
    self.level = level
    self.fast = fast
    self.fastBlocked = fastBlocked
    self.ultracode = ultracode
    self.ultracodeAvailable = ultracodeAvailable
  }
}

/// A `can_use_tool` request still waiting, kept to build the answer.
public struct ClaudePending: Hashable, Sendable {
  public var requestId: String
  public var tool: String
  public var input: JSONObject
  public var suggestions: [OrderedJSON]

  public init(requestId: String, tool: String, input: JSONObject, suggestions: [OrderedJSON]) {
    self.requestId = requestId
    self.tool = tool
    self.input = input
    self.suggestions = suggestions
  }
}

/// Values by key in the order they were first set (a JavaScript `Map`).
struct InsertionOrdered<Value> {
  private(set) var keys: [String] = []
  private var values: [String: Value] = [:]

  var count: Int { keys.count }
  var isEmpty: Bool { keys.isEmpty }
  var orderedValues: [Value] { keys.map { values[$0]! } }

  subscript(key: String) -> Value? {
    get { values[key] }
    set {
      if let newValue {
        if values.updateValue(newValue, forKey: key) == nil { keys.append(key) }
      } else if values.removeValue(forKey: key) != nil {
        keys.removeAll { $0 == key }
      }
    }
  }

  /// `map.delete(map.keys().next().value)`.
  mutating func removeFirst() {
    guard let first = keys.first else { return }
    self[first] = nil
  }

  mutating func removeAll() {
    keys = []
    values = [:]
  }
}

public enum ClaudeStream {
  /// The 权限 levels of a Claude GUI session (`guiPermissionLevels('claude')`).
  static let permissionLevels: [GuiPermission] = GuiAgents.guiPermissionLevels(.claude)

  /// claude-stream.ts's `str`: any string.
  static func str(_ value: OrderedJSON?) -> String? { value?.string }

  /// A non-empty string (`str(x)` used as a condition).
  static func truthy(_ value: OrderedJSON?) -> String? {
    guard let s = value?.string, !s.isEmpty else { return nil }
    return s
  }

  /// `a === b` on JSON values: an object or array is never equal to another.
  static func strictlyEqual(_ a: OrderedJSON?, _ b: OrderedJSON?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case (.object?, _), (.array?, _), (_, .object?), (_, .array?): return false
    default: return a == b
    }
  }

  /// hooks/normalize.ts's `safeSuggestions`: Claude's suggestions without a mode switch or a write to
  /// ~/.claude/settings.json (PRD §6.6).
  public static func safeSuggestions(_ raw: OrderedJSON?) -> [OrderedJSON] {
    (raw?.array ?? []).filter { s in
      guard let s = s.object else { return false }
      return s["type"] != .string("setMode") && s["destination"] != .string("userSettings")
    }
  }

  /// Claude's `fast_mode_disabled_reason` (2.1.319) in words, for the 快速 button's tooltip; nil = nothing to say.
  public static func claudeFastHint(_ reason: String?, lang: Lang) -> String? {
    guard let reason, !reason.isEmpty, reason != "pending", reason != "sdk_opt_in_required" else { return nil }
    let why: String =
      switch reason {
      case "extra_usage_disabled": localized("账户没有开启额外用量", lang)
      case "free": localized("免费账户不能用", lang)
      case "model_not_allowed": localized("组织不允许这个模型", lang)
      case "not_first_party": localized("只在直接连 Anthropic API 时可用", lang)
      case "preference": localized("组织设置关掉了快速模式", lang)
      case "disabled_by_env": localized("环境变量关掉了快速模式", lang)
      case "network_error": localized("查不到是否可用（网络错误）", lang)
      default: reason
      }
    return localized("快速没有生效：\(why)", lang)
  }

  /// The transcript parser reads camelCase fields, `isMeta` and `isSidechain`; stream-json has its own names. A
  /// subagent's messages keep the id of the Agent / Task call they belong to (`parentToolUseId`): they show under its
  /// row (Figma 59J).
  public static func asTranscriptLine(_ message: JSONObject, cwd: String) -> JSONObject {
    var line = message
    line["cwd"] = .string(cwd)
    if let result = message["tool_use_result"] { line["toolUseResult"] = result }
    if case .number(let ms)? = message["thinking_duration_ms"] { line["thinkingDurationMs"] = .number(ms) }
    // A skill's text after a Skill call or a `/skill`: `isMeta` in the transcript, `isSynthetic` in stream-json.
    if message["isSynthetic"] == .bool(true) { line["isMeta"] = .bool(true) }
    if case .string(let parent)? = message["parent_tool_use_id"] {
      line["isSidechain"] = .bool(true)
      line["parentToolUseId"] = .string(parent)
    }
    return line
  }

  static func answerOptions(_ lang: Lang) -> [GuiPermissionOption] {
    [
      GuiPermissionOption(id: "reject_once", label: localized("拒绝", lang), kind: .rejectOnce),
      GuiPermissionOption(id: "allow_always", label: localized("总是允许", lang), kind: .allowAlways),
      GuiPermissionOption(id: "allow_once", label: localized("允许", lang), kind: .allowOnce),
    ]
  }

  static func questionsOf(_ input: JSONObject) -> [GuiQuestion] {
    (input["questions"]?.array ?? []).compactMap(\.object).map { q in
      GuiQuestion(
        question: str(q["question"]) ?? "", header: truthy(q["header"]),
        options: (q["options"]?.array ?? []).compactMap(\.object).map {
          GuiQuestion.Option(label: str($0["label"]) ?? "", description: truthy($0["description"]))
        }, multiSelect: q["multiSelect"] == .bool(true))
    }
  }

  /// What a permission card says the tool wants to do.
  static func detailOf(_ tool: String, _ input: JSONObject, _ description: String?, _ cwd: String?) -> String {
    if tool == "Bash", let command = truthy(input["command"]) { return command }
    // Relative to the session's folder, as the tool row shows it.
    if let path = truthy(input["file_path"]) { return TranscriptChat.rel(path, cwd) }
    return str(input["url"]) ?? str(input["pattern"]) ?? description ?? tool
  }

  /// Above this many lines of old + new text a permission card shows no diff (the card stays small and quick).
  static let promptDiffLines = 200

  /// Figma 59I: the change an Edit / MultiEdit / Write asks to make (Write as a new file: all additions).
  public static func permissionDiff(_ tool: String, _ input: JSONObject, cwd: String?) -> FileDiff? {
    guard let path = truthy(input["file_path"]) else { return nil }
    let pairs: [(String, String)]
    switch tool {
    case "Edit": pairs = [(str(input["old_string"]) ?? "", str(input["new_string"]) ?? "")]
    case "MultiEdit":
      pairs = (input["edits"]?.array ?? []).compactMap(\.object).map {
        (str($0["old_string"]) ?? "", str($0["new_string"]) ?? "")
      }
    case "Write": pairs = [("", str(input["content"]) ?? "")]
    default: return nil
    }
    func count(_ text: String) -> Int { text.isEmpty ? 0 : text.utf16.filter { $0 == 0x0A }.count + 1 }
    let lines = pairs.reduce(0) { $0 + count($1.0) + count($1.1) }
    if pairs.isEmpty || lines > promptDiffLines { return nil }
    let hunks =
      tool == "Write"
      ? [TranscriptChat.addedFile(pairs[0].1)] : pairs.flatMap { TranscriptChat.lineDiff($0.0, $0.1) }
    return TranscriptChat.fileDiffs([(path: TranscriptChat.rel(path, cwd), hunks: hunks)]).first
  }

  /// Figma 74A: what a Workflow call will run — its name and the phases its script declares (none for a saved one).
  public static func workflowCall(_ input: JSONObject) -> GuiWorkflowCall {
    let meta = input["script"]?.string.flatMap(Workflows.scriptMeta)
    return GuiWorkflowCall(name: meta?.name ?? str(input["name"]) ?? "workflow", phases: meta?.phases ?? [])
  }

  public static func promptOf(_ pending: ClaudePending, description: String? = nil, cwd: String? = nil, lang: Lang)
    -> GuiPrompt
  {
    let id = pending.requestId
    if pending.tool == "AskUserQuestion" { return .question(id: id, questions: questionsOf(pending.input)) }
    if pending.tool == "ExitPlanMode" { return .plan(id: id, plan: str(pending.input["plan"]) ?? "") }
    let options =
      pending.suggestions.isEmpty ? answerOptions(lang).filter { $0.kind != .allowAlways } : answerOptions(lang)
    let workflow = pending.tool == "Workflow" ? workflowCall(pending.input) : nil
    return .permission(
      GuiPermissionPrompt(
        id: id, tool: pending.tool,
        detail: workflow?.name ?? detailOf(pending.tool, pending.input, description, cwd), options: options,
        diff: permissionDiff(pending.tool, pending.input, cwd: cwd), workflow: workflow))
  }

  public static func commandsOf(_ raw: [OrderedJSON]) -> [GuiCommand] {
    raw.compactMap(\.object).compactMap { c in
      guard let name = truthy(c["name"]) else { return nil }
      return GuiCommand(
        name: name, description: withoutSource(str(c["description"]) ?? ""), argumentHint: truthy(c["argumentHint"]),
        kind: .command)
    }
  }

  /// `description.replace(/\s*\((user|project|plugin[^)]*)\)\s*$/, '')`: the source Claude appends to a command's
  /// description.
  static func withoutSource(_ text: String) -> String {
    let u = Array(text.utf16)
    guard let close = u.lastIndex(where: { !JSText.isWhitespace($0) }), u[close] == 0x29 else { return text }
    // The content between the parentheses has no `)`: the `(` comes after the previous one.
    let from = (u[..<close].lastIndex(of: 0x29) ?? -1) + 1
    for open in from..<close where u[open] == 0x28 {
      let content = Array(u[(open + 1)..<close])
      let matches =
        content == Array("user".utf16) || content == Array("project".utf16) || content.starts(with: "plugin".utf16)
      guard matches else { continue }
      var start = open
      while start > 0, JSText.isWhitespace(u[start - 1]) { start -= 1 }
      return JSText.string(u[..<start])
    }
    return text
  }

  /// Figma 59H: the commands Claude's `system/init` lists under `skills` are skills. `initialize` and
  /// `commands_changed` do not say which commands are skills, and init comes only with a turn: until the first one,
  /// every entry is a command.
  public static func markSkills(_ commands: [GuiCommand], skills: Set<String>) -> [GuiCommand] {
    commands.map { c in
      var c = c
      c.kind = skills.contains(c.name) ? .skill : .command
      return c
    }
  }

  /// The pickers from `initialize` (models, their effort levels, permission modes) and `get_settings`' effort.
  public static func claudeConfig(_ initialize: JSONObject, _ current: ClaudePickerState, lang: Lang)
    -> [GuiConfigOption]
  {
    let all = (initialize["models"]?.array ?? []).compactMap(\.object)
    // Figma 65 (the author, 2026-11-08): no 「Default (recommended)」 — it is listed as the model it resolves to
    // (2.1.319: `default` → claude-opus-5-5, the same as `opus`). Kept only when no other entry is that model.
    let fallbackIndex = all.firstIndex { $0["value"] == .string("default") }
    let fallback = fallbackIndex.map { all[$0] }
    let twin = fallback.flatMap { f in
      all.first {
        $0["value"] != .string("default") && $0["resolvedModel"] != nil
          && strictlyEqual($0["resolvedModel"], f["resolvedModel"])
      }
    }
    let models = twin != nil ? all.enumerated().filter { $0.offset != fallbackIndex }.map(\.element) : all
    let values = models.compactMap { m -> GuiConfigValue? in
      guard let value = truthy(m["value"]) else { return nil }
      return GuiConfigValue(value: value, label: str(m["displayName"]) ?? value)
    }
    // A resolved id (`claude-haiku-5-5`, as each turn's init reports it) maps back to its alias; no model chosen, or
    // `default`, is the model `default` resolves to.
    let chosenModel = current.model.flatMap { $0.isEmpty ? nil : $0 }
    let wanted = chosenModel == nil || chosenModel == "default" ? str(fallback?["resolvedModel"]) : chosenModel
    var byResolved: JSONObject?
    if let wanted, !wanted.isEmpty {
      byResolved =
        models.first { $0["value"] != .string("default") && $0["resolvedModel"] == .string(wanted) }
        ?? models.first { $0["resolvedModel"] == .string(wanted) }
    }
    let model =
      if let chosenModel, values.contains(where: { $0.value == chosenModel }) {
        chosenModel
      } else {
        str(byResolved?["value"]) ?? values.first?.value ?? "default"
      }
    var config = [
      GuiConfigOption(id: "model", category: .model, label: localized("模型", lang), current: model, values: values)
    ]
    let chosen = models.first { $0["value"] == .string(model) }
    let levels = (chosen?["supportedEffortLevels"]?.array ?? []).compactMap(\.string)
    if chosen?["supportsEffort"] == .bool(true), !levels.isEmpty {
      let effort: String =
        if let e = current.effort, !e.isEmpty, levels.contains(e) {
          e
        } else {
          levels.contains("high") ? "high" : levels[0]
        }
      config.append(
        GuiConfigOption(
          id: "effort", category: .thoughtLevel, label: localized("推理强度", lang), current: effort,
          values: levels.map { GuiConfigValue(value: $0, label: GuiChat.effortLabel($0, lang: lang)) }))
    }
    // 计划 is Claude's `plan` permission mode; the level it returns to is the one chosen before it.
    let mode = current.mode ?? str(initialize["current_permission_mode"]) ?? "default"
    config.append(
      GuiChat.permissionOption(permissionLevels, GuiPermission.claudeLevel(mode, before: current.level), lang: lang))
    config.append(GuiChat.planOption(mode == "plan", lang: lang))
    // 快速 (Figma 65): only a model Claude says can answer faster. In `-p` it is off until the session opts in (a flag
    // setting), which is what turning it on sends.
    if chosen?["supportsFastMode"] == .bool(true) {
      let on = current.fast == true
      config.append(
        GuiChat.fastOption(on, hint: on ? claudeFastHint(current.fastBlocked, lang: lang) : nil, lang: lang))
    }
    // Figma 74A: Ultracode only while Claude says it can be on here (its own rule for hosts, 2.1.322).
    if current.ultracodeAvailable == true {
      config.append(GuiChat.ultracodeOption(current.ultracode == true, lang: lang))
    }
    return config
  }

  /// `get_settings` `applied`: whether ultracode is on and can be (2.1.322; absent from older Claudes).
  public static func settingsUltracode(_ response: JSONObject) -> (on: Bool, available: Bool)? {
    guard let applied = response["applied"]?.object, let available = applied["ultracodeAvailable"]?.bool else {
      return nil
    }
    return (applied["ultracode"] == .bool(true), available)
  }

  /// The control request that applies a picker change; `level` is the permission level 计划 off returns to.
  /// `ultracode` is sent along with an effort change: one without it turns ultracode off (2.1.322).
  public static func claudeConfigRequest(
    _ id: String, _ value: String, level: GuiPermission = .ask, ultracode: Bool? = nil
  ) -> JSONObject? {
    func object(_ fields: [(String, OrderedJSON?)]) -> JSONObject { OrderedJSON.fields(fields).object! }
    switch id {
    case "model":
      return object([("subtype", .string("set_model")), ("model", .string(value))])
    case "permission":
      guard let level = GuiPermission(rawValue: value), permissionLevels.contains(level) else { return nil }
      return object([("subtype", .string("set_permission_mode")), ("mode", .string(level.claudeMode))])
    case "plan":
      return object([
        ("subtype", .string("set_permission_mode")), ("mode", .string(value == "on" ? "plan" : level.claudeMode)),
      ])
    case "effort":
      return object([
        ("subtype", .string("apply_flag_settings")),
        ("settings", .fields([("effortLevel", .string(value)), ("ultracode", ultracode.map(OrderedJSON.bool))])),
      ])
    case "fast":
      return object([
        ("subtype", .string("apply_flag_settings")), ("settings", .fields([("fastMode", .bool(value == "on"))])),
      ])
    case "ultracode":
      return object([
        ("subtype", .string("apply_flag_settings")), ("settings", .fields([("ultracode", .bool(value == "on"))])),
      ])
    default:
      return nil
    }
  }

  /// The `can_use_tool` response for an answer (§6.17: allow + updatedInput, deny + message).
  public static func claudeAnswerResponse(_ pending: ClaudePending, _ answer: GuiAnswer) -> JSONObject {
    func object(_ fields: [(String, OrderedJSON?)]) -> JSONObject { OrderedJSON.fields(fields).object! }
    func reason(_ message: String?, _ fallback: String) -> String {
      let trimmed = message.map(JSText.trim) ?? ""
      return trimmed.isEmpty ? fallback : trimmed
    }
    let input = OrderedJSON.object(pending.input)
    switch answer {
    case .question(_, let answers):
      var updated = pending.input
      updated["answers"] = answers.json { .string($0) }
      return object([("behavior", .string("allow")), ("updatedInput", .object(updated))])
    case .plan(_, let decision, let message):
      if decision == .keepPlanning {
        return object([("behavior", .string("deny")), ("message", .string(reason(message, "Keep planning.")))])
      }
      let mode = decision == .approveAuto ? "acceptEdits" : "default"
      return object([
        ("behavior", .string("allow")), ("updatedInput", input),
        (
          "updatedPermissions",
          .array([
            .fields([("type", .string("setMode")), ("mode", .string(mode)), ("destination", .string("session"))])
          ])
        ),
      ])
    case .permission(_, let optionId, let message):
      if optionId == "allow_once" { return object([("behavior", .string("allow")), ("updatedInput", input)]) }
      // The same filter as the TUI's PermissionRequest: no silent mode switch, nothing written to ~/.claude (§6.6).
      if optionId == "allow_always" {
        return object([
          ("behavior", .string("allow")), ("updatedInput", input),
          ("updatedPermissions", .array(safeSuggestions(.array(pending.suggestions)))),
        ])
      }
      return object([("behavior", .string("deny")), ("message", .string(reason(message, "The user declined this.")))])
    }
  }
}

/// Turns stdout messages into GUI events and keeps the `can_use_tool` requests still waiting.
public final class ClaudeStreamNormalizer {
  private let parser: ChatParser
  private let cwd: String
  private let lang: Lang
  private var waiting = InsertionOrdered<ClaudePending>()
  private var live: GuiLive?

  /// `createClaudeStreamNormalizer(cwd, now, keep)`; `lang` is the language of the text it writes.
  public init(
    cwd: String, lang: Lang, now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 },
    keep: KeepImage? = nil
  ) {
    self.cwd = cwd
    self.lang = lang
    parser = TranscriptChat.createChatParser(.claude, lang: lang, now: now, keep: keep)
  }

  /// The pending request behind a prompt id (the request id).
  public func pending(_ id: String) -> ClaudePending? { waiting[id] }

  /// Forgets a prompt once answered.
  public func settle(_ id: String) -> [GuiEvent] {
    guard waiting[id] != nil else { return [] }
    waiting[id] = nil
    return [.promptDone(id: id)]
  }

  private func parse(_ message: JSONObject) -> [GuiEvent] {
    let changed = parser.push(OrderedJSON.object(ClaudeStream.asTranscriptLine(message, cwd: cwd)).stringify())
    var events: [GuiEvent] = []
    if message["type"] == .string("assistant"), live != nil, message["parent_tool_use_id"]?.string == nil {
      live = nil
      events.append(.live(nil))
    }
    if !changed.isEmpty {
      events.append(.items(changed.map { GuiItemChange(index: $0, item: parser.items[$0]) }))
    }
    return events
  }

  private func streamEvent(_ message: JSONObject) -> [GuiEvent] {
    // A subagent streams too; its text is not the conversation's (its finished messages show under its Agent row).
    if message["parent_tool_use_id"]?.string != nil { return [] }
    let event = message["event"]?.object ?? JSONObject()
    if event["type"] == .string("content_block_start") {
      let block = event["content_block"]?.object ?? JSONObject()
      guard let type = block["type"]?.string, let kind = GuiLive.Kind(rawValue: type) else { return [] }
      live = GuiLive(kind: kind, text: "")
      return [.live(live)]
    }
    if event["type"] == .string("content_block_delta"), let current = live {
      let delta = event["delta"]?.object ?? JSONObject()
      let piece: String? =
        switch delta["type"]?.string {
        case "text_delta": delta["text"]?.string
        case "thinking_delta": delta["thinking"]?.string
        default: nil
        }
      guard let piece, !piece.isEmpty else { return [] }
      live = GuiLive(kind: current.kind, text: current.text + piece)
      return [.live(live)]
    }
    return []
  }

  /// Conversation `system` subtypes; hooks, status and init are not.
  private static let conversationSystem: Set<String> = [
    "compact_boundary", "api_error", "local_command", "informational", "away_summary",
  ]

  /// One parsed stdout line.
  public func push(_ message: JSONObject) -> [GuiEvent] {
    switch message["type"]?.string {
    case "stream_event":
      return streamEvent(message)
    case "assistant", "user":
      return parse(message)
    case "system":
      if message["subtype"] == .string("commands_changed"), let commands = message["commands"]?.array {
        return [.commands(ClaudeStream.commandsOf(commands))]
      }
      return Self.conversationSystem.contains(message["subtype"]?.string ?? "") ? parse(message) : []
    case "control_request":
      let request = message["request"]?.object ?? JSONObject()
      guard request["subtype"] == .string("can_use_tool"), let requestId = ClaudeStream.truthy(message["request_id"])
      else { return [] }
      let pending = ClaudePending(
        requestId: requestId, tool: request["tool_name"]?.string ?? "Tool",
        input: request["input"]?.object ?? JSONObject(),
        // Filtered here, so 总是允许 is offered only when it would allow something (PRD §6.6).
        suggestions: ClaudeStream.safeSuggestions(request["permission_suggestions"]))
      waiting[requestId] = pending
      return [
        .prompt(
          ClaudeStream.promptOf(pending, description: request["description"]?.string, cwd: cwd, lang: lang))
      ]
    case "control_cancel_request":
      guard let id = ClaudeStream.truthy(message["request_id"]), waiting[id] != nil else { return [] }
      waiting[id] = nil
      return [.promptDone(id: id)]
    case "result":
      var events: [GuiEvent] = []
      if live != nil {
        live = nil
        events.append(.live(nil))
      }
      for id in waiting.keys { events.append(.promptDone(id: id)) }
      waiting.removeAll()
      events.append(.busy(false, at: nil))
      return events
    default:
      return []
    }
  }
}

/// Claude's workflow runs in a GUI session (PRD F25, §6.20): `system/task_started` (`task_type: local_workflow`) opens
/// one at its Workflow call, `task_progress` brings its `workflow_progress` rows (not on every event: the last full
/// list is kept) and tokens, `task_updated` / `task_notification` its status. The Workflow call's own input names the
/// phases before any agent runs; its result names the run id.
public final class ClaudeWorkflowTracker {
  static let maxRuns = 10
  private let now: () -> Double
  /// Workflow calls seen, by tool_use id: what their scripts declare.
  private var calls = InsertionOrdered<GuiWorkflowCall>()
  private var byTask = InsertionOrdered<WorkflowRun>()

  public init(now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }) { self.now = now }

  public func runs() -> [WorkflowRun] { byTask.orderedValues }

  private func call(_ message: JSONObject) -> Bool {
    let content = message["message"]?.object?["content"]?.array ?? []
    for block in content {
      guard let block = block.object else { continue }
      if message["type"] == .string("assistant"), block["type"] == .string("tool_use"),
        block["name"] == .string("Workflow"), let id = block["id"]?.string
      {
        calls[id] = ClaudeStream.workflowCall(block["input"]?.object ?? JSONObject())
        if calls.count > 50 { calls.removeFirst() }
      }
    }
    // The call's result names the run (`{ status: 'async_launched', taskId, runId }`).
    let result = message["tool_use_result"]?.object
    guard let taskId = ClaudeStream.truthy(result?["taskId"]), var run = byTask[taskId],
      let runId = ClaudeStream.truthy(result?["runId"]), run.runId != runId
    else { return false }
    // The key stays the call's id: the card and the sidebar's fold follow it.
    run.runId = runId
    byTask[taskId] = run
    return true
  }

  /// One stdout message; the runs when something changed, else nil.
  public func push(_ message: JSONObject) -> [WorkflowRun]? {
    let type = message["type"]?.string
    if type == "assistant" || type == "user" { return call(message) ? runs() : nil }
    guard type == "system", let taskId = ClaudeStream.truthy(message["task_id"]) else { return nil }
    let known = byTask[taskId]
    if message["subtype"] == .string("task_started") {
      guard message["task_type"] == .string("local_workflow"), known == nil else { return nil }
      let toolUseId = message["tool_use_id"]?.string
      let declared = toolUseId.flatMap { $0.isEmpty ? nil : calls[$0] }
      let name = message["workflow_name"]?.string ?? declared?.name ?? "workflow"
      if byTask.count >= Self.maxRuns { byTask.removeFirst() }
      byTask[taskId] = WorkflowRun(
        key: toolUseId ?? taskId, toolUseId: toolUseId.flatMap { $0.isEmpty ? nil : $0 }, taskId: taskId, name: name,
        status: .running, phases: declared?.phases ?? [], agents: [], startedAt: now())
      return runs()
    }
    guard var next = known else { return nil }
    var changed = false
    if let rows = message["workflow_progress"]?.array, !rows.isEmpty {
      let declared = next.toolUseId.flatMap { calls[$0]?.phases }
      let (phases, agents) = Workflows.workflowRows(rows, declared: declared ?? [])
      next.phases = phases
      next.agents = agents
      changed = true
    }
    if let tokens = message["usage"]?.object?["total_tokens"]?.number, tokens != next.tokens {
      next.tokens = tokens
      changed = true
    }
    let patch: JSONObject? =
      switch message["subtype"]?.string {
      case "task_updated": message["patch"]?.object
      case "task_notification": message
      default: nil
      }
    if let patch, let raw = patch["status"], raw.string != nil {
      let status = Workflows.workflowStatus(raw)
      if status != next.status {
        next.status = status
        if status != .running && status != .paused, let startedAt = next.startedAt { next.ms = now() - startedAt }
        changed = true
      }
      if status == .failed, let error = ClaudeStream.truthy(patch["error"]) {
        next.error = error
        changed = true
      }
    }
    guard changed else { return nil }
    byTask[taskId] = next
    return runs()
  }
}

/// Claude's background tasks of any kind (a workflow run, and whatever else sends `system/task_started` with a
/// `task_id`): open from `task_started` until a `task_notification` or a `task_updated` with a terminal status. The
/// agent works while one is open, with no turn running (PRD F23: such a session is not released as idle).
public final class ClaudeTaskTracker {
  private var tasks: Set<String> = []

  public init() {}

  public func open() -> Bool { !tasks.isEmpty }

  /// One stdout message; true when the set of open tasks changed.
  public func push(_ message: JSONObject) -> Bool {
    guard message["type"] == .string("system"), let taskId = ClaudeStream.truthy(message["task_id"]) else {
      return false
    }
    switch message["subtype"]?.string {
    case "task_started":
      return tasks.insert(taskId).inserted
    case "task_notification":
      return tasks.remove(taskId) != nil
    case "task_updated":
      guard let raw = message["patch"]?.object?["status"], raw.string != nil else { return false }
      let status = Workflows.workflowStatus(raw)
      return status != .running && status != .paused ? tasks.remove(taskId) != nil : false
    default:
      return false
    }
  }
}
