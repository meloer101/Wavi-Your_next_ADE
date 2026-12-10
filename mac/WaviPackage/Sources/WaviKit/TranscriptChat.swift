// The phone's chat view of a session (PRD F22, Figma 45C), read from the agent's own transcript line by line: Claude's
// JSONL in ~/.claude/projects, Codex's rollout (PRD §6.16). The port of src/shared/transcript-chat.ts; replayed
// against Vectors/transcript-chat.json. A line of a type not listed becomes an `unknown` item instead of breaking the
// conversation. Pure and incremental: a parser takes lines as they are appended.
import Foundation

public struct DiffHunk: Hashable, Sendable {
  public var oldStart: Double
  public var newStart: Double
  /// ` ` / `+` / `-` prefixed, as git prints them.
  public var lines: [String]

  public init(oldStart: Double, newStart: Double, lines: [String]) {
    self.oldStart = oldStart
    self.newStart = newStart
    self.lines = lines
  }

  public var json: OrderedJSON {
    .fields([("oldStart", .number(oldStart)), ("newStart", .number(newStart)), ("lines", .strings(lines))])
  }
}

public enum ToolState: String, Hashable, Sendable {
  case running, ok, error
}

/// One task of an agent's task list (Claude TodoWrite, Codex's plan, an ACP plan).
public struct ChatTodo: Hashable, Sendable {
  public enum Status: String, Hashable, Sendable {
    case pending
    case inProgress = "in_progress"
    case completed
  }

  public var text: String
  public var status: Status

  public var json: OrderedJSON { .fields([("text", .string(text)), ("status", .string(status.rawValue))]) }
}

/// One file's change as the chat draws it: its hunks (capped), and the counts of the whole change.
public struct FileDiff: Hashable, Sendable {
  public var path: String
  public var hunks: [DiffHunk]
  public var added: Int
  public var removed: Int
  public var truncated: Bool

  public var json: OrderedJSON {
    .fields([
      ("path", .string(path)), ("hunks", .array(hunks.map(\.json))), ("added", .number(Double(added))),
      ("removed", .number(Double(removed))), ("truncated", .bool(truncated)),
    ])
  }
}

/// A page a web search found.
public struct ChatLink: Hashable, Sendable {
  public var title: String
  public var url: String

  public var json: OrderedJSON { .fields([("title", .string(title)), ("url", .string(url))]) }
}

/// A tool call row.
public struct ChatTool: Hashable, Sendable {
  public var id: String
  public var at: Double
  /// A subagent's call: the id of the Agent / Task call that started it (the live Claude stream only).
  public var parent: String?
  public var name: String
  /// The one thing worth showing after the name: a command, a path, a pattern.
  public var arg: String
  public var state: ToolState
  /// Output (its end, when long).
  public var output: String?
  /// A shell call's whole command, line breaks kept (clipped at ChatLimits.input).
  public var input: String?
  /// A shell call's exit code, when the agent reports one (Codex).
  public var exit: Double?
  /// Edit / Write; of a change to several files, the first file.
  public var diff: FileDiff?
  /// A change to more than one file: every file, `diff` being the first.
  public var files: [FileDiff]?
  /// A task list: every task, as the agent last wrote it.
  public var todos: [ChatTodo]?
  /// How long a subagent ran.
  public var ms: Double?
  /// A web search's results, in order: http(s) only, at most ChatLimits.links.
  public var links: [ChatLink]?
  /// Pictures the call returned, as local files. Not on the phone.
  public var images: [String]?
}

public enum ChatItem: Hashable, Sendable {
  case user(id: String, at: Double, text: String, images: Int, attachments: [String]?)
  case text(id: String, at: Double, text: String, parent: String?, images: [String]?)
  case thinking(id: String, at: Double, text: String, ms: Double?, parent: String?)
  case tool(ChatTool)
  case system(id: String, at: Double, text: String)
  case unknown(id: String, at: Double)

  public var id: String {
    switch self {
    case .user(let id, _, _, _, _), .text(let id, _, _, _, _), .thinking(let id, _, _, _, _), .system(let id, _, _),
      .unknown(let id, _):
      id
    case .tool(let tool): tool.id
    }
  }

  /// The TS item as JSON (undefined fields left out).
  public var json: OrderedJSON {
    func str(_ s: String?) -> OrderedJSON? { s.map(OrderedJSON.string) }
    func num(_ n: Double?) -> OrderedJSON? { n.map(OrderedJSON.number) }
    switch self {
    case .user(let id, let at, let text, let images, let attachments):
      return .fields([
        ("kind", .string("user")), ("id", .string(id)), ("at", .number(at)), ("text", .string(text)),
        ("images", .number(Double(images))), ("attachments", attachments.map(OrderedJSON.strings)),
      ])
    case .text(let id, let at, let text, let parent, let images):
      return .fields([
        ("kind", .string("text")), ("id", .string(id)), ("at", .number(at)), ("text", .string(text)),
        ("parent", str(parent)), ("images", images.map(OrderedJSON.strings)),
      ])
    case .thinking(let id, let at, let text, let ms, let parent):
      return .fields([
        ("kind", .string("thinking")), ("id", .string(id)), ("at", .number(at)), ("text", .string(text)),
        ("ms", num(ms)), ("parent", str(parent)),
      ])
    case .tool(let t):
      return .fields([
        ("kind", .string("tool")), ("id", .string(t.id)), ("at", .number(t.at)), ("parent", str(t.parent)),
        ("name", .string(t.name)), ("arg", .string(t.arg)), ("state", .string(t.state.rawValue)),
        ("input", str(t.input)), ("todos", t.todos.map { .array($0.map(\.json)) }), ("output", str(t.output)),
        ("diff", t.diff?.json), ("files", t.files.map { .array($0.map(\.json)) }), ("exit", num(t.exit)),
        ("ms", num(t.ms)), ("links", t.links.map { .array($0.map(\.json)) }),
        ("images", t.images.map(OrderedJSON.strings)),
      ])
    case .system(let id, let at, let text):
      return .fields([("kind", .string("system")), ("id", .string(id)), ("at", .number(at)), ("text", .string(text))])
    case .unknown(let id, let at):
      return .fields([("kind", .string("unknown")), ("id", .string(id)), ("at", .number(at))])
    }
  }
}

public enum ChatLimits {
  public static let links = 20
  /// Pictures kept per tool or text item.
  public static let images = 8
  public static let text = 20_000
  public static let thinking = 4_000
  public static let output = 2_000
  public static let input = 2_000
  public static let arg = 300
  public static let diffLines = 400
}

/// A picture inside a message, as base64.
public struct InlineImage: Hashable, Sendable {
  public var mediaType: String
  public var data: String

  public init(mediaType: String, data: String) {
    self.mediaType = mediaType
    self.data = data
  }
}

/// Where a picture sent inline is kept as a file, for the chat to draw it (nil: not kept).
public typealias KeepImage = @Sendable (InlineImage) -> String?

public enum TranscriptChat {
  /// Claude line types that never show in the conversation (PRD §6.16).
  static let claudeSkip: Set<String> = [
    "attachment", "api-request", "api-request-blob", "api-request-shape", "atis-latch", "mode", "permission-mode",
    "last-prompt", "ai-title", "custom-title", "agent-name", "bridge-session", "queue-operation",
    "file-history-snapshot", "file-history-delta", "cost-state", "tools-used", "worktree-state", "frame-link",
    "relocated", "summary", "artifact-autoreact-ledger", "artifact-comment-monitor",
  ]

  /// `system` subtypes that are bookkeeping, not conversation.
  static let systemSkip: Set<String> = ["stop_hook_summary", "turn_duration"]

  static func clip(_ text: String, _ max: Int) -> String { text.jsLength > max ? text.jsSlice(0, max) + "…" : text }

  /// The end of a long output (what a command printed last matters most).
  static func tail(_ text: String, _ max: Int) -> String {
    text.jsLength > max ? "…" + text.jsSlice(text.jsLength - max) : text
  }

  static func timeOf(_ line: JSONObject, _ fallback: Double) -> Double {
    line["timestamp"]?.string.flatMap(JSDate.parse) ?? fallback
  }

  static func collapse(_ text: String) -> String { JSText.string(JSText.collapseWhitespace(text.utf16)) }

  // MARK: Labels

  static func itemsLabel(_ n: Int, _ lang: Lang) -> String {
    n == 1 ? localized("1 项", lang) : localized("\(String(n)) 项", lang)
  }

  /// A path under the session's folder, shown relative to it.
  public static func rel(_ path: String, _ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return path }
    let slash = cwd.jsEnds(with: "/")
    if path.jsStarts(with: slash ? cwd : cwd + "/") { return path.jsSlice(cwd.jsLength + (slash ? 0 : 1)) }
    return path
  }

  /// What follows a tool's name on its row (Figma 45C): `Bash pnpm test`, `Edit src/a.ts`.
  public static func toolArg(_ name: String, _ input: OrderedJSON?, cwd: String? = nil, lang: Lang) -> String {
    let v = input?.object ?? JSONObject()
    let path = v["file_path"]?.string ?? v["notebook_path"]?.string ?? v["path"]?.string
    var arg: String?
    switch name {
    case "Bash": arg = v["command"]?.string
    case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit": arg = path.map { rel($0, cwd) }
    case "Grep", "Glob": arg = v["pattern"]?.string
    case "WebFetch": arg = v["url"]?.string
    case "WebSearch": arg = v["query"]?.string
    case "Agent", "Task": arg = v["description"]?.string
    case "TodoWrite": arg = v["todos"]?.array.map { itemsLabel($0.count, lang) }
    default:
      arg =
        path.map { rel($0, cwd) }
        ?? v.entries.lazy.compactMap { $0.value.string }.first { !$0.jsTrimmed.isEmpty }
    }
    return clip(collapse(arg ?? ""), ChatLimits.arg)
  }

  /// A task list as each agent writes it → tasks; entries without text are left out.
  public static func todosOf(_ raw: OrderedJSON?) -> [ChatTodo] {
    (raw?.array ?? []).compactMap { item in
      guard let t = item.object, let text = t["content"]?.string ?? t["step"]?.string, !text.jsTrimmed.isEmpty else {
        return nil
      }
      let status: ChatTodo.Status =
        t["status"] == .string("completed")
        ? .completed
        : t["status"] == .string("in_progress") || t["status"] == .string("inProgress") ? .inProgress : .pending
      return ChatTodo(text: clip(text, ChatLimits.arg), status: status)
    }
  }

  /// A task list's row target: 「N 项」.
  public static func todosArg(_ todos: [ChatTodo], lang: Lang) -> String { itemsLabel(todos.count, lang) }

  static let mcpName = JSRegex("^mcp__.+?__(.+)$")

  /// `mcp__server__tool` → `tool`; everything else as it is.
  public static func toolLabel(_ name: String) -> String {
    guard name.jsStarts(with: "mcp__"), let m = mcpName.exec(name), let tool = m[1] else { return name }
    return tool
  }

  static func textOfContent(_ content: OrderedJSON?) -> String {
    if let s = content?.string { return s }
    guard let list = content?.array else { return "" }
    return list.compactMap { b -> String? in
      guard let o = b.object, o["type"] == .string("text") else { return nil }
      return o["text"]?.string
    }.joined(separator: "\n")
  }

  static func hunksOf(_ raw: OrderedJSON?) -> [DiffHunk] {
    (raw?.array ?? []).compactMap { h in
      guard let o = h.object, let lines = o["lines"]?.array else { return nil }
      return DiffHunk(
        oldStart: o["oldStart"]?.number ?? 0, newStart: o["newStart"]?.number ?? 0, lines: lines.compactMap(\.string))
    }
  }

  /// Files' hunks → the diffs the chat draws: each file's counts, their lines capped at `budget` all together.
  public static func fileDiffs(_ files: [(path: String, hunks: [DiffHunk])], budget: Int = ChatLimits.diffLines)
    -> [FileDiff]
  {
    var left = budget
    return files.map { file in
      var added = 0
      var removed = 0
      var truncated = false
      var kept: [DiffHunk] = []
      for h in file.hunks {
        for l in h.lines {
          if l.jsStarts(with: "+") {
            added += 1
          } else if l.jsStarts(with: "-") {
            removed += 1
          }
        }
        if left <= 0 {
          truncated = true
          continue
        }
        let lines = Array(h.lines.prefix(left))
        if lines.count < h.lines.count { truncated = true }
        left -= lines.count
        kept.append(DiffHunk(oldStart: h.oldStart, newStart: h.newStart, lines: lines))
      }
      return FileDiff(path: file.path, hunks: kept, added: added, removed: removed, truncated: truncated)
    }
  }

  static let hunkHead = JSRegex("^@@ -(\\d+)(?:,\\d+)? \\+(\\d+)(?:,\\d+)? @@")

  /// A unified diff → hunks with ` ` / `+` / `-` lines.
  public static func hunksOfUnifiedDiff(_ diff: String) -> [DiffHunk] {
    var hunks: [DiffHunk] = []
    for line in diff.jsSplit("\n") {
      if let head = hunkHead.exec(line) {
        hunks.append(
          DiffHunk(oldStart: JSNumber.parse(head[1] ?? ""), newStart: JSNumber.parse(head[2] ?? ""), lines: []))
        continue
      }
      guard !hunks.isEmpty, !line.jsStarts(with: "\\") else { continue }
      if line.jsStarts(with: "+") || line.jsStarts(with: "-") || line.jsStarts(with: " ") {
        hunks[hunks.count - 1].lines.append(line)
      }
    }
    return hunks
  }

  /// `text.replace(/\n$/, '')`.
  static func dropFinalNewline(_ text: String) -> String { text.jsEnds(with: "\n") ? text.jsSlice(0, -1) : text }

  /// A new file's whole text as one hunk of additions.
  public static func addedFile(_ text: String) -> DiffHunk {
    DiffHunk(oldStart: 0, newStart: 1, lines: dropFinalNewline(text).jsSplit("\n").map { "+" + $0 })
  }

  static let diffContext = 3
  /// Above this many line pairs the diff is shown as a whole replacement.
  static let diffMaxPairs = 4_000_000

  /// Old / new text → hunks with three lines of context (longest common subsequence of lines).
  public static func lineDiff(_ oldText: String, _ newText: String) -> [DiffHunk] {
    let a = oldText.isEmpty ? [] : dropFinalNewline(oldText).jsSplit("\n")
    let b = newText.isEmpty ? [] : dropFinalNewline(newText).jsSplit("\n")
    struct Op {
      var op: String
      var line: String
      var oldNo: Int
      var newNo: Int
    }
    var ops: [Op] = []
    if a.count * b.count > diffMaxPairs {
      for (i, line) in a.enumerated() { ops.append(Op(op: "-", line: line, oldNo: i + 1, newNo: 1)) }
      for (i, line) in b.enumerated() { ops.append(Op(op: "+", line: line, oldNo: a.count + 1, newNo: i + 1)) }
    } else {
      let ka = a.map(\.jsKey)
      let kb = b.map(\.jsKey)
      let w = b.count + 1
      var lcs = [UInt32](repeating: 0, count: (a.count + 1) * w)
      for i in stride(from: a.count - 1, through: 0, by: -1) {
        for j in stride(from: b.count - 1, through: 0, by: -1) {
          lcs[i * w + j] =
            ka[i] == kb[j] ? lcs[(i + 1) * w + j + 1] + 1 : Swift.max(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
        }
      }
      var i = 0
      var j = 0
      while i < a.count || j < b.count {
        if i < a.count && j < b.count && ka[i] == kb[j] {
          i += 1
          j += 1
          ops.append(Op(op: " ", line: a[i - 1], oldNo: i, newNo: j))
        } else if i < a.count && (j >= b.count || lcs[(i + 1) * w + j] >= lcs[i * w + j + 1]) {
          // Removals before additions, as git prints them.
          i += 1
          ops.append(Op(op: "-", line: a[i - 1], oldNo: i, newNo: j + 1))
        } else {
          j += 1
          ops.append(Op(op: "+", line: b[j - 1], oldNo: i + 1, newNo: j))
        }
      }
    }
    var hunks: [DiffHunk] = []
    var k = 0
    while k < ops.count {
      if ops[k].op == " " {
        k += 1
        continue
      }
      let from = Swift.max(0, k - diffContext)
      var to = k
      var quiet = 0
      while to < ops.count && quiet <= diffContext * 2 {
        quiet = ops[to].op == " " ? quiet + 1 : 0
        to += 1
      }
      let end = Swift.min(ops.count, to - Swift.max(0, quiet - diffContext))
      let slice = ops[from..<end]
      hunks.append(
        DiffHunk(
          oldStart: Double(slice.first!.oldNo), newStart: Double(slice.first!.newNo),
          lines: slice.map { $0.op + $0.line }))
      k = end
    }
    return hunks
  }

  /// Edit / Write results → a diff the phone can draw, capped at ChatLimits.diffLines lines.
  public static func diffOf(_ result: OrderedJSON?, cwd: String? = nil) -> FileDiff? {
    guard let r = result?.object, let path = r["filePath"]?.string, !path.isEmpty else { return nil }
    var hunks = hunksOf(r["structuredPatch"])
    if hunks.isEmpty && r["type"] == .string("create"), let content = r["content"]?.string {
      hunks = [addedFile(content)]
    }
    return fileDiffs([(rel(path, cwd), hunks)])[0]
  }

  static func outputOf(_ result: JSONObject?, _ block: JSONObject) -> String? {
    if let result, result["stdout"]?.string != nil || result["stderr"]?.string != nil {
      let out = [result["stdout"]?.string ?? "", result["stderr"]?.string ?? ""].filter { !$0.jsTrimmed.isEmpty }
        .joined(separator: "\n")
      return out.isEmpty ? nil : tail(out, ChatLimits.output)
    }
    let text = textOfContent(block["content"])
    return text.isEmpty ? nil : tail(text, ChatLimits.output)
  }

  static let linksLine = JSRegex("^Links: (\\[.*\\])$", multiline: true)

  /// A Claude WebSearch's results: the record's `results`, or the result text's `Links: [...]` line; http(s) only.
  static func webLinksOf(_ result: JSONObject?, _ block: JSONObject) -> [ChatLink]? {
    var raw: [OrderedJSON] = []
    if let result, let results = result["results"]?.array {
      raw = results.flatMap { $0.object?["content"]?.array ?? [] }
    } else if let line = linksLine.exec(textOfContent(block["content"]))?[1], let parsed = OrderedJSON.parse(line),
      let list = parsed.array
    {
      raw = list
    }
    let links = raw.compactMap { r -> ChatLink? in
      guard let o = r.object, let url = o["url"]?.string, !url.isEmpty, isHttp(url), url.jsLength <= 2048 else {
        return nil
      }
      let title = o["title"]?.string?.jsTrimmed ?? ""
      return ChatLink(title: clip(title.isEmpty ? url : title, ChatLimits.arg), url: url)
    }
    return links.isEmpty ? nil : Array(links.prefix(ChatLimits.links))
  }

  /// `/^https?:\/\//i`.
  static func isHttp(_ url: String) -> Bool {
    let lower = url.jsSlice(0, 8).asciiLowercased
    return lower.jsStarts(with: "http://") || lower.jsStarts(with: "https://")
  }

  static let commandName = JSRegex("<command-name>([^<]*)</command-name>")
  static let commandArgs = JSRegex("<command-args>([^<]*)</command-args>")

  static func startsLocalCommand(_ text: String, caveat: Bool) -> Bool {
    text.jsStarts(with: "<local-command-stdout>") || text.jsStarts(with: "<local-command-stderr>")
      || (caveat && text.jsStarts(with: "<local-command-caveat>"))
  }

  /// A slash command recorded as tags → `/clear` (nil: not one; '': markup only).
  static func commandText(_ text: String) -> String? {
    if let name = commandName.exec(text)?[1], !name.isEmpty {
      let args = commandArgs.exec(text)?[1]?.jsTrimmed ?? ""
      return args.isEmpty ? name : "\(name) \(args)"
    }
    if startsLocalCommand(text, caveat: true) { return "" }
    return nil
  }

  static let statusTag = JSRegex("<status>([^<]*)</status>")
  static let summaryTag = JSRegex("<summary>([^<]*)</summary>")
  static let quoted = JSRegex("\"([^\"]+)\"")

  /// Claude Code's report that a background task ended: one system line. nil: not a notification.
  static func taskNotice(_ text: String, _ lang: Lang) -> String? {
    guard text.jsStarts(with: "<task-notification>") else { return nil }
    let status = statusTag.exec(text)?[1]?.jsTrimmed ?? ""
    let name = quoted.exec(summaryTag.exec(text)?[1] ?? "")?[1]
    // Whole sentences in the catalog: the status words alone would be keys other screens may need differently.
    switch (status, name) {
    case ("completed", let name?): return localized("后台任务「\(name)」已完成", lang)
    case ("completed", nil): return localized("后台任务已完成", lang)
    case ("failed", let name?): return localized("后台任务「\(name)」失败", lang)
    case ("failed", nil): return localized("后台任务失败", lang)
    case ("stopped", let name?), ("killed", let name?): return localized("后台任务「\(name)」已停止", lang)
    case ("stopped", nil), ("killed", nil): return localized("后台任务已停止", lang)
    case (_, let name?): return localized("后台任务「\(name)」已结束", lang)
    case (_, nil): return localized("后台任务已结束", lang)
    }
  }

  static let localOutputParts = try! NSRegularExpression(
    pattern: "<local-command-(?:stdout|stderr)>([\\s\\S]*?)</local-command-(?:stdout|stderr)>")

  /// What a local command (/cost, /context, /model …) printed. nil: not a local command's output.
  static func localOutput(_ text: String) -> String? {
    guard startsLocalCommand(text, caveat: false) else { return nil }
    let ns = text as NSString
    let parts = localOutputParts.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
      ns.substring(with: $0.range(at: 1)).jsTrimmed
    }
    return parts.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  // MARK: Pictures

  /// The kept files of a message's inline pictures, in order; nil when none was kept.
  public static func keptImages(_ images: [InlineImage], _ keep: KeepImage?) -> [String]? {
    guard let keep else { return nil }
    let paths = images.compactMap(keep)
    return paths.isEmpty ? nil : paths
  }

  static let dataURL = JSRegex("^data:([A-Za-z0-9_/+.-]+);base64,")

  /// A `data:<type>;base64,<data>` URL's picture (how Codex keeps one), or nil.
  public static func inlineOfDataUrl(_ url: OrderedJSON?) -> InlineImage? {
    guard let url = url?.string, let m = dataURL.exec(url), let whole = m[0], let type = m[1] else { return nil }
    return InlineImage(mediaType: type, data: url.jsSlice(whole.jsLength))
  }

  /// One picture block as the agents write it; nil for anything else (a remote URL is not fetched).
  public static func inlineOfBlock(_ block: OrderedJSON) -> InlineImage? {
    guard let b = block.object else { return nil }
    switch b["type"]?.string {
    case "image":
      if let source = b["source"]?.object {
        guard source["type"] == .string("base64"), let type = source["media_type"]?.string,
          let data = source["data"]?.string
        else { return nil }
        return InlineImage(mediaType: type, data: data)
      }
      guard let type = b["mimeType"]?.string, let data = b["data"]?.string else { return nil }
      return InlineImage(mediaType: type, data: data)
    case "input_image": return inlineOfDataUrl(b["image_url"])
    case "inputImage": return inlineOfDataUrl(b["imageUrl"])
    default: return nil
    }
  }

  /// The files of a content array's pictures, in order, at most ChatLimits.images; nil when none was kept.
  public static func keptImagesOfContent(_ content: OrderedJSON?, _ keep: KeepImage?) -> [String]? {
    guard let list = content?.array else { return nil }
    return keptImages(Array(list.compactMap(inlineOfBlock).prefix(ChatLimits.images)), keep)
  }

  static let imageFile = JSRegex("\\.(png|jpe?g|gif|webp)$", ignoreCase: true)

  /// A picture file the agent names itself: the path when it is a picture the chat draws, else nil.
  public static func imageFileOf(_ path: OrderedJSON?) -> String? {
    guard let p = path?.string, p.jsStarts(with: "/"), p.jsLength <= 4096, imageFile.test(p) else { return nil }
    return p
  }

  /// The media type of base64 picture data from its first bytes; nil for a type the chat does not draw.
  public static func mediaTypeOfBase64(_ data: String) -> String? {
    if data.jsStarts(with: "iVBOR") { return "image/png" }
    if data.jsStarts(with: "/9j/") { return "image/jpeg" }
    if data.jsStarts(with: "R0lGOD") { return "image/gif" }
    if data.jsStarts(with: "UklGR") { return "image/webp" }
    return nil
  }

  /// Claude's `image` blocks with base64 data.
  static func claudeImages(_ content: OrderedJSON?) -> [InlineImage] {
    (content?.array ?? []).compactMap { block in
      guard let b = block.object, b["type"] == .string("image"), let source = b["source"]?.object,
        source["type"] == .string("base64"), let type = source["media_type"]?.string, let data = source["data"]?.string
      else { return nil }
      return InlineImage(mediaType: type, data: data)
    }
  }

  // MARK: Codex

  /// Whether a Codex tool output reports a failure, and the exit code when it gives one.
  static func codexOutcome(_ out: String) -> (failed: Bool, exit: Double?) {
    let head = outputLine.firstRange(out).map { out.jsSlice(0, $0.location) } ?? out
    if let code = exitLine.exec(head)?[1] { return (code != "0", JSNumber.parse(code)) }
    if scriptFailed.test(head) { return (true, nil) }
    if processRunning.test(head) { return (false, nil) }
    return (failureWord.test(out.jsSlice(0, 80)), nil)
  }

  static let outputLine = JSRegex("^Output:$", multiline: true)
  static let exitLine = JSRegex("^(?:Exit code: |Process exited with code )(-?\\d+)$", multiline: true)
  static let scriptFailed = JSRegex("^Script failed$", multiline: true)
  static let processRunning = JSRegex("^Process running with session ID ", multiline: true)
  static let failureWord = JSRegex("aborted|error|failed", ignoreCase: true)
  /// Codex's own context it puts in user messages: not something the user typed.
  static let codexContext = JSRegex(
    "^\\s*<(environment_context|user_instructions|permissions instructions|turn_aborted)>")

  static func textOfOutput(_ raw: OrderedJSON?) -> String {
    (raw?.array ?? []).compactMap { $0.object?["text"]?.string }.joined(separator: "\n")
  }

  /// `array.join(' ')`: null elements empty, the rest as `String(x)` prints them.
  static func joined(_ list: [OrderedJSON], _ separator: String) -> String {
    list.map(jsString).joined(separator: separator)
  }

  static func jsString(_ v: OrderedJSON) -> String {
    switch v {
    case .null: ""
    case .bool(let b): b ? "true" : "false"
    case .number(let n): n.isFinite ? JSNumber.string(n) : "null"
    case .string(let s): s
    case .array(let a): joined(a, ",")
    case .object: "[object Object]"
    }
  }
}

/// A parser for one session's transcript: feed it the lines as they are appended.
public struct ChatParser: Sendable {
  public enum Format: Sendable {
    case claude, codex
  }

  public let format: Format
  public private(set) var items: [ChatItem] = []
  let lang: Lang
  let now: @Sendable () -> Double
  let keep: KeepImage?
  private var tools: [[UInt16]: Int] = [:]
  private var seq = 0
  private var cwd: String?

  /// `agent` picks the format (Claude's JSONL for `.claude`, Codex's rollout otherwise); `keep` keeps inline pictures.
  public init(
    agent: CliAgent, lang: Lang, now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 },
    keep: KeepImage? = nil
  ) {
    format = agent == .claude ? .claude : .codex
    self.lang = lang
    self.now = now
    self.keep = keep
  }

  private mutating func nextId(_ prefix: String) -> String {
    defer { seq += 1 }
    return "\(prefix)\(seq)"
  }

  private mutating func add(_ item: ChatItem) -> Int {
    items.append(item)
    return items.count - 1
  }

  /// Parses one appended line; returns the indexes of items it added or changed.
  public mutating func push(_ raw: String) -> [Int] {
    format == .claude ? pushClaude(raw) : pushCodex(raw)
  }

  private typealias T = TranscriptChat

  private mutating func pushClaude(_ raw: String) -> [Int] {
    guard !raw.jsTrimmed.isEmpty, let parsed = OrderedJSON.parse(raw), let line = parsed.object,
      let type = line["type"]?.string
    else { return [] }
    if T.claudeSkip.contains(type) { return [] }
    // A subagent's own lines: under the Agent / Task call the live stream names; a transcript file's stay out.
    let sidechain = line["isSidechain"] == .bool(true)
    let parent = sidechain ? line["parentToolUseId"]?.string.flatMap { $0.isEmpty ? nil : $0 } : nil
    if sidechain && parent == nil { return [] }
    let at = T.timeOf(line, now())
    let cwd = line["cwd"]?.string
    let message = line["message"]?.object
    var changed: [Int] = []

    if type == "assistant", let message {
      var lastText: Int?
      for block in message["content"]?.array ?? [] {
        guard let b = block.object else { continue }
        let kind = b["type"]?.string
        if kind == "text", let text = b["text"]?.string, !text.jsTrimmed.isEmpty {
          lastText = add(
            .text(id: nextId("t"), at: at, text: T.clip(text, ChatLimits.text), parent: parent, images: nil))
          changed.append(lastText!)
        } else if kind == "image" {
          guard let images = T.keptImagesOfContent(.array([block]), keep) else { continue }
          if let index = lastText, case .text(let id, let at, let text, let p, let had) = items[index] {
            items[index] = .text(
              id: id, at: at, text: text, parent: p, images: Array(((had ?? []) + images).prefix(ChatLimits.images)))
          } else {
            lastText = add(.text(id: nextId("t"), at: at, text: "", parent: parent, images: images))
            changed.append(lastText!)
          }
        } else if kind == "thinking", let thinking = b["thinking"]?.string, !thinking.jsTrimmed.isEmpty {
          let ms = line["thinkingDurationMs"]?.number
          changed.append(
            add(
              .thinking(id: nextId("k"), at: at, text: T.clip(thinking, ChatLimits.thinking), ms: ms, parent: parent)))
        } else if kind == "tool_use", let name = b["name"]?.string {
          let id = b["id"]?.string ?? nextId("u")
          let input = b["input"]?.object
          let command = name == "Bash" ? input?["command"]?.string : nil
          let todos = name == "TodoWrite" && input != nil ? T.todosOf(input?["todos"]) : nil
          let tool = ChatTool(
            id: id, at: at, parent: parent, name: T.toolLabel(name),
            arg: todos.map { T.todosArg($0, lang: lang) } ?? T.toolArg(name, b["input"], cwd: cwd, lang: lang),
            state: .running, input: command.flatMap { $0.isEmpty ? nil : T.clip($0, ChatLimits.input) }, todos: todos)
          let index = add(.tool(tool))
          tools[id.jsKey] = index
          changed.append(index)
        }
      }
      return changed
    }

    if type == "user", let message {
      if line["isMeta"] == .bool(true) || line["isCompactSummary"] == .bool(true) { return [] }
      let content = message["content"]
      if let list = content?.array, list.contains(where: { $0.object?["type"] == .string("tool_result") }) {
        let result = line["toolUseResult"]?.object
        for block in list {
          guard let b = block.object, b["type"] == .string("tool_result"),
            let index = tools[(b["tool_use_id"]?.string ?? "").jsKey], case .tool(var tool) = items[index]
          else { continue }
          let output = T.outputOf(result, b)
          let diff =
            ["Edit", "MultiEdit", "Write"].contains(tool.name) ? T.diffOf(line["toolUseResult"], cwd: cwd) : nil
          let ms = tool.name == "Agent" || tool.name == "Task" ? result?["totalDurationMs"]?.number : nil
          let links = tool.name == "WebSearch" ? T.webLinksOf(result, b) : nil
          let images = T.keptImagesOfContent(b["content"], keep)
          tool.state = b["is_error"] == .bool(true) ? .error : .ok
          if let output { tool.output = output }
          if let diff { tool.diff = diff }
          if let ms { tool.ms = ms }
          if let links { tool.links = links }
          if let images { tool.images = images }
          items[index] = .tool(tool)
          changed.append(index)
        }
        return changed
      }
      // The prompt a subagent gets: its Agent call says it already.
      if parent != nil { return [] }
      let text = T.textOfContent(content).jsTrimmed
      let images = content?.array?.filter { $0.object?["type"] == .string("image") }.count ?? 0
      if let notice = T.taskNotice(text, lang) {
        return [add(.system(id: nextId("s"), at: at, text: T.clip(notice, 300)))]
      }
      if let output = T.localOutput(text) {
        return output.isEmpty
          ? [] : [add(.text(id: nextId("t"), at: at, text: T.clip(output, ChatLimits.text), parent: nil, images: nil))]
      }
      if let command = T.commandText(text) {
        // The user typed it: it is their message, like any other prompt.
        guard !command.isEmpty else { return [] }
        let id = line["uuid"]?.string ?? nextId("m")
        return [add(.user(id: id, at: at, text: T.clip(command, ChatLimits.text), images: 0, attachments: nil))]
      }
      if text.jsStarts(with: "[Request interrupted by user") {
        return [add(.system(id: nextId("s"), at: at, text: localized("已中断", lang)))]
      }
      if text.isEmpty && images == 0 { return [] }
      let attachments = images > 0 ? T.keptImages(T.claudeImages(content), keep) : nil
      let id = line["uuid"]?.string ?? nextId("m")
      return [
        add(.user(id: id, at: at, text: T.clip(text, ChatLimits.text), images: images, attachments: attachments))
      ]
    }

    // Nothing else of a subagent's shows.
    if parent != nil { return [] }

    if type == "system" {
      let subtype = line["subtype"]?.string ?? ""
      if T.systemSkip.contains(subtype) { return [] }
      if subtype == "compact_boundary" {
        return [add(.system(id: nextId("s"), at: at, text: localized("对话已压缩", lang)))]
      }
      let content = line["content"]?.string.flatMap { $0.isEmpty ? nil : $0 }
      if subtype == "api_error" {
        return [
          add(.system(id: nextId("s"), at: at, text: content.map { T.clip($0, 300) } ?? localized("API 出错", lang)))
        ]
      }
      if let content, ["local_command", "informational", "away_summary"].contains(subtype) {
        if let output = T.localOutput(content) {
          return output.isEmpty
            ? []
            : [add(.text(id: nextId("t"), at: at, text: T.clip(output, ChatLimits.text), parent: nil, images: nil))]
        }
        let command = T.commandText(content)
        if command == "" { return [] }
        if let command {
          let id = line["uuid"]?.string ?? nextId("m")
          return [add(.user(id: id, at: at, text: T.clip(command, ChatLimits.text), images: 0, attachments: nil))]
        }
        return [add(.system(id: nextId("s"), at: at, text: T.clip(content, 500)))]
      }
      return []
    }

    return [add(.unknown(id: nextId("x"), at: at))]
  }

  private static func codexArgs(_ raw: OrderedJSON?) -> JSONObject {
    if let o = raw?.object { return o }
    guard let s = raw?.string else { return JSONObject() }
    return OrderedJSON.parse(s)?.object ?? JSONObject()
  }

  private mutating func pushCodex(_ raw: String) -> [Int] {
    guard !raw.jsTrimmed.isEmpty, let parsed = OrderedJSON.parse(raw), let line = parsed.object,
      let p = line["payload"]?.object
    else { return [] }
    let at = T.timeOf(line, now())
    let type = line["type"]?.string
    if type == "session_meta" || type == "turn_context" {
      cwd = p["cwd"]?.string ?? cwd
      return []
    }
    if type == "event_msg" {
      if p["type"] == .string("turn_aborted") {
        return [add(.system(id: nextId("s"), at: at, text: localized("已中断", lang)))]
      }
      return []
    }
    guard type == "response_item" else { return [] }
    switch p["type"]?.string {
    case "message":
      let content = p["content"]?.array ?? []
      let text = content.compactMap { b -> String? in
        guard let o = b.object, o["type"] == .string("input_text") || o["type"] == .string("output_text") else {
          return nil
        }
        return o["text"]?.string
      }.joined(separator: "\n").jsTrimmed
      if p["role"] == .string("assistant") {
        return text.isEmpty
          ? []
          : [
            add(
              .text(
                id: p["id"]?.string ?? nextId("t"), at: at, text: T.clip(text, ChatLimits.text), parent: nil,
                images: nil
              ))
          ]
      }
      guard p["role"] == .string("user"), !T.codexContext.test(text) else { return [] }
      let inputs = content.filter { $0.object?["type"] == .string("input_image") }
      if text.isEmpty && inputs.isEmpty { return [] }
      let inline = inputs.compactMap { T.inlineOfDataUrl($0.object?["image_url"]) }
      let attachments = T.keptImages(inline, keep)
      let id = p["id"]?.string ?? nextId("m")
      return [
        add(.user(id: id, at: at, text: T.clip(text, ChatLimits.text), images: inputs.count, attachments: attachments))
      ]
    case "reasoning":
      let summary =
        (p["summary"]?.array ?? []).compactMap { $0.object }.map { $0["text"]?.string ?? "" }.joined(separator: "\n")
        .jsTrimmed
      return summary.isEmpty
        ? []
        : [add(.thinking(id: nextId("k"), at: at, text: T.clip(summary, ChatLimits.thinking), ms: nil, parent: nil))]
    case "function_call", "custom_tool_call":
      let name = p["name"]?.string ?? "tool"
      let args: JSONObject =
        p["type"] == .string("function_call")
        ? Self.codexArgs(p["arguments"]) : JSONObject([("input", .string(p["input"]?.string ?? ""))])
      let isShell = name == "exec_command" || name == "shell" || name == "local_shell"
      var command: String?
      if isShell {
        if let list = args["command"]?.array {
          command = T.joined(list, " ")
        } else {
          command = args["cmd"]?.string ?? args["command"]?.string
        }
      }
      // update_plan: the task list, as the live session's `turn/plan/updated` shows it.
      let todos = name == "update_plan" ? T.todosOf(args["plan"]) : nil
      let label = isShell ? "Bash" : name == "apply_patch" ? "Edit" : todos != nil ? "Plan" : T.toolLabel(name)
      let arg =
        command.map { T.clip($0, ChatLimits.arg) } ?? todos.map { T.todosArg($0, lang: lang) }
        ?? T.toolArg(label, .object(args), cwd: cwd, lang: lang)
      let id = p["call_id"]?.string ?? nextId("u")
      let index = add(
        .tool(
          ChatTool(
            id: id, at: at, name: label, arg: arg, state: .running,
            input: command.flatMap { $0.isEmpty ? nil : T.clip($0, ChatLimits.input) }, todos: todos)))
      tools[id.jsKey] = index
      return [index]
    case "function_call_output", "custom_tool_call_output":
      guard let index = tools[(p["call_id"]?.string ?? "").jsKey], case .tool(var tool) = items[index] else {
        return []
      }
      let out = p["output"]?.string ?? T.textOfOutput(p["output"])
      let outcome = T.codexOutcome(out)
      let images = T.keptImagesOfContent(p["output"], keep)
      tool.state = outcome.failed ? .error : .ok
      if !out.isEmpty { tool.output = T.tail(out, ChatLimits.output) }
      if let exit = outcome.exit { tool.exit = exit }
      if let images { tool.images = images }
      items[index] = .tool(tool)
      return [index]
    case "image_generation_call":
      // A generated picture: base64 in `result` (the type is read from its bytes).
      let data = p["result"]?.string ?? ""
      let images = T.mediaTypeOfBase64(data).flatMap { T.keptImages([InlineImage(mediaType: $0, data: data)], keep) }
      let prompt = T.collapse(p["revised_prompt"]?.string ?? "")
      return [
        add(
          .tool(
            ChatTool(
              id: p["id"]?.string ?? nextId("u"), at: at, name: "ImageGeneration", arg: T.clip(prompt, ChatLimits.arg),
              state: p["status"] == .string("failed") ? .error : .ok, images: images)))
      ]
    default:
      return []
    }
  }
}
