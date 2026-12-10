// ACP (Agent Client Protocol) `session/update` notifications and `session/request_permission` → GUI events (PRD F23 /
// §6.17), for the agents that speak ACP (Gemini, Qwen, OpenCode, Goose, Kimi, Kiro, Copilot, Cursor, Droid, Cline,
// Auggie, CodeBuddy, Grok, Antigravity; Pi and Amp through adapters). Port of src/main/gui/acp.ts. ACP streams message
// chunks with no "message done" signal: a run of chunks is one block, finished when anything else arrives or the prompt
// returns. Pure: the session host owns the process and the JSON-RPC ids. Replayed against Vectors/acp.json.

/// What a permission request offered, kept until it is answered.
public struct AcpPending: Hashable, Sendable {
  public struct Option: Hashable, Sendable {
    public var optionId: String
    public var kind: String

    public init(optionId: String, kind: String) {
      self.optionId = optionId
      self.kind = kind
    }
  }

  public var options: [Option]

  public init(options: [Option]) { self.options = options }
}

/// What the ACP driver keeps for Wavi's own pickers (Figma 56).
public struct AcpPickerState: Hashable, Sendable {
  /// The levels this agent gets: 询问, 接受编辑 and 完全访问 (Wavi answers its requests), 自动 only where the agent has
  /// its own.
  public var levels: [GuiPermission]
  public var permission: GuiPermission
  /// 计划 when it is a launch argument (AGENT_GUI launchPermission); nil when it is the agent's own plan mode.
  public var launchPlan: Bool?
  /// The agent mode 计划 off returns to.
  public var modeBefore: String?

  public init(levels: [GuiPermission], permission: GuiPermission, launchPlan: Bool? = nil, modeBefore: String? = nil) {
    self.levels = levels
    self.permission = permission
    self.launchPlan = launchPlan
    self.modeBefore = modeBefore
  }
}

public enum Acp {
  /// ACP tool kinds → the names the chat view shows (same words as Claude's tools where they match).
  static func kindName(_ kind: String) -> String? {
    switch kind {
    case "read": "Read"
    case "edit": "Edit"
    case "delete": "Delete"
    case "move": "Move"
    case "search": "Search"
    case "execute": "Bash"
    case "think": "Think"
    case "fetch": "Fetch"
    case "switch_mode": "Mode"
    case "other": "Tool"
    default: nil
    }
  }

  static func toolState(_ status: String) -> ToolState? {
    switch status {
    case "pending", "in_progress": .running
    case "completed": .ok
    case "failed": .error
    default: nil
    }
  }

  /// The chat name for an agent that reports every tool as kind `other` (DeepSeek Harness: `write`, `bash`, …), from
  /// the tool's own name. Any other title stays `Tool`.
  public static func toolNameOfTitle(_ title: String?) -> String? {
    guard let title else { return nil }
    let lower = JSText.trim(title).lowercased()
    switch lower {
    case "bash", "shell", "pwsh": return "Bash"
    case "write", "edit", "str_replace_editor", "apply_patch", "fs_patch": return "Edit"
    case "read", "view": return "Read"
    case "grep", "glob", "ls", "search", "web_search": return "Search"
    case "web_fetch", "fetch": return "Fetch"
    default: return nil
    }
  }

  static func textOfBlock(_ block: OrderedJSON?) -> String {
    guard let b = block?.object, b["type"]?.string == "text" else { return "" }
    return b["text"]?.string ?? ""
  }

  /// The diff blocks of a tool call's content, one per file.
  static func diffsOfContent(_ content: OrderedJSON?, cwd: String) -> [FileDiff] {
    let diffs = (content?.array ?? []).compactMap { c -> JSONObject? in
      guard let d = c.object, d["type"]?.string == "diff" else { return nil }
      return d
    }
    return TranscriptChat.fileDiffs(
      diffs.map { d in
        (
          path: TranscriptChat.rel(d["path"]?.string ?? "", cwd),
          hunks: TranscriptChat.lineDiff(d["oldText"]?.string ?? "", d["newText"]?.string ?? "")
        )
      })
  }

  static func outputOfContent(_ content: OrderedJSON?) -> String? {
    let text = (content?.array ?? []).compactMap(\.object)
      .map { $0["type"]?.string == "content" ? textOfBlock($0["content"]) : "" }
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
    return text.isEmpty ? nil : TranscriptChat.tail(text, ChatLimits.output)
  }

  /// A shell call's command line, from the protocol's `rawInput` (Cursor and Grok titles wrap it in other words).
  static func commandOfRaw(_ raw: OrderedJSON?) -> String? {
    guard let r = raw?.object else { return nil }
    if let command = r["command"]?.array {
      let words = command.compactMap(\.string)
      // `['/bin/zsh', '-lc', 'wavi run …']`: the script is the command; joined, its quoting would be lost.
      if words.count == 3 && isShell(words[0]) && isCommandFlag(words[1]) { return words[2] }
      let joined = words.joined(separator: " ")
      return joined.isEmpty ? nil : joined
    }
    return r["command"]?.string
  }

  /// `/(?:^|\/)(?:ba|z)?sh$/`: sh, bash or zsh, alone or after a slash.
  static func isShell(_ word: String) -> Bool {
    let last = word.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? word
    return last == "sh" || last == "bash" || last == "zsh"
  }

  /// `/^-[a-z]*c$/`.
  static func isCommandFlag(_ word: String) -> Bool {
    let u = Array(word.utf16)
    guard u.count >= 2, u[0] == 0x2D, u[u.count - 1] == 0x63 else { return false }
    return u[1..<(u.count - 1)].allSatisfy { (0x61...0x7A).contains($0) }
  }

  /// A shell call's output when its content carries none (Cursor: `rawOutput.stdout` only, measured 2026-12-07).
  static func outputOfRaw(_ raw: OrderedJSON?) -> String? {
    let text: String
    if let s = raw?.string {
      text = s
    } else if let r = raw?.object {
      text = [r["stdout"]?.string, r["stderr"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: "\n")
    } else {
      text = ""
    }
    return JSText.trim(text).isEmpty ? nil : TranscriptChat.tail(text, ChatLimits.output)
  }

  /// The pictures of a tool call's content (`{ type: 'content', content: { type: 'image', data, mimeType } }`), kept as
  /// files.
  static func imagesOfContent(_ content: OrderedJSON?, keep: KeepImage?) -> [String]? {
    let blocks = (content?.array ?? []).compactMap(\.object).map { c -> OrderedJSON in
      c["type"]?.string == "content" ? (c["content"] ?? .null) : .null
    }
    return TranscriptChat.keptImagesOfContent(.array(blocks), keep: keep)
  }

  /// The file a call names in its `rawInput` when it has no `locations`.
  static func pathOfRaw(_ raw: OrderedJSON?) -> String? {
    guard let r = raw?.object else { return nil }
    return r["file_path"]?.string ?? r["path"]?.string
  }

  // MARK: Permission requests

  static let optionOrder: [GuiPermissionOption.Kind] = [.rejectOnce, .rejectAlways, .allowAlways, .allowOnce]

  static func optionLabel(_ kind: GuiPermissionOption.Kind, _ lang: Lang) -> String {
    switch kind {
    case .rejectOnce: localized("拒绝", lang)
    case .rejectAlways: localized("总是拒绝", lang)
    case .allowAlways: localized("总是允许", lang)
    case .allowOnce: localized("允许", lang)
    }
  }

  /// `known`: the tool row an earlier `tool_call` drew for this request's `toolCallId`. An agent whose request carries
  /// only the id (DeepSeek Harness) gets its tool and detail from it; a request with its own kind or title keeps them.
  public static func permissionPrompt(id: String, params: JSONObject, known: ChatTool? = nil, lang: Lang) -> GuiPrompt {
    let toolCall = params["toolCall"]?.object ?? JSONObject()
    let options = (params["options"]?.array ?? []).compactMap(\.object)
      .compactMap { o -> GuiPermissionOption? in
        guard let raw = o["kind"]?.string, !raw.isEmpty, let optionId = o["optionId"]?.string, !optionId.isEmpty,
          let kind = GuiPermissionOption.Kind(rawValue: raw)
        else { return nil }
        return GuiPermissionOption(id: optionId, label: optionLabel(kind, lang), kind: kind)
      }
      .enumerated()
      .sorted { a, b in
        let x = optionOrder.firstIndex(of: a.element.kind)!
        let y = optionOrder.firstIndex(of: b.element.kind)!
        return x != y ? x < y : a.offset < b.offset
      }
      .map(\.element)
    let kind = toolCall["kind"]?.string
    let title = toolCall["title"]?.string
    if let known, kind?.isEmpty ?? true, title?.isEmpty ?? true {
      return .permission(
        GuiPermissionPrompt(
          id: id, tool: known.name, detail: (known.name == "Bash" ? known.input : nil) ?? known.arg, options: options))
    }
    let tool = kind.flatMap { $0.isEmpty ? nil : (kindName($0) ?? "Tool") } ?? "Tool"
    return .permission(GuiPermissionPrompt(id: id, tool: tool, detail: title ?? "", options: options))
  }

  /// The `session/request_permission` result for an answer.
  public static func answerResult(_ pending: AcpPending, _ answer: GuiAnswer) -> OrderedJSON {
    if case .permission(_, let optionId, _) = answer, pending.options.contains(where: { $0.optionId == optionId }) {
      return .fields([("outcome", .fields([("outcome", .string("selected")), ("optionId", .string(optionId))]))])
    }
    return .fields([("outcome", .fields([("outcome", .string("cancelled"))]))])
  }

  public static func commands(_ raw: OrderedJSON?) -> [GuiCommand] {
    (raw?.array ?? []).compactMap(\.object).compactMap { c in
      guard let name = c["name"]?.string, !name.isEmpty else { return nil }
      let hint = c["input"]?.object?["hint"]?.string
      return GuiCommand(
        name: name, description: c["description"]?.string ?? "",
        argumentHint: hint.flatMap { $0.isEmpty ? nil : $0 }, kind: .command)
    }
  }

  // MARK: Pickers

  /// Option ids that are reasoning effort when the agent does not mark them `thought_level` (as T3 Code reads them).
  static let effortIds: Set<String> = [
    "effort", "reasoning_effort", "reasoningeffort", "reasoning", "thinking", "thought_level",
  ]

  /// A select's values; a grouped list (`{ group, name, options }`) comes flat, its groups' order kept.
  static func selectValues(_ raw: OrderedJSON?) -> [GuiConfigValue] {
    (raw?.array ?? []).compactMap(\.object).flatMap { v -> [GuiConfigValue] in
      if v["options"]?.array != nil { return selectValues(v["options"]) }
      guard let value = v["value"]?.string ?? v["id"]?.string, !value.isEmpty else { return [] }
      return [GuiConfigValue(value: value, label: v["name"]?.string ?? v["label"]?.string ?? value)]
    }
  }

  /// `configOptions` from `session/new` (or `config_option_update`) → pickers; falls back to the older modes / models.
  public static func config(_ session: JSONObject, lang: Lang) -> [GuiConfigOption] {
    let options = (session["configOptions"]?.array ?? []).compactMap(\.object)
    if !options.isEmpty {
      return options.compactMap { o in
        guard let id = o["id"]?.string, !id.isEmpty, o["type"]?.string == "select" else { return nil }
        let effort = o["category"]?.string == "thought_level" || effortIds.contains(id.lowercased())
        let category: GuiConfigOption.Category =
          if effort {
            .thoughtLevel
          } else {
            switch o["category"]?.string {
            case "model": .model
            case "mode": .mode
            default: .other
            }
          }
        let values = selectValues(o["options"]).map { v in
          effort ? GuiConfigValue(value: v.value, label: GuiChat.effortLabel(v.value, own: v.label, lang: lang)) : v
        }
        return GuiConfigOption(
          id: id, category: category, label: o["name"]?.string ?? id,
          current: o["currentValue"]?.string ?? values.first?.value ?? "", values: values)
      }
    }
    var config: [GuiConfigOption] = []
    if let models = session["models"]?.object {
      let values = (models["availableModels"]?.array ?? []).compactMap(\.object).compactMap { m -> GuiConfigValue? in
        guard let value = m["modelId"]?.string, !value.isEmpty else { return nil }
        return GuiConfigValue(value: value, label: m["name"]?.string ?? value)
      }
      config.append(
        GuiConfigOption(
          id: "model", category: .model, label: localized("模型", lang),
          current: models["currentModelId"]?.string ?? values.first?.value ?? "", values: values))
    }
    if let modes = session["modes"]?.object {
      let values = (modes["availableModes"]?.array ?? []).compactMap(\.object).compactMap { m -> GuiConfigValue? in
        guard let value = m["id"]?.string, !value.isEmpty else { return nil }
        return GuiConfigValue(value: value, label: m["name"]?.string ?? value)
      }
      config.append(
        GuiConfigOption(
          id: "mode", category: .mode, label: localized("模式", lang),
          current: modes["currentModeId"]?.string ?? values.first?.value ?? "", values: values))
    }
    return config
  }

  /// An agent mode that is planning (`plan`, `architect`, or a namespaced one ending so): it becomes the 计划 switch.
  /// `/(^|[#/:.])(plan|architect)$/i`.
  static func isPlanMode(_ value: String) -> Bool {
    let u = Array(value.asciiLowercased.utf16)
    for word in ["plan", "architect"] {
      let w = Array(word.utf16)
      guard u.count >= w.count, Array(u[(u.count - w.count)...]) == w else { continue }
      if u.count == w.count { return true }
      if [0x23, 0x2F, 0x3A, 0x2E].contains(u[u.count - w.count - 1]) { return true }
    }
    return false
  }

  public static func planValue(_ mode: GuiConfigOption?) -> String? {
    mode?.values.first { isPlanMode($0.value) }?.value
  }

  /// The pickers as shown (Figma 56): the agent's own, its plan mode taken out of its mode list into 计划 (a mode list
  /// with one entry left is not shown), then 权限 and 计划.
  public static func pickers(_ agent: [GuiConfigOption], _ state: AcpPickerState, lang: Lang) -> [GuiConfigOption] {
    let modeIndex = agent.firstIndex { $0.category == .mode }
    let mode = modeIndex.map { agent[$0] }
    let plan = planValue(mode)
    var shown: [GuiConfigOption] = agent.enumerated().flatMap { i, o -> [GuiConfigOption] in
      guard i == modeIndex, let plan else { return [o] }
      let rest = o.values.filter { $0.value != plan }
      if rest.count < 2 { return [] }
      let before =
        if let modeBefore = state.modeBefore, !modeBefore.isEmpty, rest.contains(where: { $0.value == modeBefore }) {
          modeBefore
        } else {
          rest[0].value
        }
      var out = o
      out.current = o.current == plan ? before : o.current
      out.values = rest
      return [out]
    }
    shown.append(GuiChat.permissionOption(state.levels, state.permission, lang: lang))
    let on = state.launchPlan ?? (plan != nil ? mode!.current == plan : nil)
    if let on { shown.append(GuiChat.planOption(on, lang: lang)) }
    return shown
  }

  /// ACP tool kinds that change files: 接受编辑 lets them through without asking.
  static let editKinds: Set<String> = ["edit", "delete", "move"]

  /// Figma 56: under 接受编辑, Wavi answers a request to change files itself, and under 完全访问 every request (PRD
  /// v1.205, as Orca's Full access does) — the option to allow it once (or always, when the agent offers no once). Nil:
  /// the user is asked. (An empty option id comes back as it is; the driver asks the user then, as the TS does.)
  public static func autoAllow(_ params: JSONObject, _ permission: GuiPermission) -> String? {
    guard permission == .acceptEdits || permission == .fullAccess else { return nil }
    let kind = params["toolCall"]?.object?["kind"]?.string
    if permission == .acceptEdits {
      guard let kind, !kind.isEmpty, editKinds.contains(kind) else { return nil }
    }
    let options = (params["options"]?.array ?? []).compactMap(\.object)
    let pick =
      options.first { $0["kind"]?.string == "allow_once" } ?? options.first { $0["kind"]?.string == "allow_always" }
    return pick?["optionId"]?.string
  }

  /// The request that applies a picker change: `session/set_config_option` when the agent sent configOptions.
  public static func configRequest(sessionId: String, option: GuiConfigOption, value: String, viaConfigOptions: Bool)
    -> (method: String, params: OrderedJSON)
  {
    if viaConfigOptions {
      return (
        "session/set_config_option",
        .fields([("sessionId", .string(sessionId)), ("configId", .string(option.id)), ("value", .string(value))])
      )
    }
    if option.category == .mode {
      return ("session/set_mode", .fields([("sessionId", .string(sessionId)), ("modeId", .string(value))]))
    }
    return ("session/set_model", .fields([("sessionId", .string(sessionId)), ("modelId", .string(value))]))
  }
}

// MARK: - Normalizer

/// `createAcpNormalizer`: one session's ACP updates → GUI events. `now`: epoch ms; `keep`: keeps the pictures a message
/// carries inline as files.
public final class AcpNormalizer {
  private let cwd: String
  private let now: () -> Double
  private let keep: KeepImage?
  private let lang: Lang

  private var items: [ChatItem] = []
  private var indexOf: [String: Int] = [:]
  private var tools: [String: ChatTool] = [:]
  /// By request id, in the order the requests came (a Map in the TS).
  private var waiting: [(id: String, pending: AcpPending)] = []
  private var seq = 0
  private var live: GuiLive?
  /// The pictures the streamed message carries (`agent_message_chunk` of type image), kept as files.
  private var liveImages: [String] = []
  /// The plan row of this turn: updates rewrite it; a message from the user starts the next one.
  private var planId: String?
  /// The replayed user message still being received: its chunks arrive back to back.
  private var replayed: (key: String, item: ChatUser)?

  public init(cwd: String, now: @escaping () -> Double, keep: KeepImage? = nil, lang: Lang) {
    self.cwd = cwd
    self.now = now
    self.keep = keep
    self.lang = lang
  }

  private func nextSeq() -> Int {
    defer { seq += 1 }
    return seq
  }

  private func put(_ key: String, _ item: ChatItem) -> GuiEvent {
    let index: Int
    if let known = indexOf[key] {
      index = known
      items[index] = item
    } else {
      index = items.count
      indexOf[key] = index
      items.append(item)
    }
    return .items([GuiItemChange(index: index, item: item)])
  }

  /// The streamed block becomes a finished item.
  private func flush() -> [GuiEvent] {
    guard let done = live else { return [] }
    live = nil
    let id = "\(done.kind == .text ? "t" : "k")\(nextSeq())"
    let text = JSText.trim(done.text)
    let images = done.kind == .text && !liveImages.isEmpty ? Array(liveImages.prefix(ChatLimits.images)) : nil
    liveImages = []
    var events: [GuiEvent] = [.live(nil)]
    if !text.isEmpty || images != nil {
      let item: ChatItem =
        done.kind == .text
        ? .text(ChatText(id: id, at: now(), text: TranscriptChat.clip(text, ChatLimits.text), images: images))
        : .thinking(ChatThinking(id: id, at: now(), text: TranscriptChat.clip(text, ChatLimits.thinking)))
      events.append(put(id, item))
    }
    return events
  }

  private func tool(_ update: JSONObject) -> [GuiEvent] {
    guard let id = update["toolCallId"]?.string, !id.isEmpty else { return [] }
    let before = tools[id]
    let kind = update["kind"]?.string
    let title = update["title"]?.string
    let locations = (update["locations"]?.array ?? []).compactMap(\.object)
    let path = locations.first?["path"]?.string ?? Acp.pathOfRaw(update["rawInput"])
    let status = update["status"]?.string
    let hasContent = update["content"] != nil
    let files =
      hasContent
      ? Acp.diffsOfContent(update["content"], cwd: cwd) : (before?.files ?? (before?.diff.map { [$0] } ?? []))
    let diff = files.first
    let explicit = kind.flatMap { $0.isEmpty || $0 == "other" ? nil : (Acp.kindName($0) ?? "Tool") }
    let name = explicit ?? Acp.toolNameOfTitle(title) ?? before?.name ?? "Tool"
    // A shell call keeps its command line and output: the chat reads `wavi run` and its answer from them (Figma 68′).
    let shell = name == "Bash"
    let output =
      (hasContent ? Acp.outputOfContent(update["content"]) : before?.output)
      ?? (shell ? Acp.outputOfRaw(update["rawOutput"]) : nil)
    let command = shell ? (Acp.commandOfRaw(update["rawInput"]) ?? before?.input) : nil
    let images = hasContent ? Acp.imagesOfContent(update["content"], keep: keep) : before?.images
    let shown = path.flatMap { $0.isEmpty ? nil : TranscriptChat.rel($0, cwd) } ?? title ?? before?.arg ?? ""
    let state: ToolState =
      if let status, !status.isEmpty { Acp.toolState(status) ?? .running } else { before?.state ?? .running }
    let item = ChatTool(
      id: id, at: before?.at ?? now(), name: name,
      arg: TranscriptChat.clip(JSText.string(JSText.collapseWhitespace(shown.utf16)), ChatLimits.arg), state: state,
      output: output.flatMap { $0.isEmpty ? nil : $0 },
      input: command.flatMap { $0.isEmpty ? nil : TranscriptChat.clip($0, ChatLimits.input) }, diff: diff,
      files: files.count > 1 ? files : nil, images: images)
    tools[id] = item
    return flush() + [put(id, .tool(item))]
  }

  public func update(_ update: JSONObject) -> [GuiEvent] {
    let type = update["sessionUpdate"]?.string
    if type != "user_message_chunk" { replayed = nil }
    switch type {
    case "agent_message_chunk", "agent_thought_chunk":
      let kind: GuiLive.Kind = type == "agent_message_chunk" ? .text : .thinking
      let piece = Acp.textOfBlock(update["content"])
      var events: [GuiEvent] = []
      if let live, live.kind != kind { events = flush() }
      let next = GuiLive(kind: kind, text: (live?.text ?? "") + piece)
      live = next
      // A picture chunk (`{ type: 'image', data, mimeType }`): kept as a file, drawn under the message's words.
      if kind == .text,
        let picture = TranscriptChat.keptImagesOfContent(.array([update["content"] ?? .null]), keep: keep)
      {
        liveImages += picture
      }
      return next.text.isEmpty ? events : events + [.live(next)]
    case "user_message_chunk":
      // Replayed history (session/load); a live session shows the user's message from `sent`.
      planId = nil
      let piece = Acp.textOfBlock(update["content"])
      // A picture chunk (`{type: 'image', data, mimeType}`): counted, and kept as a file to draw (Figma 71A).
      let block = update["content"]?.object.flatMap { $0["type"]?.string == "image" ? $0 : nil }
      let image = block.flatMap { b -> InlineImage? in
        guard let data = b["data"]?.string, let mimeType = b["mimeType"]?.string else { return nil }
        return InlineImage(mediaType: mimeType, data: data)
      }
      let kept = image.map { TranscriptChat.keptImages([$0], keep: keep) ?? [] } ?? []
      let base = replayed?.item ?? ChatUser(id: "u\(seq)", at: now(), text: "", images: 0)
      let files = (base.attachments ?? []) + kept
      var item = base
      item.text = TranscriptChat.clip(base.text + piece, ChatLimits.text)
      item.images = base.images + (block != nil ? 1 : 0)
      if !files.isEmpty { item.attachments = files }
      if let current = replayed {
        replayed = (current.key, item)
        return [put(current.key, .user(item))]
      }
      let key = "u\(nextSeq())"
      replayed = (key, item)
      return flush() + [put(key, .user(item))]
    case "tool_call", "tool_call_update":
      return tool(update)
    case "plan":
      // A task row (the list above the composer shows the latest), rewritten by each update within a turn.
      let todos = TranscriptChat.todosOf(update["entries"])
      let id = planId ?? "plan\(nextSeq())"
      planId = id
      let flushed = flush()
      return flushed + [
        put(
          id,
          .tool(
            ChatTool(
              id: id, at: now(), name: "Plan", arg: TranscriptChat.todosArg(todos, lang: lang), state: .ok,
              todos: todos)))
      ]
    case "available_commands_update":
      return [.commands(Acp.commands(update["availableCommands"]))]
    default:
      return []
    }
  }

  /// `session/prompt` returned: the turn is over. `failure`: why it failed (an error, a refusal), shown as a line.
  public func promptDone(_ stopReason: String?, failure: String? = nil) -> [GuiEvent] {
    replayed = nil
    var events = flush()
    if stopReason == "cancelled" {
      let id = "s\(nextSeq())"
      events.append(put(id, .system(ChatSystem(id: id, at: now(), text: localized("已中断", lang)))))
    } else if let failure, !failure.isEmpty {
      let id = "s\(nextSeq())"
      events.append(put(id, .system(ChatSystem(id: id, at: now(), text: TranscriptChat.clip(failure, 300)))))
    }
    for entry in waiting { events.append(.promptDone(id: entry.id)) }
    waiting = []
    events.append(.busy(false, at: nil))
    return events
  }

  /// The user's own message, shown at once (ACP does not echo it back). `attachments`: the files of the pictures it
  /// carries inline (Figma 71A).
  public func sent(_ id: String, text: String, images: Int, attachments: [String]? = nil) -> [GuiEvent] {
    planId = nil
    replayed = nil
    let files = attachments.flatMap { $0.isEmpty ? nil : $0 }
    let flushed = flush()
    let item = ChatUser(
      id: id, at: now(), text: TranscriptChat.clip(text, ChatLimits.text), images: images, attachments: files)
    return flushed + [put(id, .user(item)), .busy(true, at: nil)]
  }

  public func request(_ id: String, params: JSONObject) -> [GuiEvent] {
    let toolCall = params["toolCall"]?.object
    let known = toolCall.flatMap { tools[$0["toolCallId"]?.string ?? ""] }
    let prompt = Acp.permissionPrompt(id: id, params: params, known: known, lang: lang)
    let options = (params["options"]?.array ?? []).compactMap(\.object).map {
      AcpPending.Option(optionId: $0["optionId"]?.string ?? "", kind: $0["kind"]?.string ?? "")
    }
    if let index = waiting.firstIndex(where: { $0.id == id }) {
      waiting[index].pending = AcpPending(options: options)
    } else {
      waiting.append((id, AcpPending(options: options)))
    }
    return flush() + (toolCall.map(tool) ?? []) + [.prompt(prompt)]
  }

  /// A permission request Wavi answered itself (接受编辑, `Acp.autoAllow`): its tool row, no prompt.
  public func allowed(_ params: JSONObject) -> [GuiEvent] {
    flush() + (params["toolCall"]?.object.map(tool) ?? [])
  }

  public func pending(_ id: String) -> AcpPending? {
    waiting.first { $0.id == id }?.pending
  }

  public func settle(_ id: String) -> [GuiEvent] {
    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return [] }
    waiting.remove(at: index)
    return [.promptDone(id: id)]
  }
}
