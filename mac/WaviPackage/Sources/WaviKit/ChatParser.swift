// A session's conversation read from the agent's own transcript line by line (PRD F22, Figma 45C): Claude's JSONL in
// ~/.claude/projects, Codex's rollout. Port of createChatParser of src/shared/transcript-chat.ts; what each line holds
// is in PRD §6.16. A line of a type not listed becomes an `unknown` item instead of breaking the conversation. Pure and
// incremental: a parser takes lines as they are appended. Replayed against Vectors/transcript-chat.json.
import Foundation

/// Claude line types that never show in the conversation (PRD §6.16).
private let claudeSkip: Set<String> = [
  "attachment", "api-request", "api-request-blob", "api-request-shape", "atis-latch", "mode", "permission-mode",
  "last-prompt", "ai-title", "custom-title", "agent-name", "bridge-session", "queue-operation", "file-history-snapshot",
  "file-history-delta", "cost-state", "tools-used", "worktree-state", "frame-link", "relocated", "summary",
  "artifact-autoreact-ledger", "artifact-comment-monitor",
]

/// `system` subtypes that are bookkeeping, not conversation.
private let systemSkip: Set<String> = ["stop_hook_summary", "turn_duration"]

/// Codex's own context it puts in user messages: not something the user typed.
private let codexContext = [
  "<environment_context>", "<user_instructions>", "<permissions instructions>", "<turn_aborted>",
]

extension TranscriptChat {
  /// A parser for one session's transcript: Claude's format for `claude`, Codex's for any other agent (the TS takes
  /// only these two). `keep` keeps its inline pictures; `lang` is the language of the lines Wavi writes itself.
  public static func createChatParser(
    _ agent: CliAgent, lang: Lang, now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 },
    keep: KeepImage? = nil
  ) -> ChatParser {
    ChatParser(claude: agent == .claude, lang: lang, now: now, keep: keep)
  }
}

public final class ChatParser {
  public private(set) var items: [ChatItem] = []
  private let claude: Bool
  private let lang: Lang
  private let now: () -> Double
  private let keep: KeepImage?
  /// Tool call id → its item.
  private var calls: [String: Int] = [:]
  private var seq = 0
  /// Codex: the session's folder, from its meta lines.
  private var cwd: String?

  init(claude: Bool, lang: Lang, now: @escaping () -> Double, keep: KeepImage?) {
    self.claude = claude
    self.lang = lang
    self.now = now
    self.keep = keep
  }

  /// Parses one appended line; returns the indexes of items it added or changed.
  public func push(_ raw: String) -> [Int] {
    guard !JSText.trim(raw).isEmpty, let line = OrderedJSON.parse(raw)?.object else { return [] }
    return claude ? claudePush(line) : codexPush(line)
  }

  private func nextId(_ prefix: String) -> String {
    defer { seq += 1 }
    return "\(prefix)\(seq)"
  }

  private func add(_ item: ChatItem) -> Int {
    items.append(item)
    return items.count - 1
  }

  private func timeOf(_ line: JSONObject) -> Double {
    line["timestamp"]?.string.flatMap(JSDate.parse) ?? now()
  }

  private func clip(_ text: String, _ max: Int) -> String { TranscriptChat.clip(text, max) }

  // MARK: Claude

  private func claudePush(_ line: JSONObject) -> [Int] {
    guard let type = line["type"]?.string, !claudeSkip.contains(type) else { return [] }
    // A subagent's own lines. The live stream names the Agent / Task call they belong to (`parentToolUseId`): its
    // calls, thinking and words go under that row. A transcript file does not: they stay out.
    let sidechain = line["isSidechain"] == .bool(true)
    let parent = sidechain ? line["parentToolUseId"]?.string.flatMap { $0.isEmpty ? nil : $0 } : nil
    if sidechain && parent == nil { return [] }
    let at = timeOf(line)
    let cwd = line["cwd"]?.string
    let message = line["message"]?.object

    if type == "assistant", let message {
      return claudeAssistant(message, line: line, at: at, cwd: cwd, parent: parent)
    }
    if type == "user", let message {
      if line["isMeta"] == .bool(true) || line["isCompactSummary"] == .bool(true) { return [] }
      let content = message["content"]
      if let blocks = content?.array, blocks.contains(where: { $0.object?["type"]?.string == "tool_result" }) {
        return claudeResults(blocks, result: line["toolUseResult"]?.object, cwd: cwd)
      }
      // The prompt a subagent gets: its Agent call says it already.
      if parent != nil { return [] }
      return claudeUser(content, line: line, at: at)
    }
    // Nothing else of a subagent's shows.
    if parent != nil { return [] }
    if type == "system" { return claudeSystem(line, at: at) }
    return [add(.unknown(id: nextId("x"), at: at))]
  }

  private func claudeAssistant(_ message: JSONObject, line: JSONObject, at: Double, cwd: String?, parent: String?)
    -> [Int]
  {
    var changed: [Int] = []
    // The text item of this message a picture block goes under (the picture follows its words).
    var lastText: Int?
    for entry in message["content"]?.array ?? [] {
      guard let block = entry.object else { continue }
      switch block["type"]?.string {
      case "text":
        guard let text = block["text"]?.string, !JSText.trim(text).isEmpty else { continue }
        let index = add(.text(ChatText(id: nextId("t"), at: at, text: clip(text, ChatLimits.text), parent: parent)))
        lastText = index
        changed.append(index)
      case "image":
        guard let images = TranscriptChat.keptImagesOfContent(.array([entry]), keep: keep) else { continue }
        if let index = lastText, case .text(var last) = items[index] {
          last.images = Array(((last.images ?? []) + images).prefix(ChatLimits.images))
          items[index] = .text(last)
        } else {
          let index = add(.text(ChatText(id: nextId("t"), at: at, text: "", parent: parent, images: images)))
          lastText = index
          changed.append(index)
        }
      case "thinking":
        // A signature-only block (display omitted, the default on current models) has nothing to show.
        guard let thinking = block["thinking"]?.string, !JSText.trim(thinking).isEmpty else { continue }
        let item = ChatThinking(
          id: nextId("k"), at: at, text: clip(thinking, ChatLimits.thinking), ms: line["thinkingDurationMs"]?.number,
          parent: parent)
        changed.append(add(.thinking(item)))
      case "tool_use":
        guard let name = block["name"]?.string else { continue }
        let id = block["id"]?.string ?? nextId("u")
        let input = block["input"]
        let command = name == "Bash" ? input?.object?["command"]?.string : nil
        let todos = name == "TodoWrite" && input?.object != nil ? TranscriptChat.todosOf(input?.object?["todos"]) : nil
        let arg =
          todos.map { TranscriptChat.todosArg($0, lang: lang) }
          ?? TranscriptChat.toolArg(name, input, cwd: cwd, lang: lang)
        let tool = ChatTool(
          id: id, at: at, parent: parent, name: TranscriptChat.toolLabel(name), arg: arg, state: .running,
          input: command.flatMap { $0.isEmpty ? nil : clip($0, ChatLimits.input) }, todos: todos)
        let index = add(.tool(tool))
        calls[id] = index
        changed.append(index)
      default:
        continue
      }
    }
    return changed
  }

  private func claudeResults(_ blocks: [OrderedJSON], result: JSONObject?, cwd: String?) -> [Int] {
    var changed: [Int] = []
    for entry in blocks {
      guard let block = entry.object, block["type"]?.string == "tool_result",
        let index = calls[block["tool_use_id"]?.string ?? ""], case .tool(var tool) = items[index]
      else { continue }
      tool.state = block["is_error"] == .bool(true) ? .error : .ok
      if let output = outputOf(result, block) { tool.output = output }
      if ["Edit", "MultiEdit", "Write"].contains(tool.name),
        let diff = TranscriptChat.diffOf(result.map(OrderedJSON.object), cwd: cwd)
      {
        tool.diff = diff
      }
      if tool.name == "Agent" || tool.name == "Task", let ms = result?["totalDurationMs"]?.number { tool.ms = ms }
      if tool.name == "WebSearch", let links = webLinksOf(result, block) { tool.links = links }
      if let images = TranscriptChat.keptImagesOfContent(block["content"], keep: keep) { tool.images = images }
      items[index] = .tool(tool)
      changed.append(index)
    }
    return changed
  }

  private func claudeUser(_ content: OrderedJSON?, line: JSONObject, at: Double) -> [Int] {
    let text = JSText.trim(TranscriptChat.textOfContent(content))
    let images = content?.array?.filter { $0.object?["type"]?.string == "image" }.count ?? 0
    if let notice = taskNotice(text) {
      return [add(.system(ChatSystem(id: nextId("s"), at: at, text: clip(notice, 300))))]
    }
    if let output = localOutput(text) {
      return output.isEmpty ? [] : [add(.text(ChatText(id: nextId("t"), at: at, text: clip(output, ChatLimits.text))))]
    }
    // The user typed it: it is their message, like any other prompt.
    if let command = commandText(text) {
      guard !command.isEmpty else { return [] }
      let id = line["uuid"]?.string ?? nextId("m")
      return [add(.user(ChatUser(id: id, at: at, text: clip(command, ChatLimits.text), images: 0)))]
    }
    if text.jsStarts(with: "[Request interrupted by user") {
      return [add(.system(ChatSystem(id: nextId("s"), at: at, text: localized("已中断", lang))))]
    }
    if text.isEmpty && images == 0 { return [] }
    let attachments = images > 0 ? TranscriptChat.keptImages(claudeImages(content), keep: keep) : nil
    let id = line["uuid"]?.string ?? nextId("m")
    return [
      add(
        .user(ChatUser(id: id, at: at, text: clip(text, ChatLimits.text), images: images, attachments: attachments)))
    ]
  }

  private func claudeSystem(_ line: JSONObject, at: Double) -> [Int] {
    let subtype = line["subtype"]?.string ?? ""
    if systemSkip.contains(subtype) { return [] }
    if subtype == "compact_boundary" {
      return [add(.system(ChatSystem(id: nextId("s"), at: at, text: localized("对话已压缩", lang))))]
    }
    let content = line["content"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    if subtype == "api_error" {
      let text = content.map { clip($0, 300) } ?? localized("API 出错", lang)
      return [add(.system(ChatSystem(id: nextId("s"), at: at, text: text)))]
    }
    guard let content, ["local_command", "informational", "away_summary"].contains(subtype) else { return [] }
    if let output = localOutput(content) {
      return output.isEmpty ? [] : [add(.text(ChatText(id: nextId("t"), at: at, text: clip(output, ChatLimits.text))))]
    }
    switch commandText(content) {
    case ""?: return []
    case let command?:
      let id = line["uuid"]?.string ?? nextId("m")
      return [add(.user(ChatUser(id: id, at: at, text: clip(command, ChatLimits.text), images: 0)))]
    case nil:
      return [add(.system(ChatSystem(id: nextId("s"), at: at, text: clip(content, 500))))]
    }
  }

  /// Claude's `image` blocks with base64 data.
  private func claudeImages(_ content: OrderedJSON?) -> [InlineImage] {
    (content?.array ?? []).compactMap { entry in
      guard let block = entry.object, block["type"]?.string == "image", let source = block["source"]?.object,
        source["type"]?.string == "base64", let mediaType = source["media_type"]?.string,
        let data = source["data"]?.string
      else { return nil }
      return InlineImage(mediaType: mediaType, data: data)
    }
  }

  private func outputOf(_ result: JSONObject?, _ block: JSONObject) -> String? {
    if let result, result["stdout"]?.string != nil || result["stderr"]?.string != nil {
      let out = [result["stdout"]?.string ?? "", result["stderr"]?.string ?? ""].filter {
        !JSText.trim($0).isEmpty
      }.joined(separator: "\n")
      return out.isEmpty ? nil : TranscriptChat.tail(out, ChatLimits.output)
    }
    let text = TranscriptChat.textOfContent(block["content"])
    return text.isEmpty ? nil : TranscriptChat.tail(text, ChatLimits.output)
  }

  /// A Claude WebSearch's results: the record's `results` (`{ title, url }` lists between the summaries), or, without
  /// one, the `Links: [...]` line of the result text; http(s) only, titles clipped. Nil when it found none.
  private func webLinksOf(_ result: JSONObject?, _ block: JSONObject) -> [ChatLink]? {
    var raw: [OrderedJSON] = []
    if let results = result?["results"]?.array {
      raw = results.flatMap { $0.object?["content"]?.array ?? [] }
    } else if let line = linksLine(TranscriptChat.textOfContent(block["content"])),
      let parsed = OrderedJSON.parse(line)?.array
    {
      raw = parsed
    }
    let links = raw.compactMap { r -> ChatLink? in
      guard let o = r.object, let url = o["url"]?.string, !url.isEmpty, url.jsLength <= 2048 else { return nil }
      let scheme = url.asciiLowercased
      guard scheme.jsStarts(with: "http://") || scheme.jsStarts(with: "https://") else { return nil }
      let title = o["title"]?.string.map(JSText.trim).flatMap { $0.isEmpty ? nil : $0 } ?? url
      return ChatLink(title: clip(title, ChatLimits.arg), url: url)
    }
    return links.isEmpty ? nil : Array(links.prefix(ChatLimits.links))
  }

  /// `/^Links: (\[.*\])$/m`: the bracketed part of the first line that is `Links: [ … ]`.
  private func linksLine(_ text: String) -> String? {
    let u = Array(text.utf16)
    let head = Array("Links: [".utf16)
    for range in TranscriptChat.lines(u) where range.count > head.count {
      let line = u[range]
      if line.starts(with: head) && line.last == 0x5D { return JSText.string(line.dropFirst(head.count - 1)) }
    }
    return nil
  }

  /// Claude records a slash command as a message of tags; show `/clear`, not the markup. What it printed is
  /// `localOutput`'s. Nil: not a command.
  private func commandText(_ text: String) -> String? {
    if let name = tagged(text, "command-name"), !name.isEmpty {
      let args = tagged(text, "command-args").map(JSText.trim) ?? ""
      return args.isEmpty ? name : "\(name) \(args)"
    }
    let tags = ["<local-command-stdout>", "<local-command-stderr>", "<local-command-caveat>"]
    return tags.contains(where: text.jsStarts) ? "" : nil
  }

  /// Claude Code's report that a background task ended: one system line. Nil: not a notification.
  private func taskNotice(_ text: String) -> String? {
    guard text.jsStarts(with: "<task-notification>") else { return nil }
    let status = tagged(text, "status").map(JSText.trim) ?? ""
    let name = quoted(tagged(text, "summary") ?? "")
    let word: String =
      switch status {
      case "completed": localized("已完成", lang)
      case "failed": localized("失败", lang)
      case "stopped", "killed": localized("已停止", lang)
      default: localized("已结束", lang)
      }
    return name.map { localized("后台任务「\($0)」\(word)", lang) } ?? localized("后台任务\(word)", lang)
  }

  /// What a local command printed, as the transcript records it. Nil: not a local command's output.
  private func localOutput(_ text: String) -> String? {
    guard text.jsStarts(with: "<local-command-stdout>") || text.jsStarts(with: "<local-command-stderr>") else {
      return nil
    }
    // `/<local-command-(?:stdout|stderr)>([\s\S]*?)<\/local-command-(?:stdout|stderr)>/g`
    let u = Array(text.utf16)
    let opens = ["<local-command-stdout>", "<local-command-stderr>"].map { Array($0.utf16) }
    let closes = ["</local-command-stdout>", "</local-command-stderr>"].map { Array($0.utf16) }
    var parts: [String] = []
    var at = 0
    while let open = earliest(u, opens, from: at) {
      let from = open.index + open.length
      guard let close = earliest(u, closes, from: from) else { break }
      parts.append(JSText.trim(JSText.string(u[from..<close.index])))
      at = close.index + close.length
    }
    return parts.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  // MARK: Codex

  private func codexPush(_ line: JSONObject) -> [Int] {
    guard let p = line["payload"]?.object else { return [] }
    let at = timeOf(line)
    let type = line["type"]?.string
    if type == "session_meta" || type == "turn_context" {
      cwd = p["cwd"]?.string ?? cwd
      return []
    }
    if type == "event_msg" {
      guard p["type"]?.string == "turn_aborted" else { return [] }
      return [add(.system(ChatSystem(id: nextId("s"), at: at, text: localized("已中断", lang))))]
    }
    guard type == "response_item" else { return [] }
    switch p["type"]?.string {
    case "message": return codexMessage(p, at: at)
    case "reasoning":
      let summary = JSText.trim(
        (p["summary"]?.array ?? []).compactMap { $0.object.map { $0["text"]?.string ?? "" } }.joined(separator: "\n"))
      guard !summary.isEmpty else { return [] }
      return [add(.thinking(ChatThinking(id: nextId("k"), at: at, text: clip(summary, ChatLimits.thinking))))]
    case "function_call", "custom_tool_call": return codexCall(p, at: at)
    case "function_call_output", "custom_tool_call_output":
      guard let index = calls[p["call_id"]?.string ?? ""], case .tool(var tool) = items[index] else { return [] }
      let out = p["output"]?.string ?? textOfOutput(p["output"])
      let (failed, exit) = codexOutcome(out)
      tool.state = failed ? .error : .ok
      if !out.isEmpty { tool.output = TranscriptChat.tail(out, ChatLimits.output) }
      if let exit { tool.exit = exit }
      if let images = TranscriptChat.keptImagesOfContent(p["output"], keep: keep) { tool.images = images }
      items[index] = .tool(tool)
      return [index]
    case "image_generation_call":
      // A generated picture: base64 in `result` (the type is read from its bytes).
      let data = p["result"]?.string ?? ""
      let images = TranscriptChat.mediaTypeOfBase64(data).flatMap {
        TranscriptChat.keptImages([InlineImage(mediaType: $0, data: data)], keep: keep)
      }
      let prompt = JSText.string(JSText.collapseWhitespace((p["revised_prompt"]?.string ?? "").utf16))
      let tool = ChatTool(
        id: p["id"]?.string ?? nextId("u"), at: at, name: "ImageGeneration", arg: clip(prompt, ChatLimits.arg),
        state: p["status"]?.string == "failed" ? .error : .ok, images: images)
      return [add(.tool(tool))]
    default:
      return []
    }
  }

  private func codexMessage(_ p: JSONObject, at: Double) -> [Int] {
    let content = p["content"]?.array ?? []
    let text = JSText.trim(
      content.compactMap { b -> String? in
        guard let o = b.object, ["input_text", "output_text"].contains(o["type"]?.string ?? "") else { return nil }
        return o["text"]?.string
      }.joined(separator: "\n"))
    let role = p["role"]?.string
    if role == "assistant" {
      guard !text.isEmpty else { return [] }
      return [add(.text(ChatText(id: p["id"]?.string ?? nextId("t"), at: at, text: clip(text, ChatLimits.text))))]
    }
    guard role == "user", !codexContext.contains(where: text.jsStarts) else { return [] }
    let inputs = content.compactMap { b in b.object?["type"]?.string == "input_image" ? b.object : nil }
    if text.isEmpty && inputs.isEmpty { return [] }
    let inline = inputs.compactMap { TranscriptChat.inlineOfDataUrl($0["image_url"]) }
    let user = ChatUser(
      id: p["id"]?.string ?? nextId("m"), at: at, text: clip(text, ChatLimits.text), images: inputs.count,
      attachments: TranscriptChat.keptImages(inline, keep: keep))
    return [add(.user(user))]
  }

  private func codexCall(_ p: JSONObject, at: Double) -> [Int] {
    let name = p["name"]?.string ?? "tool"
    let args =
      p["type"]?.string == "function_call"
      ? codexArgs(p["arguments"]) : JSONObject([("input", .string(p["input"]?.string ?? ""))])
    let isShell = name == "exec_command" || name == "shell" || name == "local_shell"
    let command: String? =
      isShell
      ? (args["command"]?.array.map { $0.map(jsJoinPart).joined(separator: " ") }
        ?? args["cmd"]?.string ?? args["command"]?.string) : nil
    // update_plan: the task list, as the live session's `turn/plan/updated` shows it.
    let todos = name == "update_plan" ? TranscriptChat.todosOf(args["plan"]) : nil
    let label =
      isShell ? "Bash" : name == "apply_patch" ? "Edit" : todos != nil ? "Plan" : TranscriptChat.toolLabel(name)
    let arg =
      command.map { clip($0, ChatLimits.arg) } ?? todos.map { TranscriptChat.todosArg($0, lang: lang) }
      ?? TranscriptChat.toolArg(label, .object(args), cwd: cwd, lang: lang)
    let id = p["call_id"]?.string ?? nextId("u")
    let tool = ChatTool(
      id: id, at: at, name: label, arg: arg, state: .running,
      input: command.flatMap { $0.isEmpty ? nil : clip($0, ChatLimits.input) }, todos: todos)
    let index = add(.tool(tool))
    calls[id] = index
    return [index]
  }

  private func codexArgs(_ raw: OrderedJSON?) -> JSONObject {
    if let o = raw?.object { return o }
    guard let s = raw?.string else { return JSONObject() }
    return OrderedJSON.parse(s)?.object ?? JSONObject()
  }

  /// Whether a Codex tool output reports a failure, and the exit code when it gives one. A shell call's header (before
  /// `Output:`) carries its exit code (`Exit code: N`, `Process exited with code N`) or `Script failed`; only without
  /// one is the start of the text read.
  private func codexOutcome(_ out: String) -> (failed: Bool, exit: Int?) {
    let u = Array(out.utf16)
    let all = TranscriptChat.lines(u)
    let outputLine = Array("Output:".utf16)
    let headEnd = all.first { Array(u[$0]) == outputLine }?.lowerBound ?? u.count
    let head = Array(u[0..<headEnd])
    let headLines = TranscriptChat.lines(head).map { Array(head[$0]) }
    for line in headLines {
      for prefix in ["Exit code: ", "Process exited with code "] {
        let p = Array(prefix.utf16)
        guard line.starts(with: p) else { continue }
        var digits = line.dropFirst(p.count)
        let code = JSText.string(digits)
        if digits.first == 0x2D { digits = digits.dropFirst() }
        guard !digits.isEmpty, digits.allSatisfy(JSCheck.isDigit) else { continue }
        return (code != "0", TranscriptChat.jsInt(Double(code) ?? 0))
      }
    }
    if headLines.contains(Array("Script failed".utf16)) { return (true, nil) }
    if headLines.contains(where: { $0.starts(with: "Process running with session ID ".utf16) }) { return (false, nil) }
    let start = out.jsSlice(0, 80).asciiLowercased
    return (["aborted", "error", "failed"].contains { start.jsIncludes($0) }, nil)
  }

  private func textOfOutput(_ raw: OrderedJSON?) -> String {
    (raw?.array ?? []).compactMap { $0.object?["text"]?.string }.joined(separator: "\n")
  }
}

// MARK: - Text scanning (the TS regular expressions)

/// `new RegExp('<' + name + '>([^<]*)</' + name + '>').exec(text)?.[1]`.
private func tagged(_ text: String, _ name: String) -> String? {
  let u = Array(text.utf16)
  let open = Array("<\(name)>".utf16)
  let close = Array("</\(name)>".utf16)
  var at = 0
  while let start = find(u, open, from: at) {
    let from = start + open.count
    var end = from
    while end < u.count, u[end] != 0x3C { end += 1 }
    if u[end...].starts(with: close) { return JSText.string(u[from..<end]) }
    at = start + 1
  }
  return nil
}

/// `/"([^"]+)"/.exec(text)?.[1]`.
private func quoted(_ text: String) -> String? {
  let u = Array(text.utf16)
  var at = 0
  while let start = u[at...].firstIndex(of: 0x22) {
    guard let end = u[(start + 1)...].firstIndex(of: 0x22) else { return nil }
    if end > start + 1 { return JSText.string(u[(start + 1)..<end]) }
    at = end
  }
  return nil
}

private func find(_ u: [UInt16], _ needle: [UInt16], from: Int) -> Int? {
  guard !needle.isEmpty, u.count >= needle.count, from <= u.count - needle.count else { return nil }
  return (from...(u.count - needle.count)).first { u[$0..<$0 + needle.count].elementsEqual(needle) }
}

/// The first occurrence of any of `needles` from `from`.
private func earliest(_ u: [UInt16], _ needles: [[UInt16]], from: Int) -> (index: Int, length: Int)? {
  needles.compactMap { n in find(u, n, from: from).map { (index: $0, length: n.count) } }.min { $0.index < $1.index }
}

/// One element of `Array.prototype.join`: null as nothing, arrays joined with commas, objects as `[object Object]`.
private func jsJoinPart(_ value: OrderedJSON) -> String {
  switch value {
  case .null: ""
  case .bool(let b): b ? "true" : "false"
  case .number(let n): JSNumber.string(n)
  case .string(let s): s
  case .array(let a): a.map(jsJoinPart).joined(separator: ",")
  case .object: "[object Object]"
  }
}
