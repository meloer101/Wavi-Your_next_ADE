// A conversation as the chat draws it (PRD F22 / F23, Figma 45C, 49″): the items, their tool rows, diffs, task lists,
// links and kept pictures. Port of the types and helpers of src/shared/transcript-chat.ts; the transcript parser is
// ChatParser.swift. Lengths are UTF-16 units, as in JavaScript. Replayed against Vectors/transcript-chat.json.
import Foundation

public struct DiffHunk: Hashable, Sendable {
  /// A JSON number, as the TS keeps it (a structuredPatch's value is passed through).
  public var oldStart: Double
  public var newStart: Double
  /// ` ` / `+` / `-` prefixed, as git prints them.
  public var lines: [String]

  public init(oldStart: Double, newStart: Double, lines: [String]) {
    self.oldStart = oldStart
    self.newStart = newStart
    self.lines = lines
  }
}

public enum ToolState: String, Hashable, Sendable {
  case running, ok, error
}

/// One task of an agent's task list (Claude TodoWrite, Codex's plan, an ACP plan).
public struct ChatTodo: Hashable, Sendable {
  public var text: String
  public var status: TodoStatus

  public init(text: String, status: TodoStatus) {
    self.text = text
    self.status = status
  }
}

/// One file's change as the chat draws it: its hunks (capped), and the counts of the whole change.
public struct FileDiff: Hashable, Sendable {
  public var path: String
  public var hunks: [DiffHunk]
  public var added: Int
  public var removed: Int
  public var truncated: Bool

  public init(path: String, hunks: [DiffHunk], added: Int, removed: Int, truncated: Bool) {
    self.path = path
    self.hunks = hunks
    self.added = added
    self.removed = removed
    self.truncated = truncated
  }
}

/// A page a web search found.
public struct ChatLink: Hashable, Sendable {
  public var title: String
  public var url: String

  public init(title: String, url: String) {
    self.title = title
    self.url = url
  }
}

/// Your message.
public struct ChatUser: Hashable, Sendable {
  public var id: String
  public var at: Double
  public var text: String
  public var images: Int
  /// The pictures sent with it as local files (Figma 71A), when they are known.
  public var attachments: [String]?

  public init(id: String, at: Double, text: String, images: Int, attachments: [String]? = nil) {
    self.id = id
    self.at = at
    self.text = text
    self.images = images
    self.attachments = attachments
  }
}

/// The agent's words.
public struct ChatText: Hashable, Sendable {
  public var id: String
  public var at: Double
  public var text: String
  /// A subagent's words: the id of the Agent / Task call that started it (the live Claude stream only).
  public var parent: String?
  /// Pictures sent with these words, as local files, at most ChatLimits.images (Figma 112F).
  public var images: [String]?

  public init(id: String, at: Double, text: String, parent: String? = nil, images: [String]? = nil) {
    self.id = id
    self.at = at
    self.text = text
    self.parent = parent
    self.images = images
  }
}

public struct ChatThinking: Hashable, Sendable {
  public var id: String
  public var at: Double
  public var text: String
  public var ms: Double?
  public var parent: String?

  public init(id: String, at: Double, text: String, ms: Double? = nil, parent: String? = nil) {
    self.id = id
    self.at = at
    self.text = text
    self.ms = ms
    self.parent = parent
  }
}

/// A tool call's row.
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
  /// A shell call's whole command, line breaks kept (clipped at ChatLimits.input); `arg` is its one-line form.
  public var input: String?
  /// A shell call's exit code, when the agent reports one (Codex; Claude does not).
  public var exit: Int?
  /// Edit / Write; of a change to several files, the first file.
  public var diff: FileDiff?
  /// A change to more than one file (Codex fileChange, ACP): every file, `diff` being the first.
  public var files: [FileDiff]?
  /// A task list (Claude TodoWrite, Codex / ACP `Plan`): every task, as the agent last wrote it.
  public var todos: [ChatTodo]?
  /// How long a subagent ran.
  public var ms: Double?
  /// A web search's results, in order (Figma 90B): http(s) only, at most ChatLimits.links.
  public var links: [ChatLink]?
  /// Pictures the call returned, as local files (Figma 112F).
  public var images: [String]?

  public init(
    id: String, at: Double, parent: String? = nil, name: String, arg: String, state: ToolState, output: String? = nil,
    input: String? = nil, exit: Int? = nil, diff: FileDiff? = nil, files: [FileDiff]? = nil, todos: [ChatTodo]? = nil,
    ms: Double? = nil, links: [ChatLink]? = nil, images: [String]? = nil
  ) {
    self.id = id
    self.at = at
    self.parent = parent
    self.name = name
    self.arg = arg
    self.state = state
    self.output = output
    self.input = input
    self.exit = exit
    self.diff = diff
    self.files = files
    self.todos = todos
    self.ms = ms
    self.links = links
    self.images = images
  }
}

public struct ChatSystem: Hashable, Sendable {
  public var id: String
  public var at: Double
  public var text: String

  public init(id: String, at: Double, text: String) {
    self.id = id
    self.at = at
    self.text = text
  }
}

/// One item of a conversation (`ChatItem` of transcript-chat.ts; its `kind` is the case).
public enum ChatItem: Hashable, Sendable {
  case user(ChatUser)
  case text(ChatText)
  case thinking(ChatThinking)
  case tool(ChatTool)
  case system(ChatSystem)
  /// A line of a type the parser does not know: kept visible instead of breaking the conversation.
  case unknown(id: String, at: Double)

  public var id: String {
    switch self {
    case .user(let i): i.id
    case .text(let i): i.id
    case .thinking(let i): i.id
    case .tool(let i): i.id
    case .system(let i): i.id
    case .unknown(let id, _): id
    }
  }

  public var at: Double {
    switch self {
    case .user(let i): i.at
    case .text(let i): i.at
    case .thinking(let i): i.at
    case .tool(let i): i.at
    case .system(let i): i.at
    case .unknown(_, let at): at
    }
  }

  /// The TS `kind`: user / text / thinking / tool / system / unknown.
  public var kind: String {
    switch self {
    case .user: "user"
    case .text: "text"
    case .thinking: "thinking"
    case .tool: "tool"
    case .system: "system"
    case .unknown: "unknown"
    }
  }
}

/// `CHAT_LIMITS`, in UTF-16 units where a length.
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

/// Where a picture sent inline is kept as a file, for the chat to draw it (the host writes it; nil: not kept).
public typealias KeepImage = @Sendable (InlineImage) -> String?

// MARK: - Helpers

public enum TranscriptChat {
  /// `text.length > max ? text.slice(0, max) + '…' : text`.
  public static func clip(_ text: String, _ max: Int) -> String {
    text.jsLength > max ? text.jsSlice(0, max) + "…" : text
  }

  /// The end of a long output (what a command printed last matters most).
  public static func tail(_ text: String, _ max: Int) -> String {
    let length = text.jsLength
    return length > max ? "…" + text.jsSlice(length - max) : text
  }

  /// A path under the session's folder, shown relative to it.
  public static func rel(_ path: String, _ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return path }
    let slash = cwd.jsEnds(with: "/")
    guard path.jsStarts(with: slash ? cwd : cwd + "/") else { return path }
    return path.jsDropFirst(cwd.jsLength + (slash ? 0 : 1))
  }

  /// What follows a tool's name on its row (Figma 45C): `Bash pnpm test`, `Edit src/a.ts`.
  public static func toolArg(_ name: String, _ input: OrderedJSON?, cwd: String? = nil, lang: Lang) -> String {
    let v = input?.object ?? JSONObject()
    let path = v["file_path"]?.string ?? v["notebook_path"]?.string ?? v["path"]?.string
    let relPath = path.flatMap { $0.isEmpty ? nil : rel($0, cwd) }
    let arg: String?
    switch name {
    case "Bash": arg = v["command"]?.string
    case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit": arg = relPath
    case "Grep", "Glob": arg = v["pattern"]?.string
    case "WebFetch": arg = v["url"]?.string
    case "WebSearch": arg = v["query"]?.string
    case "Agent", "Task": arg = v["description"]?.string
    case "TodoWrite": arg = v["todos"]?.array.map { itemsLabel($0.count, lang) }
    default:
      arg =
        relPath
        ?? v.entries.lazy.compactMap { entry -> String? in
          guard let s = entry.value.string, !JSText.trim(s).isEmpty else { return nil }
          return s
        }.first
    }
    return clip(JSText.string(JSText.collapseWhitespace((arg ?? "").utf16)), ChatLimits.arg)
  }

  /// A task list as each agent writes it → tasks: Claude's `{ content, status }`, Codex's `{ step, status }`
  /// (`inProgress` from the app-server, `in_progress` in a rollout), ACP's `{ content, status }`. Entries without text
  /// are left out.
  public static func todosOf(_ raw: OrderedJSON?) -> [ChatTodo] {
    (raw?.array ?? []).compactMap { entry in
      guard let t = entry.object, let text = t["content"]?.string ?? t["step"]?.string, !JSText.trim(text).isEmpty
      else { return nil }
      let status: TodoStatus =
        switch t["status"]?.string {
        case "completed": .completed
        case "in_progress", "inProgress": .inProgress
        default: .pending
        }
      return ChatTodo(text: clip(text, ChatLimits.arg), status: status)
    }
  }

  /// A task list's row target: 「N 项」.
  public static func todosArg(_ todos: [ChatTodo], lang: Lang) -> String { itemsLabel(todos.count, lang) }

  static func itemsLabel(_ n: Int, _ lang: Lang) -> String { localized("\(n) 项", lang) }

  /// `mcp__server__tool` → `tool`; everything else as it is (`/^mcp__.+?__(.+)$/`).
  public static func toolLabel(_ name: String) -> String {
    let u = Array(name.utf16)
    let prefix = Array("mcp__".utf16)
    guard u.starts(with: prefix), !u.contains(where: isLineTerminator) else { return name }
    let rest = Array(u.dropFirst(prefix.count))
    var i = 1
    while i + 2 < rest.count {
      if rest[i] == 0x5F && rest[i + 1] == 0x5F { return JSText.string(rest[(i + 2)...]) }
      i += 1
    }
    return name
  }

  static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }

  /// A text's lines as a JavaScript regular expression with the `m` flag sees them (`^` / `$` at any line terminator).
  static func lines(_ u: [UInt16]) -> [Range<Int>] {
    var out: [Range<Int>] = []
    var start = 0
    for (i, unit) in u.enumerated() where isLineTerminator(unit) {
      out.append(start..<i)
      start = i + 1
    }
    out.append(start..<u.count)
    return out
  }

  /// The text blocks of a message's content, or the content itself when it is a string.
  static func textOfContent(_ content: OrderedJSON?) -> String {
    if let s = content?.string { return s }
    guard let blocks = content?.array else { return "" }
    return blocks.compactMap { b in
      guard let o = b.object, o["type"]?.string == "text" else { return nil }
      return o["text"]?.string
    }.joined(separator: "\n")
  }

  static func hunksOf(_ raw: OrderedJSON?) -> [DiffHunk] {
    (raw?.array ?? []).compactMap { h in
      guard let o = h.object, let lines = o["lines"]?.array else { return nil }
      return DiffHunk(
        oldStart: o["oldStart"]?.number ?? 0, newStart: o["newStart"]?.number ?? 0,
        lines: lines.compactMap(\.string))
    }
  }

  /// A JSON number as an Int (a non-integer is cut toward zero, an out-of-range one is 0).
  static func jsInt(_ n: Double) -> Int {
    n.isFinite && abs(n) < 9.2e18 ? Int(n) : 0
  }

  /// Files' hunks → the diffs the chat draws: each file's counts, their lines capped at `budget` all together (a long
  /// first file leaves the later ones their names and counts only).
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
          if l.utf16.first == 0x2B {
            added += 1
          } else if l.utf16.first == 0x2D {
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

  /// A unified diff (Codex's `fileChange.changes[].diff`, Pi's edit `details.patch`) → hunks with ` ` / `+` / `-` lines.
  public static func hunksOfUnifiedDiff(_ diff: String) -> [DiffHunk] {
    var hunks: [DiffHunk] = []
    for line in diff.jsSplit("\n") {
      if let head = hunkHead(line) {
        hunks.append(DiffHunk(oldStart: head.old, newStart: head.new, lines: []))
        continue
      }
      guard !hunks.isEmpty, let first = line.utf16.first, first != 0x5C else { continue }
      if first == 0x2B || first == 0x2D || first == 0x20 { hunks[hunks.count - 1].lines.append(line) }
    }
    return hunks
  }

  /// `/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/`.
  private static func hunkHead(_ line: String) -> (old: Double, new: Double)? {
    let u = Array(line.utf16)
    var i = 0
    func take(_ s: String) -> Bool {
      let p = Array(s.utf16)
      guard u.count - i >= p.count, Array(u[i..<i + p.count]) == p else { return false }
      i += p.count
      return true
    }
    func digits() -> Double? {
      let from = i
      while i < u.count, JSCheck.isDigit(u[i]) { i += 1 }
      guard i > from else { return nil }
      return Double(JSText.string(u[from..<i])) ?? 0
    }
    func optionalCount() {
      let at = i
      if take(","), digits() != nil { return }
      i = at
    }
    guard take("@@ -"), let old = digits() else { return nil }
    optionalCount()
    guard take(" +"), let new = digits() else { return nil }
    optionalCount()
    guard take(" @@") else { return nil }
    return (old, new)
  }

  /// A new file's whole text as one hunk of additions.
  public static func addedFile(_ text: String) -> DiffHunk {
    DiffHunk(oldStart: 0, newStart: 1, lines: withoutFinalNewline(text).jsSplit("\n").map { "+" + $0 })
  }

  /// `text.replace(/\n$/, '')`.
  static func withoutFinalNewline(_ text: String) -> String {
    text.utf16.last == 0x0A ? JSText.string(text.utf16.dropLast()) : text
  }

  static let diffContext = 3
  /// Above this many line pairs the diff is shown as a whole replacement (the table would be too big).
  static let diffMaxPairs = 4_000_000

  /// Old / new text → hunks with three lines of context (longest common subsequence of lines).
  public static func lineDiff(_ oldText: String, _ newText: String) -> [DiffHunk] {
    let a = oldText.isEmpty ? [] : withoutFinalNewline(oldText).jsSplit("\n")
    let b = newText.isEmpty ? [] : withoutFinalNewline(newText).jsSplit("\n")
    // Lines compared by their UTF-16 units, as JavaScript's `===` does (Swift's == would merge canonical equivalents).
    var ids: [[UInt16]: Int] = [:]
    func id(_ s: String) -> Int {
      let key = Array(s.utf16)
      if let known = ids[key] { return known }
      ids[key] = ids.count
      return ids.count - 1
    }
    let ai = a.map(id)
    let bi = b.map(id)
    struct Op {
      let op: String
      let line: String
      let oldNo: Int
      let newNo: Int
    }
    var ops: [Op] = []
    if a.count * b.count > diffMaxPairs {
      for (i, line) in a.enumerated() { ops.append(Op(op: "-", line: line, oldNo: i + 1, newNo: 1)) }
      for (i, line) in b.enumerated() { ops.append(Op(op: "+", line: line, oldNo: a.count + 1, newNo: i + 1)) }
    } else {
      let w = b.count + 1
      var lcs = [UInt32](repeating: 0, count: (a.count + 1) * w)
      var i = a.count - 1
      while i >= 0 {
        var j = b.count - 1
        while j >= 0 {
          lcs[i * w + j] =
            ai[i] == bi[j] ? lcs[(i + 1) * w + j + 1] + 1 : Swift.max(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
          j -= 1
        }
        i -= 1
      }
      i = 0
      var j = 0
      while i < a.count || j < b.count {
        if i < a.count && j < b.count && ai[i] == bi[j] {
          ops.append(Op(op: " ", line: a[i], oldNo: i + 1, newNo: j + 1))
          i += 1
          j += 1
        } else if i < a.count && (j >= b.count || lcs[(i + 1) * w + j] >= lcs[i * w + j + 1]) {
          // Removals before additions, as git prints them.
          ops.append(Op(op: "-", line: a[i], oldNo: i + 1, newNo: j + 1))
          i += 1
        } else {
          ops.append(Op(op: "+", line: b[j], oldNo: i + 1, newNo: j + 1))
          j += 1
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

  /// Edit / Write results → a diff the chat can draw, capped at ChatLimits.diffLines lines.
  public static func diffOf(_ result: OrderedJSON?, cwd: String? = nil) -> FileDiff? {
    guard let r = result?.object, let path = r["filePath"]?.string, !path.isEmpty else { return nil }
    var hunks = hunksOf(r["structuredPatch"])
    if hunks.isEmpty, r["type"]?.string == "create", let content = r["content"]?.string { hunks = [addedFile(content)] }
    return fileDiffs([(rel(path, cwd), hunks)]).first
  }

  // MARK: Pictures

  /// The kept files of a message's inline pictures, in order; nil when none was kept.
  public static func keptImages(_ images: [InlineImage], keep: KeepImage?) -> [String]? {
    guard let keep else { return nil }
    let paths = images.compactMap { keep($0) }
    return paths.isEmpty ? nil : paths
  }

  /// A `data:<type>;base64,<data>` URL's picture (how Codex keeps one), or nil.
  public static func inlineOfDataUrl(_ url: OrderedJSON?) -> InlineImage? {
    guard let s = url?.string else { return nil }
    let u = Array(s.utf16)
    let head = Array("data:".utf16)
    guard u.starts(with: head) else { return nil }
    var i = head.count
    let from = i
    // `[\w/+.-]+` then `;base64,`.
    let allowed = JSCheck.alnum(or: "_/+.-")
    while i < u.count, allowed(u[i]) { i += 1 }
    let marker = Array(";base64,".utf16)
    guard i > from, u.count - i >= marker.count, Array(u[i..<i + marker.count]) == marker else { return nil }
    return InlineImage(mediaType: JSText.string(u[from..<i]), data: JSText.string(u[(i + marker.count)...]))
  }

  /// One picture block as the agents write it: Claude `{ type: 'image', source: { type: 'base64', media_type, data } }`,
  /// MCP / Pi / ACP `{ type: 'image', data, mimeType }`, a Codex rollout `{ type: 'input_image', image_url: 'data:…' }`,
  /// a Codex dynamic tool `{ type: 'inputImage', imageUrl: 'data:…' }`. Nil for anything else (a remote URL is not
  /// fetched).
  public static func inlineOfBlock(_ block: OrderedJSON?) -> InlineImage? {
    guard let b = block?.object else { return nil }
    switch b["type"]?.string {
    case "image":
      if let source = b["source"]?.object {
        guard source["type"]?.string == "base64", let mediaType = source["media_type"]?.string,
          let data = source["data"]?.string
        else { return nil }
        return InlineImage(mediaType: mediaType, data: data)
      }
      guard let mediaType = b["mimeType"]?.string, let data = b["data"]?.string else { return nil }
      return InlineImage(mediaType: mediaType, data: data)
    case "input_image": return inlineOfDataUrl(b["image_url"])
    case "inputImage": return inlineOfDataUrl(b["imageUrl"])
    default: return nil
    }
  }

  /// The files of a content array's pictures (any shape `inlineOfBlock` reads), in order, at most ChatLimits.images;
  /// nil when none was kept.
  public static func keptImagesOfContent(_ content: OrderedJSON?, keep: KeepImage?) -> [String]? {
    guard let blocks = content?.array else { return nil }
    return keptImages(Array(blocks.compactMap(inlineOfBlock).prefix(ChatLimits.images)), keep: keep)
  }

  /// A picture file the agent names itself (Codex's image view / generation items): the path when it is a picture
  /// the chat draws, else nil.
  public static func imageFileOf(_ path: OrderedJSON?) -> String? {
    guard let s = path?.string, s.jsStarts(with: "/"), s.jsLength <= 4096 else { return nil }
    let lower = s.asciiLowercased
    let picture = [".png", ".jpg", ".jpeg", ".gif", ".webp"].contains { lower.jsEnds(with: $0) }
    return picture ? s : nil
  }

  /// The media type of base64 picture data from its first bytes (Codex's generated images carry no type); nil for a
  /// type the chat does not draw.
  public static func mediaTypeOfBase64(_ data: String) -> String? {
    if data.jsStarts(with: "iVBOR") { return "image/png" }
    if data.jsStarts(with: "/9j/") { return "image/jpeg" }
    if data.jsStarts(with: "R0lGOD") { return "image/gif" }
    if data.jsStarts(with: "UklGR") { return "image/webp" }
    return nil
  }
}

// MARK: - JSON (the TS shapes, undefined fields left out)

extension DiffHunk {
  public var json: OrderedJSON {
    .fields([
      ("oldStart", .number(oldStart)), ("newStart", .number(newStart)), ("lines", .strings(lines)),
    ])
  }
}

extension FileDiff {
  public var json: OrderedJSON {
    .fields([
      ("path", .string(path)), ("hunks", .array(hunks.map(\.json))), ("added", .number(Double(added))),
      ("removed", .number(Double(removed))), ("truncated", .bool(truncated)),
    ])
  }
}

extension ChatTodo {
  public var json: OrderedJSON { .fields([("text", .string(text)), ("status", .string(status.rawValue))]) }
}

extension ChatLink {
  public var json: OrderedJSON { .fields([("title", .string(title)), ("url", .string(url))]) }
}

extension ChatItem {
  public var json: OrderedJSON {
    func s(_ v: String?) -> OrderedJSON? { v.map(OrderedJSON.string) }
    func n(_ v: Double?) -> OrderedJSON? { v.map(OrderedJSON.number) }
    func list(_ v: [String]?) -> OrderedJSON? { v.map(OrderedJSON.strings) }
    let head: [(String, OrderedJSON?)] = [("kind", .string(kind)), ("id", .string(id)), ("at", .number(at))]
    switch self {
    case .user(let i):
      return .fields(
        head + [("text", .string(i.text)), ("images", .number(Double(i.images))), ("attachments", list(i.attachments))])
    case .text(let i):
      return .fields(head + [("text", .string(i.text)), ("parent", s(i.parent)), ("images", list(i.images))])
    case .thinking(let i):
      return .fields(head + [("text", .string(i.text)), ("ms", n(i.ms)), ("parent", s(i.parent))])
    case .tool(let i):
      return .fields(
        head + [
          ("parent", s(i.parent)), ("name", .string(i.name)), ("arg", .string(i.arg)),
          ("state", .string(i.state.rawValue)), ("output", s(i.output)), ("input", s(i.input)),
          ("exit", i.exit.map { .number(Double($0)) }), ("diff", i.diff?.json),
          ("files", i.files.map { .array($0.map(\.json)) }), ("todos", i.todos.map { .array($0.map(\.json)) }),
          ("ms", n(i.ms)), ("links", i.links.map { .array($0.map(\.json)) }), ("images", list(i.images)),
        ])
    case .system(let i):
      return .fields(head + [("text", .string(i.text))])
    case .unknown:
      return .fields(head)
    }
  }
}
