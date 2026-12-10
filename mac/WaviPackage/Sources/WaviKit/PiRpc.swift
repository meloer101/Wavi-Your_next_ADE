// Pi's rpc mode (`pi --mode rpc`, pi-mono modes/rpc @ ccbb224, measured on 0.84.1) → GUI events (PRD F23 v1.160): the
// port of src/main/gui/pi-rpc.ts. As Paseo (`27872a8`, providers/pi) and T3 Code (`6417151`, provider-pi) read it:
// `message_update` deltas stream a block, `tool_execution_*` are a tool row, `agent_end` ends the turn,
// `extension_ui_request` is something Pi waits on — Wavi's permission extension (resources/hooks/wavi-pi-gui.js) asks
// through `confirm` for every call that is not read-only, and other extensions' dialogs become questions. Also the
// pickers (models, the model's thinking levels, Wavi's 权限) and a conversation read back from Pi's session file. Pure:
// PiDriver.swift owns the protocol, the host the process. Replayed against Vectors/pi-rpc.json.
import Foundation

/// A tool call Wavi's extension asks about.
public struct PiCall: Hashable, Sendable {
  public var tool: String
  /// The call's arguments (nil: the confirm carried none).
  public var input: OrderedJSON?

  public init(tool: String, input: OrderedJSON?) {
    self.tool = tool
    self.input = input
  }
}

/// The picks a Pi session runs with.
public struct PiPicks: Hashable, Sendable {
  public var model: String?
  public var effort: String?
  public var permission: GuiPermission

  public init(model: String? = nil, effort: String? = nil, permission: GuiPermission) {
    self.model = model
    self.effort = effort
    self.permission = permission
  }
}

/// What a shown prompt asks (to answer it).
public struct PiPending: Hashable, Sendable {
  public var id: String
  public var method: String
  /// Wavi's own confirm: the call it is about.
  public var call: PiCall?
  /// The question asked (answers come back under it).
  public var question: String?
  /// A select's options as the extension gave them (the card shows them clipped).
  public var options: [String]?

  public init(id: String, method: String, call: PiCall? = nil, question: String? = nil, options: [String]? = nil) {
    self.id = id
    self.method = method
    self.call = call
    self.question = question
    self.options = options
  }
}

public enum PiRpc {
  /// Pi's built-in tools in Claude's words, as resources/hooks/wavi-pi.js reports them; anything else keeps its name.
  public static func toolName(_ name: String) -> String {
    switch name {
    case "bash": "Bash"
    case "read": "Read"
    case "edit": "Edit"
    case "write": "Write"
    case "grep": "Grep"
    case "find": "Glob"
    case "ls": "LS"
    default: name
    }
  }

  /// Tools that change files: 接受编辑 lets them through without asking (T3 Code's PI_FILE_CHANGE_TOOLS).
  public static let fileChangeTools: Set<String> = ["edit", "write"]

  /// Figma 56: Pi can neither judge a step itself nor plan, so no 自动 (T3 Code leaves it out too); 完全访问 lets every
  /// call through without asking (PRD v1.205). `PI_LEVELS`.
  public static let levels: [GuiPermission] = GuiAgents.guiPermissionLevels(.pi)

  // MARK: Pickers

  /// A model as `--model` takes it.
  public static func modelValue(_ model: OrderedJSON?) -> String? {
    guard let m = model?.object, let provider = m["provider"]?.string, !provider.isEmpty, let id = m["id"]?.string,
      !id.isEmpty
    else { return nil }
    return "\(provider)/\(id)"
  }

  static let allThinkingLevels = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]

  /// The thinking levels a model takes (T3 Code thinkingCapabilities.ts): none without `reasoning`; a level mapped to
  /// null is unsupported, and xhigh / max only when the model maps them.
  public static func thinkingLevels(_ model: OrderedJSON?) -> [String] {
    guard let m = model?.object, m["reasoning"] == .bool(true) else { return [] }
    let map = m["thinkingLevelMap"]?.object ?? JSONObject()
    return allThinkingLevels.filter { level in
      let mapped = map[level]
      if mapped == .null { return false }
      if level == "xhigh" || level == "max" { return mapped != nil }
      return true
    }
  }

  /// The pickers: 模型, 推理强度 (`off` is 关), 权限. `levels`: what Pi says the running model takes
  /// (`get_available_thinking_levels`); otherwise the chosen model's own (`thinkingLevels`).
  public static func config(_ models: [OrderedJSON], _ picks: PiPicks, levels: [String]? = nil, lang: Lang)
    -> [GuiConfigOption]
  {
    let list = models.filter { $0.object != nil }
    let values = list.compactMap { m -> GuiConfigValue? in
      guard let value = modelValue(m) else { return nil }
      let label = m["name"]?.string ?? m["id"]?.string ?? value
      return GuiConfigValue(value: value, label: TranscriptChat.clip(label, 80))
    }
    var config: [GuiConfigOption] = []
    let model: String? =
      if let chosen = picks.model, !chosen.isEmpty, values.contains(where: { $0.value == chosen }) {
        chosen
      } else {
        values.first?.value
      }
    if let model {
      config.append(
        GuiConfigOption(
          id: "model", category: .model, label: localized("模型", lang), current: model, values: values))
    }
    let offered = levels ?? thinkingLevels(list.first { modelValue($0) == model })
    if let first = offered.first {
      let current: String =
        if let effort = picks.effort, !effort.isEmpty, offered.contains(effort) {
          effort
        } else if offered.contains("high") {
          "high"
        } else {
          first
        }
      config.append(
        GuiConfigOption(
          id: "effort", category: .thoughtLevel, label: localized("推理强度", lang), current: current,
          values: offered.map {
            GuiConfigValue(
              value: $0, label: GuiChat.effortLabel($0, own: $0 == "off" ? localized("关", lang) : nil, lang: lang))
          }))
    }
    config.append(GuiChat.permissionOption(Self.levels, picks.permission, lang: lang))
    return config
  }

  /// `get_commands` → the `/` menu; skills (`skill:<name>`) under Skills.
  public static func commands(_ raw: OrderedJSON?) -> [GuiCommand] {
    (raw?.array ?? []).compactMap { entry in
      guard let c = entry.object, let name = c["name"]?.string, !name.isEmpty else { return nil }
      let hint = c["input"]?.object?["hint"]?.string
      return GuiCommand(
        name: name, description: TranscriptChat.clip(c["description"]?.string ?? "", 300),
        argumentHint: hint.flatMap { $0.isEmpty ? nil : $0 },
        kind: c["source"]?.string == "skill" ? .skill : .command)
    }
  }

  // MARK: Tool rows

  /// What a tool is about to change (edit's `edits`, write's `content`), from its arguments.
  static func diffOfArgs(_ tool: String, _ args: OrderedJSON?, cwd: String) -> FileDiff? {
    let a = args?.object ?? JSONObject()
    guard let path = a["path"]?.string, !path.isEmpty else { return nil }
    if tool == "write", let content = a["content"]?.string {
      return TranscriptChat.fileDiffs([(TranscriptChat.rel(path, cwd), [TranscriptChat.addedFile(content)])]).first
    }
    if tool == "edit", let edits = a["edits"]?.array {
      let hunks = edits.compactMap(\.object).flatMap {
        TranscriptChat.lineDiff($0["oldText"]?.string ?? "", $0["newText"]?.string ?? "")
      }
      return TranscriptChat.fileDiffs([(TranscriptChat.rel(path, cwd), hunks)]).first
    }
    return nil
  }

  /// A finished edit's diff: Pi's own unified patch (`details.patch`, with the file's line numbers).
  static func diffOfResult(_ tool: String, _ args: OrderedJSON?, _ result: OrderedJSON?, cwd: String) -> FileDiff? {
    let patch = result?.object?["details"]?.object?["patch"]?.string
    let path = args?.object?["path"]?.string
    if tool == "edit", let patch, !patch.isEmpty, let path, !path.isEmpty {
      return TranscriptChat.fileDiffs([
        (TranscriptChat.rel(path, cwd), TranscriptChat.hunksOfUnifiedDiff(patch))
      ]).first
    }
    return diffOfArgs(tool, args, cwd: cwd)
  }

  static func toolItem(_ id: String, at: Double, tool: String, args: OrderedJSON?, cwd: String, lang: Lang)
    -> ChatTool
  {
    let name = toolName(tool)
    let command = tool == "bash" ? args?.object?["command"]?.string : nil
    return ChatTool(
      id: id, at: at, name: name, arg: TranscriptChat.toolArg(name, args, cwd: cwd, lang: lang), state: .running,
      input: command.flatMap { $0.isEmpty ? nil : TranscriptChat.clip($0, ChatLimits.input) },
      diff: diffOfArgs(tool, args, cwd: cwd))
  }

  static func withResult(
    _ item: ChatTool, tool: String, args: OrderedJSON?, result: OrderedJSON?, isError: Bool, cwd: String,
    keep: KeepImage?
  ) -> ChatTool {
    let content = result?.object != nil ? result?["content"] : result
    let output = JSText.trim(TranscriptChat.textOfContent(content))
    let diff = isError ? item.diff : diffOfResult(tool, args, result, cwd: cwd)
    // A result's pictures are `{ type: 'image', data, mimeType }` blocks (pi-ai ImageContent; the read tool returns one).
    let images = TranscriptChat.keptImagesOfContent(result?.object != nil ? result?["content"] : nil, keep: keep)
    var out = item
    out.state = isError ? .error : .ok
    if !output.isEmpty { out.output = TranscriptChat.tail(output, ChatLimits.output) }
    if let diff { out.diff = diff }
    if let images { out.images = images }
    return out
  }

  static func userItem(_ id: String, at: Double, content: OrderedJSON?, keep: KeepImage?) -> ChatItem {
    let blocks = (content?.array ?? []).compactMap(\.object).filter { $0["type"]?.string == "image" }
    let inline = blocks.compactMap { b -> InlineImage? in
      guard let mediaType = b["mimeType"]?.string, let data = b["data"]?.string else { return nil }
      return InlineImage(mediaType: mediaType, data: data)
    }
    return .user(
      ChatUser(
        id: id, at: at, text: TranscriptChat.clip(TranscriptChat.textOfContent(content), ChatLimits.text),
        images: blocks.count, attachments: TranscriptChat.keptImages(inline, keep: keep)))
  }

  // MARK: What Pi waits on

  /// A tool call Wavi's extension asks about (the confirm's JSON message), or nil for another extension's dialog.
  public static func waviConfirm(_ request: JSONObject) -> PiCall? {
    guard request["method"]?.string == "confirm",
      let body = OrderedJSON.parse(request["message"]?.string ?? "")?.object, body["wavi"] == .number(1),
      let tool = body["tool"]?.string
    else { return nil }
    return PiCall(tool: tool, input: body["input"])
  }

  /// Methods that wait for an `extension_ui_response` (rpc-mode.ts); notify / setStatus / setWidget / setTitle do not.
  static let dialogs: Set<String> = ["confirm", "select", "input", "editor"]
  static let optionMax = 300

  static func permissionOptions(_ lang: Lang) -> [GuiPermissionOption] {
    [
      GuiPermissionOption(id: "reject", label: localized("拒绝", lang), kind: .rejectOnce),
      GuiPermissionOption(id: "always", label: localized("总是允许", lang), kind: .allowAlways),
      GuiPermissionOption(id: "allow", label: localized("允许", lang), kind: .allowOnce),
    ]
  }

  /// The same call again (T3 Code's sessionApprovals key): 总是允许 lets it through for the rest of the session.
  public static func callKey(_ tool: String, _ input: OrderedJSON?) -> String {
    "\(tool)\u{0}\((input ?? .null).stringify())"
  }

  /// The `extension_ui_response` fields for an answer (nil: not an answer to this request).
  public static func answerResponse(_ pending: PiPending, _ answer: GuiAnswer) -> JSONObject? {
    if pending.call != nil {
      guard case .permission(_, let optionId, _) = answer else { return nil }
      return JSONObject([("confirmed", .bool(optionId == "allow" || optionId == "always"))])
    }
    guard case .question(_, let answers) = answer else { return nil }
    guard let question = pending.question, let value = answers[question] else {
      return JSONObject([("cancelled", .bool(true))])
    }
    if pending.method == "confirm" {
      return JSONObject([("confirmed", .bool(value == localized("是", .zh) || value == localized("是", .en)))])
    }
    // The option whose clipped label was picked, as the extension wrote it; free text as typed.
    let picked = pending.options?.first { TranscriptChat.clip($0, optionMax) == value } ?? value
    return JSONObject([("value", .string(picked))])
  }

  // MARK: A conversation read back

  /// Pi's session file (`~/.pi/agent/sessions/--<cwd>--/<time>_<id>.jsonl`, version 3) → the messages of its active
  /// branch: the entries from the last one up its `parentId`s (Paseo transcript.ts `readPiTranscript`; version 1 files
  /// are a flat list). Rows that do not parse are skipped; a file read from the middle (its newest part, without the
  /// header) is a tree whose walk stops where the read began.
  public static func branchMessages(_ lines: [String]) -> [JSONObject] {
    var rows = lines.compactMap { line -> JSONObject? in
      guard !JSText.trim(line).isEmpty else { return nil }
      return OrderedJSON.parse(line)?.object
    }
    let header = rows.first?["type"]?.string == "session" ? rows.removeFirst() : nil
    var branch = rows
    if header?["version"] != .number(1) {
      var byId: [String: JSONObject] = [:]
      for r in rows { if let id = r["id"]?.string { byId[id] = r } }
      branch = []
      var seen = Set<String>()
      var entry = rows.last
      while let e = entry, let id = e["id"]?.string, !seen.contains(id) {
        seen.insert(id)
        branch.append(e)
        entry = e["parentId"]?.string.flatMap { byId[$0] }
      }
      branch.reverse()
    }
    return branch.compactMap { e in
      if e["type"]?.string == "message" { return e["message"]?.object }
      if e["type"]?.string == "custom_message" {
        var custom = e
        custom["role"] = .string("custom")
        return custom
      }
      return nil
    }
  }

  /// Finished messages → chat items (a tool call's row takes the result that follows it).
  public static func historyItems(_ messages: [JSONObject], cwd: String, keep: KeepImage? = nil, lang: Lang)
    -> [ChatItem]
  {
    var items: [ChatItem] = []
    var calls: [String: (index: Int, tool: String, args: OrderedJSON?)] = [:]
    var seq = 0
    func next(_ prefix: String) -> String {
      defer { seq += 1 }
      return "\(prefix)\(seq)"
    }
    for m in messages {
      let at = m["timestamp"]?.number ?? 0
      switch m["role"]?.string {
      case "user":
        items.append(userItem(next("u"), at: at, content: m["content"], keep: keep))
      case "assistant":
        for block in (m["content"]?.array ?? []).compactMap(\.object) {
          let type = block["type"]?.string
          if type == "thinking", let thinking = block["thinking"]?.string, !JSText.trim(thinking).isEmpty {
            items.append(
              .thinking(
                ChatThinking(
                  id: next("k"), at: at, text: TranscriptChat.clip(JSText.trim(thinking), ChatLimits.thinking))))
          } else if type == "text", let text = block["text"]?.string, !JSText.trim(text).isEmpty {
            items.append(
              .text(ChatText(id: next("t"), at: at, text: TranscriptChat.clip(JSText.trim(text), ChatLimits.text))))
          } else if type == "toolCall", let id = block["id"]?.string, !id.isEmpty, let name = block["name"]?.string,
            !name.isEmpty
          {
            calls[id] = (items.count, name, block["arguments"])
            var item = toolItem(id, at: at, tool: name, args: block["arguments"], cwd: cwd, lang: lang)
            item.state = .ok
            items.append(.tool(item))
          }
        }
        if m["stopReason"]?.string == "aborted" {
          items.append(.system(ChatSystem(id: next("s"), at: at, text: localized("已中断", lang))))
        } else if m["stopReason"]?.string == "error" {
          let text = TranscriptChat.clip(m["errorMessage"]?.string ?? localized("Pi 出错了", lang), 300)
          items.append(.system(ChatSystem(id: next("s"), at: at, text: text)))
        }
      case "toolResult":
        if let call = calls[m["toolCallId"]?.string ?? ""], case .tool(let item) = items[call.index] {
          items[call.index] = .tool(
            withResult(
              item, tool: call.tool, args: call.args, result: .object(m), isError: m["isError"] == .bool(true),
              cwd: cwd, keep: keep))
        }
      case "bashExecution":
        guard let command = m["command"]?.string, !command.isEmpty else { continue }
        let output = m["output"]?.string.map(JSText.trim)
        let exitCode = m["exitCode"]?.number
        items.append(
          .tool(
            ChatTool(
              id: next("b"), at: at, name: "Bash",
              arg: TranscriptChat.toolArg("Bash", .fields([("command", .string(command))]), lang: lang),
              state: exitCode.map { $0 != 0 } == true ? .error : .ok,
              output: output.flatMap { $0.isEmpty ? nil : TranscriptChat.tail($0, ChatLimits.output) },
              input: TranscriptChat.clip(command, ChatLimits.input), exit: exitCode.map(TranscriptChat.jsInt))))
      case "custom":
        let text = JSText.trim(TranscriptChat.textOfContent(m["content"]))
        if m["display"] != .bool(false), !text.isEmpty {
          items.append(.system(ChatSystem(id: next("s"), at: at, text: TranscriptChat.clip(text, 300))))
        }
      default:
        continue
      }
    }
    return items
  }
}

// MARK: - The stream

/// Pi's rpc events → GUI events, one session's worth (`createPiNormalizer`).
public final class PiNormalizer {
  private let cwd: String
  private let now: () -> Double
  private let keep: KeepImage?
  private let lang: Lang
  private var items: [ChatItem] = []
  private var indexOf: [String: Int] = [:]
  private var tools: [String: (item: ChatTool, tool: String, args: OrderedJSON?)] = [:]
  /// Shown prompts, in the order they were asked (a JavaScript Map's order).
  private var waitingOrder: [String] = []
  private var waiting: [String: PiPending] = [:]
  private var seq = 0
  private var live: (kind: GuiLive.Kind, text: String, since: Double)?

  /// `now`: epoch ms (the items' `at`); `keep` keeps the pictures a message carries inline as files.
  public init(
    cwd: String, now: @escaping () -> Double = { (Date().timeIntervalSince1970 * 1000).rounded(.down) },
    keep: KeepImage? = nil, lang: Lang
  ) {
    self.cwd = cwd
    self.now = now
    self.keep = keep
    self.lang = lang
  }

  private func nextId(_ prefix: String) -> String {
    defer { seq += 1 }
    return "\(prefix)\(seq)"
  }

  private func put(_ key: String, _ item: ChatItem) -> GuiEvent {
    let index = indexOf[key] ?? items.count
    indexOf[key] = index
    if index == items.count { items.append(item) } else { items[index] = item }
    return .items([GuiItemChange(index: index, item: item)])
  }

  private func system(_ text: String) -> GuiEvent {
    let id = nextId("s")
    return put(id, .system(ChatSystem(id: id, at: now(), text: TranscriptChat.clip(text, 300))))
  }

  /// The streamed block becomes a finished item (`final`: the text Pi says it ended with).
  private func flush(_ final: String? = nil) -> [GuiEvent] {
    guard let done = live else { return [] }
    live = nil
    let text = JSText.trim(final ?? done.text)
    let id = nextId(done.kind == .text ? "t" : "k")
    var events: [GuiEvent] = [.live(nil)]
    if !text.isEmpty {
      let item: ChatItem
      if done.kind == .text {
        item = .text(ChatText(id: id, at: now(), text: TranscriptChat.clip(text, ChatLimits.text)))
      } else {
        let at = now()
        item = .thinking(
          ChatThinking(id: id, at: at, text: TranscriptChat.clip(text, ChatLimits.thinking), ms: now() - done.since))
      }
      events.append(put(id, item))
    }
    return events
  }

  private func update(_ e: JSONObject) -> [GuiEvent] {
    let type = e["type"]?.string ?? ""
    switch type {
    case "text_start", "thinking_start":
      let events = flush()
      live = (type == "text_start" ? .text : .thinking, "", now())
      return events
    case "text_delta", "thinking_delta":
      let kind: GuiLive.Kind = type == "text_delta" ? .text : .thinking
      var events: [GuiEvent] = []
      if let current = live, current.kind != kind { events = flush() }
      let same = live?.kind == kind
      let text = (same ? live!.text : "") + (e["delta"]?.string ?? "")
      let since = same ? live!.since : now()
      live = (kind, text, since)
      return events + [.live(GuiLive(kind: kind, text: text))]
    case "text_end", "thinking_end":
      return flush(e["content"]?.string)
    default:
      return []
    }
  }

  /// A finished message: the user's (echoed by Pi), the end of an assistant's (an error, an abort), a custom one.
  private func message(_ m: JSONObject) -> [GuiEvent] {
    switch m["role"]?.string {
    case "user":
      let id = nextId("u")
      let flushed = flush()
      return flushed + [put(id, PiRpc.userItem(id, at: now(), content: m["content"], keep: keep))]
    case "assistant":
      var events = flush()
      if m["stopReason"]?.string == "aborted" {
        events.append(system(localized("已中断", lang)))
      } else if m["stopReason"]?.string == "error" {
        events.append(system(m["errorMessage"]?.string ?? localized("Pi 出错了", lang)))
      }
      return events
    case "custom" where m["display"] != .bool(false):
      let text = JSText.trim(TranscriptChat.textOfContent(m["content"]))
      guard !text.isEmpty else { return [] }
      let flushed = flush()
      return flushed + [system(text)]
    default:
      return []
    }
  }

  /// One rpc event (not a response).
  public func event(_ e: JSONObject) -> [GuiEvent] {
    switch e["type"]?.string {
    case "agent_start":
      return [.busy(true, at: nil)]
    case "message_update":
      return e["assistantMessageEvent"]?.object.map(update) ?? []
    case "message_end":
      return e["message"]?.object.map(message) ?? []
    case "tool_execution_start":
      guard let id = e["toolCallId"]?.string, !id.isEmpty, let tool = e["toolName"]?.string, !tool.isEmpty else {
        return []
      }
      let item = PiRpc.toolItem(id, at: now(), tool: tool, args: e["args"], cwd: cwd, lang: lang)
      tools[id] = (item, tool, e["args"])
      let flushed = flush()
      return flushed + [put(id, .tool(item))]
    case "tool_execution_update":
      let key = e["toolCallId"]?.string ?? ""
      guard var known = tools[key] else { return [] }
      let output = JSText.trim(TranscriptChat.textOfContent(e["partialResult"]?.object?["content"]))
      guard !output.isEmpty else { return [] }
      known.item.output = TranscriptChat.tail(output, ChatLimits.output)
      tools[key] = known
      return [put(known.item.id, .tool(known.item))]
    case "tool_execution_end":
      let key = e["toolCallId"]?.string ?? ""
      guard var known = tools[key] else { return [] }
      known.item = PiRpc.withResult(
        known.item, tool: known.tool, args: known.args, result: e["result"], isError: e["isError"] == .bool(true),
        cwd: cwd, keep: keep)
      tools[key] = known
      return [put(known.item.id, .tool(known.item))]
    case "auto_retry_start":
      let attempt = e["attempt"]?.number.map(JSNumber.string) ?? "?"
      let why = e["errorMessage"]?.string ?? ""
      return [system(localized("重试中（第 \(attempt) 次）：\(why)", lang))]
    case "agent_end":
      if e["willRetry"] == .bool(true) { return [] }
      var events = flush()
      events += waitingOrder.map { .promptDone(id: $0) }
      waitingOrder = []
      waiting = [:]
      events.append(.busy(false, at: nil))
      return events
    default:
      return []
    }
  }

  private func wait(_ pending: PiPending) {
    if waiting[pending.id] == nil { waitingOrder.append(pending.id) }
    waiting[pending.id] = pending
  }

  /// An `extension_ui_request` that waits on the user; [] for those that do not (or are not dialogs).
  public func request(_ r: JSONObject) -> [GuiEvent] {
    guard let id = r["id"]?.string, !id.isEmpty, let method = r["method"]?.string, !method.isEmpty,
      PiRpc.dialogs.contains(method)
    else { return [] }
    let prompt: GuiPrompt
    if let call = PiRpc.waviConfirm(r) {
      let name = PiRpc.toolName(call.tool)
      let command = call.tool == "bash" ? call.input?.object?["command"]?.string : nil
      let detail = command ?? TranscriptChat.toolArg(name, call.input, cwd: cwd, lang: lang)
      prompt = .permission(
        GuiPermissionPrompt(
          id: id, tool: name, detail: TranscriptChat.clip(detail, ChatLimits.input),
          options: PiRpc.permissionOptions(lang), diff: PiRpc.diffOfArgs(call.tool, call.input, cwd: cwd)))
      wait(PiPending(id: id, method: method, call: call))
    } else {
      let title = r["title"]?.string ?? ""
      let body = method == "confirm" ? (r["message"]?.string ?? "") : ""
      let joined = [title, body].filter { !$0.isEmpty }.joined(separator: "\n\n")
      let question = TranscriptChat.clip(joined.isEmpty ? localized("Pi 在等你回答", lang) : joined, 2_000)
      let options: [String] =
        method == "confirm"
        ? [localized("是", lang), localized("否", lang)]
        : method == "select" ? (r["options"]?.array ?? []).compactMap(\.string) : []
      prompt = .question(
        id: id,
        questions: [
          GuiQuestion(
            question: question,
            options: options.map { GuiQuestion.Option(label: TranscriptChat.clip($0, PiRpc.optionMax)) },
            multiSelect: false)
        ])
      wait(PiPending(id: id, method: method, question: question, options: method == "select" ? options : nil))
    }
    return flush() + [.prompt(prompt)]
  }

  /// What a shown prompt asks (to answer it).
  public func pending(_ id: String) -> PiPending? { waiting[id] }

  /// Wavi's own confirms still shown (a change of 权限 or a reattach may answer them).
  public func waitingCalls() -> [PiPending] { waitingOrder.compactMap { waiting[$0] }.filter { $0.call != nil } }

  public func settle(_ id: String) -> [GuiEvent] {
    guard waiting.removeValue(forKey: id) != nil else { return [] }
    waitingOrder.removeAll { $0 == id }
    return [.promptDone(id: id)]
  }

  /// The turn ended without `agent_end` (the prompt was refused).
  public func failed(_ message: String) -> [GuiEvent] {
    let flushed = flush()
    return flushed + [system(message), .busy(false, at: nil)]
  }

  /// Pending prompts are dropped (an abort answers them).
  public func dropPrompts() -> [GuiEvent] {
    let events = waitingOrder.map { GuiEvent.promptDone(id: $0) }
    waitingOrder = []
    waiting = [:]
    return events
  }
}
