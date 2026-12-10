// `codex app-server` notifications and server requests → GUI events (PRD F23 / §6.17). Port of
// src/main/gui/codex-app-server.ts. Items arrive as item/started → deltas → item/completed; approvals and questions are
// JSON-RPC requests from the server that wait for our response. Pure: the session host owns the process and the JSON-RPC
// ids. Replayed against Vectors/codex-app-server.json.
import Foundation

/// A permission level as Codex's approval settings (each `turn/start` carries them).
public struct CodexApproval: Hashable, Sendable {
  public var approvalPolicy: String
  public var approvalsReviewer: String?
  public var sandboxPolicy: OrderedJSON?

  public init(approvalPolicy: String, approvalsReviewer: String? = nil, sandboxPolicy: OrderedJSON? = nil) {
    self.approvalPolicy = approvalPolicy
    self.approvalsReviewer = approvalsReviewer
    self.sandboxPolicy = sandboxPolicy
  }

  /// The fields as they are spread into a request, in the TS order.
  public var fields: [(String, OrderedJSON?)] {
    [
      ("approvalPolicy", .string(approvalPolicy)), ("approvalsReviewer", approvalsReviewer.map(OrderedJSON.string)),
      ("sandboxPolicy", sandboxPolicy),
    ]
  }

  public var json: OrderedJSON { .fields(fields) }
}

/// A server request waiting for its answer: its params.
public struct CodexPending: Hashable, Sendable {
  public var params: JSONObject

  public init(params: JSONObject) { self.params = params }
}

/// The thread's settings `codexConfig` builds the pickers from.
public struct CodexCurrent: Hashable, Sendable {
  public var model: String?
  public var effort: String?
  public var permission: GuiPermission?
  public var fast: Bool?

  public init(model: String? = nil, effort: String? = nil, permission: GuiPermission? = nil, fast: Bool? = nil) {
    self.model = model
    self.effort = effort
    self.permission = permission
    self.fast = fast
  }
}

public enum CodexAppServer {
  /// Figma 56 (`CODEX_APPROVAL`): Wavi's permission levels as Codex's approval settings. 询问 asks before anything it
  /// is not sure is safe; 接受编辑 works in the workspace without asking; 自动 routes what it would ask to Codex's own
  /// reviewer (`auto_review`, codex 0.166); 完全访问 never asks and lifts the sandbox (PRD v1.205: `never` +
  /// `dangerFullAccess`, which holds for later turns, so the driver puts `workspaceWrite` back after it). The sandbox
  /// is otherwise workspace-write.
  public static func approval(_ level: GuiPermission) -> CodexApproval {
    switch level {
    case .ask: CodexApproval(approvalPolicy: "untrusted")
    case .acceptEdits: CodexApproval(approvalPolicy: "on-request")
    // Sent only for 自动 (an older app-server may not know the field); the driver sets `user` back after it.
    case .auto: CodexApproval(approvalPolicy: "on-request", approvalsReviewer: "auto_review")
    case .fullAccess:
      CodexApproval(approvalPolicy: "never", sandboxPolicy: .fields([("type", .string("dangerFullAccess"))]))
    }
  }

  /// The sandbox a level starts a thread with (`thread/start`'s `sandbox`; `codexSandbox`).
  public static func sandbox(_ level: GuiPermission) -> String {
    level == .fullAccess ? "danger-full-access" : "workspace-write"
  }

  static let levels = AgentLaunch.guiPermissionLevels(.codex)

  /// `isCodexLevel`.
  public static func isCodexLevel(_ value: String) -> Bool { levels.contains { $0.rawValue == value } }

  static let fastTier = "priority"

  /// JavaScript's `String(value)` for a JSON value (a request id, `serverRequest/resolved`'s `requestId`).
  static func jsString(_ value: OrderedJSON) -> String {
    switch value {
    case .null: "null"
    case .bool(let b): b ? "true" : "false"
    case .number(let n): JSNumber.string(n)
    case .string(let s): s
    case .array(let a): a.map { $0 == .null ? "" : jsString($0) }.joined(separator: ",")
    case .object: "[object Object]"
    }
  }

  // MARK: Prompts and answers

  static let decisionIds = ["decline", "acceptForSession", "accept"]

  static func decision(_ id: String, _ lang: Lang) -> GuiPermissionOption {
    switch id {
    case "decline": GuiPermissionOption(id: id, label: localized("拒绝", lang), kind: .rejectOnce)
    case "acceptForSession": GuiPermissionOption(id: id, label: localized("总是允许", lang), kind: .allowAlways)
    default: GuiPermissionOption(id: "accept", label: localized("允许", lang), kind: .allowOnce)
    }
  }

  /// 「运行命令」 / "Run a command": hook normalize's 运行命令 has another English text, so it has its own key.
  static func runCommand(_ lang: Lang) -> String {
    String(
      localized: LocalizedStringResource(
        "codex.runCommand", defaultValue: "运行命令", locale: lang.locale, bundle: .atURL(Bundle.module.bundleURL)))
  }

  /// A server request as a prompt (`promptOfCodex`); `files`: the change a file approval is about (its item's files).
  public static func promptOf(
    id: String, method: String, params: JSONObject, files: [FileDiff] = [], lang: Lang
  ) -> GuiPrompt? {
    switch method {
    case "item/commandExecution/requestApproval":
      let offered = (params["availableDecisions"]?.array ?? []).compactMap(\.string)
      let keys = (offered.isEmpty ? ["decline", "accept"] : offered).filter(decisionIds.contains)
      let options = decisionIds.filter(keys.contains).map { decision($0, lang) }
      let detail = params["command"]?.string ?? params["reason"]?.string ?? runCommand(lang)
      return .permission(GuiPermissionPrompt(id: id, tool: "Bash", detail: detail, options: options))
    case "item/fileChange/requestApproval", "applyPatchApproval":
      let diff = files.first
      // No reason given: the file, as Claude's Edit names it (the card then shows it once, on the diff's header).
      let detail = params["reason"]?.string ?? diff?.path ?? localized("修改文件", lang)
      return .permission(
        GuiPermissionPrompt(
          id: id, tool: "Edit", detail: detail, options: [decision("decline", lang), decision("accept", lang)],
          diff: diff, files: files.count > 1 ? files : nil))
    case "item/tool/requestUserInput":
      let questions = (params["questions"]?.array ?? []).compactMap(\.object).map { q in
        GuiQuestion(
          question: q["question"]?.string ?? "", header: nonEmpty(q["header"]?.string),
          options: (q["options"]?.array ?? []).compactMap(\.object).map {
            GuiQuestion.Option(label: $0["label"]?.string ?? "", description: nonEmpty($0["description"]?.string))
          }, multiSelect: false)
      }
      return .question(id: id, questions: questions)
    default:
      return nil
    }
  }

  /// The JSON-RPC result for an answered server request (`codexAnswerResult`).
  public static func answerResult(_ pending: CodexPending, _ answer: GuiAnswer) -> OrderedJSON {
    switch answer {
    case .question(_, let given):
      var answers = JSONObject()
      for q in (pending.params["questions"]?.array ?? []).compactMap(\.object) {
        let text = q["question"]?.string ?? ""
        let key = q["id"]?.string ?? text
        if let value = given[text] { answers[key] = .fields([("answers", .strings([value]))]) }
      }
      return .fields([("answers", .object(answers))])
    case .permission(_, let optionId, _):
      return .fields([("decision", .string(decisionIds.contains(optionId) ? optionId : "decline"))])
    case .plan:
      return .fields([("decision", .string("decline"))])
    }
  }

  // MARK: Pickers

  /// Pickers from `model/list` and the thread's settings (`codexConfig`); model and effort go with the next
  /// `turn/start`.
  public static func config(_ models: [OrderedJSON], _ current: CodexCurrent, lang: Lang) -> [GuiConfigOption] {
    let list = models.compactMap(\.object).filter { $0["hidden"] != .bool(true) }
    let values = list.compactMap { m -> GuiConfigValue? in
      guard let value = nonEmpty(m["id"]?.string ?? m["model"]?.string) else { return nil }
      return GuiConfigValue(value: value, label: m["displayName"]?.string ?? value)
    }
    let model: String
    if let wanted = nonEmpty(current.model), values.contains(where: { $0.value == wanted }) {
      model = wanted
    } else {
      model = list.first { $0["isDefault"] == .bool(true) }?["id"]?.string ?? values.first?.value ?? ""
    }
    var config = [
      GuiConfigOption(id: "model", category: .model, label: localized("模型", lang), current: model, values: values)
    ]
    let chosen = list.first { $0["id"] == .string(model) }
    let efforts = (chosen?["supportedReasoningEfforts"]?.array ?? []).compactMap(\.object).compactMap {
      nonEmpty($0["reasoningEffort"]?.string)
    }
    if let first = efforts.first {
      let fallback = chosen?["defaultReasoningEffort"]?.string ?? first
      let effort = nonEmpty(current.effort).flatMap { efforts.contains($0) ? $0 : nil } ?? fallback
      config.append(
        GuiConfigOption(
          id: "effort", category: .thoughtLevel, label: localized("推理强度", lang), current: effort,
          values: efforts.map { GuiConfigValue(value: $0, label: GuiChat.effortLabel($0, lang: lang)) }))
    }
    config.append(GuiChat.permissionOption(levels, current.permission ?? .acceptEdits, lang: lang))
    // 快速 (Figma 65): the model's `priority` service tier (codex 0.167 `model/list`; `additionalSpeedTiers: ['fast']`
    // is its deprecated name).
    let tiers = (chosen?["serviceTiers"]?.array ?? []).compactMap(\.object)
    if tiers.contains(where: { $0["id"] == .string(fastTier) }) {
      config.append(GuiChat.fastOption(current.fast == true, lang: lang))
    }
    return config
  }

  /// `turn/start` params with the current pickers applied (they hold for this turn and after; `codexTurnParams`).
  public static func turnParams(threadId: String, text: String, config: [GuiConfigOption], images: [String] = [])
    -> JSONObject
  {
    func value(_ id: String) -> String? { config.first { $0.id == id }?.current }
    let input: [OrderedJSON] =
      [.fields([("type", .string("text")), ("text", .string(text)), ("text_elements", .array([]))])]
      + images.map { .fields([("type", .string("localImage")), ("path", .string($0))]) }
    let permission = value("permission").flatMap { isCodexLevel($0) ? GuiPermission(rawValue: $0) : nil }
    var params = JSONObject()
    let fields: [(String, OrderedJSON?)] =
      [
        ("threadId", .string(threadId)), ("input", .array(input)),
        ("model", nonEmpty(value("model")).map(OrderedJSON.string)),
        ("effort", nonEmpty(value("effort")).map(OrderedJSON.string)),
        // A tier holds for later turns too: anything but 快速 on (off, or a model without the tier) is sent as null.
        ("serviceTier", value("fast") == "on" ? .string(fastTier) : .null),
      ] + approval(permission ?? .acceptEdits).fields
    for (key, field) in fields { if let field { params[key] = field } }
    return params
  }
}

/// A JavaScript truthy string: nil for nil and "".
private func nonEmpty(_ s: String?) -> String? {
  guard let s, !s.isEmpty else { return nil }
  return s
}

/// One session's `codex app-server` stream → GUI events (`createCodexNormalizer`). The text it writes is in `lang`.
public final class CodexNormalizer {
  private let cwd: String
  private let now: () -> Double
  private let keep: KeepImage?
  private let lang: Lang
  private var items: [ChatItem] = []
  private var indexOf: [String: Int] = [:]
  /// Server requests waiting, in the order they came (a JS Map).
  private var waiting: [(id: String, pending: CodexPending)] = []
  /// Each fileChange item's files while it runs, so its approval can show the change (dropped once it is done or its
  /// approval is resolved: the prompt already holds them).
  private var fileChanges: [String: [FileDiff]] = [:]
  private var live: (kind: GuiLive.Kind, text: String, itemId: String)?
  /// The error already shown this turn: a failed turn/completed repeats the final `error` notification.
  private var shownError: String?

  public init(
    cwd: String, now: @escaping () -> Double = { (Date().timeIntervalSince1970 * 1000).rounded(.down) },
    keep: KeepImage? = nil, lang: Lang
  ) {
    self.cwd = cwd
    self.now = now
    self.keep = keep
    self.lang = lang
  }

  // MARK: Items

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

  private func system(_ text: String) -> GuiEvent {
    let id = "s\(items.count)"
    return put(id, .system(ChatSystem(id: id, at: now(), text: text)))
  }

  private func errorLine(_ message: String) -> [GuiEvent] {
    let text = TranscriptChat.clip(message, 300)
    if text == shownError { return [] }
    shownError = text
    return [system(text)]
  }

  private func endLive(_ itemId: String? = nil) -> [GuiEvent] {
    guard let current = live else { return [] }
    if let itemId, !itemId.isEmpty, current.itemId != itemId { return [] }
    live = nil
    return [.live(nil)]
  }

  private static func collapse(_ text: String) -> String { JSText.string(JSText.collapseWhitespace(text.utf16)) }

  /// `fileChange.changes` → one diff per file (a new file's text is all additions).
  private func diffsOfChanges(_ changes: OrderedJSON?) -> [FileDiff] {
    let list = (changes?.array ?? []).compactMap(\.object)
    return TranscriptChat.fileDiffs(
      list.map { change in
        let diff = change["diff"]?.string ?? ""
        let kind = change["kind"]?.object?["type"]
        let hunks =
          kind == .string("add") && !diff.jsIncludes("@@")
          ? [TranscriptChat.addedFile(diff)] : TranscriptChat.hunksOfUnifiedDiff(diff)
        return (path: TranscriptChat.rel(change["path"]?.string ?? "", cwd), hunks: hunks)
      })
  }

  /// A user message's text and pictures: a `localImage` names its file, an `image` URL with data is kept as one.
  private func userText(_ content: OrderedJSON?) -> (text: String, images: Int, attachments: [String]?) {
    let parts = (content?.array ?? []).compactMap(\.object)
    let pictures = parts.filter { $0["type"] == .string("image") || $0["type"] == .string("localImage") }
    let local = pictures.compactMap { p in p["type"] == .string("localImage") ? nonEmpty(p["path"]?.string) : nil }
    let inline = pictures.compactMap { p in
      p["type"] == .string("image") ? TranscriptChat.inlineOfDataUrl(p["url"]) : nil
    }
    let attachments = local + (TranscriptChat.keptImages(inline, keep: keep) ?? [])
    let text = parts.map { $0["type"] == .string("text") ? ($0["text"]?.string ?? "") : "" }.joined()
    return (JSText.trim(text), pictures.count, attachments.isEmpty ? nil : attachments)
  }

  /// The text an MCP call (`result.content`, MCP content blocks) or a dynamic tool (`contentItems`) returned, or its
  /// error.
  private static func toolCallOutput(_ item: JSONObject) -> String {
    if let error = nonEmpty(item["error"]?.object?["message"]?.string) { return error }
    let blocks = item["result"]?.object?["content"]?.array ?? item["contentItems"]?.array ?? []
    return blocks.compactMap(\.object)
      .map { $0["type"] == .string("text") || $0["type"] == .string("inputText") ? ($0["text"]?.string ?? "") : "" }
      .filter { !JSText.trim($0).isEmpty }
      .joined(separator: "\n")
  }

  private func itemEvent(_ item: JSONObject, done: Bool) -> [GuiEvent] {
    let id = item["id"]?.string ?? "i\(items.count)"
    let at = item["startedAtMs"]?.number ?? now()
    func duration() -> Double? {
      guard let end = item["completedAtMs"]?.number, let start = item["startedAtMs"]?.number else { return nil }
      return end - start
    }
    func tool(
      _ name: String, _ arg: String, _ state: ToolState, output: String? = nil, input: String? = nil, exit: Int? = nil,
      diff: FileDiff? = nil, files: [FileDiff]? = nil, ms: Double? = nil, images: [String]? = nil
    ) -> [GuiEvent] {
      [
        put(
          id,
          .tool(
            ChatTool(
              id: id, at: at, name: name, arg: arg, state: state, output: output, input: input, exit: exit, diff: diff,
              files: files, ms: ms, images: images)))
      ]
    }
    let status = item["status"]?.string
    switch item["type"]?.string {
    case "userMessage":
      guard done else { return [] }
      let (text, images, attachments) = userText(item["content"])
      guard !text.isEmpty || images > 0 else { return [] }
      return [
        put(
          id,
          .user(
            ChatUser(
              id: id, at: at, text: TranscriptChat.clip(text, ChatLimits.text), images: images, attachments: attachments
            )))
      ]
    case "agentMessage":
      guard done else { return [] }
      let text = JSText.trim(item["text"]?.string ?? "")
      return endLive(id)
        + (text.isEmpty
          ? [] : [put(id, .text(ChatText(id: id, at: at, text: TranscriptChat.clip(text, ChatLimits.text))))])
    case "reasoning":
      guard done else { return [] }
      let summary = JSText.trim((item["summary"]?.array ?? []).compactMap(\.string).joined(separator: "\n\n"))
      // No summary, nothing to open: the reasoning leaves no row.
      guard !summary.isEmpty else { return endLive(id) }
      return endLive(id) + [
        put(
          id,
          .thinking(
            ChatThinking(id: id, at: at, text: TranscriptChat.clip(summary, ChatLimits.thinking), ms: duration())))
      ]
    case "commandExecution":
      let exit = item["exitCode"]?.number.map(TranscriptChat.jsInt)
      let state: ToolState = !done ? .running : exit == 0 || status == "completed" ? .ok : .error
      let output = nonEmpty(item["aggregatedOutput"]?.string)
      let command = item["command"]?.string ?? ""
      return tool(
        "Bash", TranscriptChat.clip(Self.collapse(command), ChatLimits.arg), state,
        output: output.map { TranscriptChat.tail($0, ChatLimits.output) },
        input: nonEmpty(command).map { TranscriptChat.clip($0, ChatLimits.input) }, exit: exit)
    case "fileChange":
      let files = diffsOfChanges(item["changes"])
      if done {
        fileChanges[id] = nil
      } else if !files.isEmpty {
        fileChanges[id] = files
      }
      let diff = files.first
      let state: ToolState = !done ? .running : status == "declined" || status == "failed" ? .error : .ok
      let arg = diff.map { files.count > 1 ? andMore($0.path, files.count) : $0.path } ?? ""
      return tool(
        "Edit", arg, state, diff: done ? diff : nil, files: files.count > 1 && done ? files : nil)
    case "mcpToolCall", "dynamicToolCall":
      let name = item["tool"]?.string ?? item["name"]?.string ?? "Tool"
      let failed = status == "failed" || item["success"] == .bool(false)
      let state: ToolState = !done ? .running : failed ? .error : .ok
      let output = done ? Self.toolCallOutput(item) : ""
      // MCP content blocks `{ type: 'image', data, mimeType }`, a dynamic tool's `{ type: 'inputImage', imageUrl }`.
      let resultContent = item["result"]?.object?["content"]
      let content = resultContent?.array != nil ? resultContent : item["contentItems"]
      let images = done ? TranscriptChat.keptImagesOfContent(content, keep: keep) : nil
      return tool(
        name, TranscriptChat.clip(item["server"]?.string ?? "", ChatLimits.arg), state,
        output: nonEmpty(output).map { TranscriptChat.tail($0, ChatLimits.output) }, images: images)
    case "imageView":
      // The agent looked at a picture file: `{ id, path }` (codex 0.167 schema, v2/ThreadItem).
      let file = TranscriptChat.imageFileOf(item["path"])
      return tool(
        "ViewImage", TranscriptChat.clip(TranscriptChat.rel(item["path"]?.string ?? "", cwd), ChatLimits.arg),
        done ? .ok : .running, images: file.map { [$0] })
    case "imageGeneration":
      // `savedPath`: where Codex saved the picture it generated; `revisedPrompt`: what it was drawn from.
      let file = done ? TranscriptChat.imageFileOf(item["savedPath"]) : nil
      let failure = item["failure"]
      let failed = done && ((failure != nil && failure != .null) || status == "failed")
      let prompt = Self.collapse(item["revisedPrompt"]?.string ?? "")
      return tool(
        "ImageGeneration", TranscriptChat.clip(prompt, ChatLimits.arg), !done ? .running : failed ? .error : .ok,
        images: file.map { [$0] })
    case "collabAgentToolCall":
      // Figma 59J: a call to another agent (spawnAgent, sendInput, wait …) is one 子 agent row; that agent works in
      // its own thread, so nothing goes under it. Fields from the generated types (`codex app-server generate-ts`,
      // 0.166.0, v2/ThreadItem.ts); not yet seen from a real Codex.
      let state: ToolState = !done || status == "inProgress" ? .running : status == "completed" ? .ok : .error
      let prompt = nonEmpty(item["prompt"]?.string.map(Self.collapse))
      return tool(
        "Subagent", TranscriptChat.clip(prompt ?? item["tool"]?.string ?? "", ChatLimits.arg), state,
        ms: done ? duration() : nil)
    case "webSearch":
      return tool(
        "WebSearch", TranscriptChat.clip(item["query"]?.string ?? "", ChatLimits.arg), done ? .ok : .running)
    case "contextCompaction":
      return done ? [put(id, .system(ChatSystem(id: id, at: at, text: localized("对话已压缩", lang))))] : []
    default:
      return []
    }
  }

  /// 「a.ts 等 2 个文件」 / "a.ts and 1 more file".
  private func andMore(_ path: String, _ count: Int) -> String {
    lang == .zh ? localized("\(path) 等 \(count) 个文件", lang) : localized("\(path) 及另外 \(count - 1) 个文件", lang)
  }

  // MARK: Calls

  public func notification(_ method: String, _ params: JSONObject) -> [GuiEvent] {
    switch method {
    case "turn/started":
      shownError = nil
      return [.busy(true, at: nil)]
    case "turn/completed":
      let turn = params["turn"]?.object ?? JSONObject()
      var events = endLive()
      if turn["status"] == .string("interrupted") { events.append(system(localized("已中断", lang))) }
      if turn["status"] == .string("failed") {
        events += errorLine(turn["error"]?.object?["message"]?.string ?? localized("Codex 出错", lang))
      }
      shownError = nil
      for entry in waiting { events.append(.promptDone(id: entry.id)) }
      waiting = []
      // A change the turn never completed (interrupted, failed) is not asked about any more.
      fileChanges = [:]
      events.append(.busy(false, at: nil))
      return events
    case "item/started", "item/completed":
      guard let item = params["item"]?.object else { return [] }
      return itemEvent(item, done: method == "item/completed")
    case "item/agentMessage/delta", "item/reasoning/summaryTextDelta":
      let kind: GuiLive.Kind = method == "item/agentMessage/delta" ? .text : .thinking
      let itemId = params["itemId"]?.string ?? ""
      let delta = params["delta"]?.string ?? ""
      var current = live ?? (kind, "", itemId)
      if current.itemId != itemId || current.kind != kind { current = (kind, "", itemId) }
      current.text += delta
      live = current
      return [.live(GuiLive(kind: kind, text: current.text))]
    case "turn/plan/updated":
      // The turn's task list: one row per turn, rewritten by each update.
      let todos = TranscriptChat.todosOf(params["plan"])
      let id = "plan:\(params["turnId"]?.string ?? "")"
      return [
        put(
          id,
          .tool(
            ChatTool(
              id: id, at: now(), name: "Plan", arg: TranscriptChat.todosArg(todos, lang: lang), state: .ok, todos: todos
            )))
      ]
    case "serverRequest/resolved":
      let requestId = params["requestId"]
      let id = requestId == nil || requestId == .null ? "" : CodexAppServer.jsString(requestId!)
      guard let index = waiting.firstIndex(where: { $0.id == id }) else { return [] }
      if let itemId = nonEmpty(waiting[index].pending.params["itemId"]?.string) { fileChanges[itemId] = nil }
      waiting.remove(at: index)
      return [.promptDone(id: id)]
    case "error":
      // Retries report here too ("Reconnecting… 1/5"); only a final error is the conversation's.
      if params["willRetry"] == .bool(true) { return [] }
      return errorLine(params["error"]?.object?["message"]?.string ?? localized("Codex 出错", lang))
    default:
      return []
    }
  }

  /// A server request (approval, question): becomes a prompt; the host answers it with `CodexAppServer.answerResult`.
  public func request(_ id: String, _ method: String, _ params: JSONObject) -> [GuiEvent] {
    let files = fileChanges[params["itemId"]?.string ?? ""] ?? []
    guard let prompt = CodexAppServer.promptOf(id: id, method: method, params: params, files: files, lang: lang) else {
      return []
    }
    if let index = waiting.firstIndex(where: { $0.id == id }) {
      waiting[index].pending = CodexPending(params: params)
    } else {
      waiting.append((id, CodexPending(params: params)))
    }
    return [.prompt(prompt)]
  }

  public func pending(_ id: String) -> CodexPending? { waiting.first { $0.id == id }?.pending }

  public func settle(_ id: String) -> [GuiEvent] {
    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return [] }
    waiting.remove(at: index)
    return [.promptDone(id: id)]
  }

  /// A turn that failed outside a notification (`turn/start` refused): why, as a line in the conversation.
  public func failed(_ message: String) -> [GuiEvent] { errorLine(message) }
}
