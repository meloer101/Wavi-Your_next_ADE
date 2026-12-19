// The GUI chat's pure view logic (PRD F23 / F25, Figma 147): port of src/renderer/gui/model.ts (feedBlocks' subtrees, runRowOf,
// runClock, foldsMessage, flightOf, slashQuery, slashGroups, pickCommand, modelFamilies,
// stepIndex), branches.ts (branchedChat) and image-zoom.ts. Replays Vectors/gui-feed.json
// (src/renderer/gui/gui-feed.vectors.test.ts).
import Foundation

/// Figma 90G′: the ‹ 1 / 2 › switch under an edited message.
public struct BranchSwitch: Hashable, Sendable {
  /// The message on the current branch the versions belong to.
  public var messageId: String
  /// 0-based; the current version is the last.
  public var index: Int
  public var count: Int

  public init(messageId: String, index: Int, count: Int) {
    self.messageId = messageId
    self.index = index
    self.count = count
  }
}

public struct BranchedChat: Hashable, Sendable {
  public var items: [ChatItem]
  /// By prompt id: the switch drawn under that message.
  public var switches: [String: BranchSwitch]
  /// Items from this index on are an earlier version's: nothing in them can be edited or rewound.
  public var readOnlyFrom: Int?
}

/// Figma 91: the run row at the end of a running turn — the step running now (nil: 思考中) and since when the turn runs.
public struct RunRow: Hashable, Sendable {
  public var tool: ChatTool?
  public var since: Double
}

public struct GuiPoint: Hashable, Sendable {
  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

/// Figma 98: how a message that just left the composer comes in.
public enum Flight: Hashable, Sendable {
  /// From where it lands back to where it left.
  case fly(dx: Double, dy: Double)
  case fade
}

/// Figma 59H: a group of the `/` menu — 命令, then Skills.
public struct SlashGroup: Hashable, Sendable {
  public var skills: Bool
  public var commands: [GuiCommand]
  /// The index of its first entry in the menu's order (commands, then skills).
  public var start: Int
}

public struct ModelVersion: Hashable, Sendable {
  public var value: String
  public var label: String
  /// The label's version number, [] when it has none.
  public var version: [Int]
}

/// Models that share a name apart from their version, newest first: `versions[0]` is what the family's row shows.
public struct ModelFamily: Hashable, Sendable {
  public var key: String
  public var name: String
  public var versions: [ModelVersion]
}

/// One tile of the model picker (PRD F23 v1.362): a family, the version it shows and picks, and whether it holds the
/// model in use.
public struct ModelTile: Hashable, Sendable {
  public var family: ModelFamily
  /// The model in use when it is this family's, else the newest.
  public var shown: ModelVersion
  public var picked: Bool
}

public enum GuiFeed {
  // MARK: - Blocks

  /// Tools that run a subagent: Claude's Agent / Task, a Codex collab call.
  public static func isSubagentTool(_ name: String) -> Bool { name == "Agent" || name == "Task" || name == "Subagent" }
  /// Claude's Workflow call (PRD F25): drawn as its run's card.
  public static func isWorkflowTool(_ name: String) -> Bool { name == "Workflow" }

  private static func parent(_ item: ChatItem) -> String? {
    switch item {
    case .text(let t): t.parent
    case .thinking(let t): t.parent
    case .tool(let t): t.parent
    default: nil
    }
  }

  /// The items left at the top of the feed, and each tool row's own items (`parent`) wherever that row is in the list;
  /// without their row in the list they stay at the top.
  public static func split(_ items: [ChatItem]) -> (top: [ChatItem], children: [String: [ChatItem]]) {
    var tools: Set<String> = []
    for case .tool(let tool) in items { tools.insert(tool.id) }
    var children: [String: [ChatItem]] = [:]
    var top: [ChatItem] = []
    for item in items {
      if let parent = parent(item), parent != item.id, tools.contains(parent) {
        children[parent, default: []].append(item)
      } else {
        top.append(item)
      }
    }
    return (top, children)
  }

  // MARK: - Versions

  /// branches.ts `branchedChat`: `viewing` is the version chosen per message (absent = the current one); the first
  /// message viewed earlier wins.
  public static func branchedChat(_ items: [ChatItem], branches: [GuiBranch], viewing: [String: Int]) -> BranchedChat {
    var byId: [String: GuiBranch] = [:]
    for branch in branches where byId[branch.messageId] == nil { byId[branch.messageId] = branch }
    var switches: [String: BranchSwitch] = [:]
    for (i, item) in items.enumerated() {
      guard case .user(let user) = item, let branch = byId[user.id] else { continue }
      let count = branch.older.count + 1
      let index = min(max(viewing[user.id] ?? count - 1, 0), count - 1)
      let at = BranchSwitch(messageId: user.id, index: index, count: count)
      if index == count - 1 {
        switches[user.id] = at
        continue
      }
      let version = branch.older[index]
      if let prompt = version.first(where: { if case .user = $0 { true } else { false } }) { switches[prompt.id] = at }
      return BranchedChat(items: Array(items[..<i]) + version, switches: switches, readOnlyFrom: i)
    }
    return BranchedChat(items: items, switches: switches, readOnlyFrom: nil)
  }

  // MARK: - The run row

  /// model.ts `runRowOf`: away while the agent writes, while a card waits for the user and when no turn runs. A
  /// subagent or a workflow opens where it is (the row reads 思考中 then).
  public static func runRow(
    items: [ChatItem], live: GuiLive?, busy: Bool, busySince: Double?, waiting: Bool
  ) -> RunRow? {
    if !busy || waiting || live?.kind == .text { return nil }
    var last: ChatItem?
    var sent = 0.0
    for item in items.reversed() {
      if case .user(let user) = item {
        sent = user.at
        break
      }
      if last == nil, parent(item) == nil { last = item }
    }
    var tool: ChatTool?
    if case .tool(let t)? = last, t.state == .running, !isSubagentTool(t.name), !isWorkflowTool(t.name) { tool = t }
    return RunRow(tool: tool, since: busySince ?? sent)
  }

  /// Figma 91D: tenths under a minute (`4.3s`), then `1m 05s`, then `1h 02m`.
  public static func runClock(_ ms: Double) -> String {
    let t = max(0, ms)
    if t < 60_000 { return String(format: "%.1fs", (t / 100).rounded(.down) / 10) }
    let s = Int((t / 1000).rounded(.down))
    if s < 3600 { return "\(s / 60)m \(pad(s % 60))s" }
    return "\(s / 3600)h \(pad((s / 60) % 60))m"
  }

  private static func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

  // MARK: - Your messages

  /// Figma 96A: lines of a long message of yours shown before 「展开」.
  public static let foldRows = 10

  /// Whether a message `height` tall opens folded to its first `rows` lines of `line`: only when that hides 3 lines or
  /// more. 0 (not laid out yet) never folds.
  public static func foldsMessage(height: Double, line: Double, rows: Int) -> Bool {
    line > 0 && height >= Double(rows + 3) * line - 1
  }

  /// Figma 98D: the most lines a sent message flies with; a longer one fades in where it lands.
  public static let flightRows = 6

  public static func flight(from: GuiPoint, to: GuiPoint, height: Double, line: Double, reduced: Bool) -> Flight {
    if reduced || line <= 0 || height <= 0 || height > Double(flightRows) * line + 1 { return .fade }
    return .fly(dx: from.x - to.x, dy: from.y - to.y)
  }

  // MARK: - The `/` menu

  /// What follows `/` while the draft is a command being typed (`/re`), else nil: the menu shows only then.
  public static func slashQuery(_ draft: String) -> String? {
    guard draft.hasPrefix("/") else { return nil }
    let rest = draft.dropFirst()
    // /^\/(\S*)$/: no whitespace after the slash (JS \s).
    if rest.utf16.contains(where: JSText.isWhitespace) { return nil }
    return String(rest)
  }

  public static func slashGroups(_ matches: [GuiCommand]) -> [SlashGroup] {
    let commands = matches.filter { $0.kind != .skill }
    let skills = matches.filter { $0.kind == .skill }
    var groups: [SlashGroup] = []
    if !commands.isEmpty { groups.append(SlashGroup(skills: false, commands: commands, start: 0)) }
    if !skills.isEmpty { groups.append(SlashGroup(skills: true, commands: skills, start: commands.count)) }
    return groups
  }

  /// The draft once a command is picked: `/name ` (its argument follows).
  public static func pickCommand(_ command: GuiCommand) -> String { "/\(command.name) " }

  /// Steps through a list of `length` items from `index` (wrapping); -1 = none highlighted yet.
  public static func stepIndex(_ index: Int, _ delta: Int, _ length: Int) -> Int {
    if length == 0 { return -1 }
    if index < 0 { return delta > 0 ? 0 : length - 1 }
    return ((index + delta) % length + length) % length
  }

  // MARK: - Pictures in Markdown

  /// One `![alt](src)` of a Markdown text, where it is written.
  public struct MarkdownImage: Hashable, Sendable {
    public let range: Range<String.Index>
    public let alt: String
    public let src: String
  }

  // model.ts `markdownImageSources`: a fenced block from its opening line to the closing one, and a picture with its
  // `<…>` src and optional title.
  private static let fence = try! NSRegularExpression(
    pattern: "^(```|~~~)[^\\n]*\\n[\\s\\S]*?^\\1[^\\n]*$", options: [.anchorsMatchLines])
  private static let picture = try! NSRegularExpression(
    pattern: #"!\[([^\]]*)\]\(\s*(<[^>]*>|[^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'))?\s*\)"#)
  private static let scheme = try! NSRegularExpression(
    pattern: "^[a-z][a-z0-9+.-]*:", options: [.caseInsensitive])
  private static let pictureFile = try! NSRegularExpression(
    pattern: #"\.(png|jpe?g|gif|webp)\z"#, options: [.caseInsensitive])

  /// Every `![alt](src)` of a text in order, code fences not taken out (a paragraph has none).
  public static func markdownImages(_ text: String) -> [MarkdownImage] {
    picture.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
      guard let range = Range(match.range, in: text), let alt = Range(match.range(at: 1), in: text),
        let src = Range(match.range(at: 2), in: text)
      else { return nil }
      var written = String(text[src])
      if written.hasPrefix("<") { written.removeFirst() }
      if written.hasSuffix(">") { written.removeLast() }
      return MarkdownImage(range: range, alt: String(text[alt]), src: written)
    }
  }

  /// The `![alt](src)` pictures of a Markdown text, outside code blocks, each `src` once (model.ts
  /// `markdownImageSources`).
  public static func markdownImageSources(_ text: String) -> [String] {
    let prose = fence.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    var found: [String] = []
    for image in markdownImages(prose) where !found.contains(image.src) { found.append(image.src) }
    return found
  }

  /// Whether a src names something other than a file (a web or data URL): never a picture of the chat's.
  public static func isRemoteImage(_ src: String) -> Bool {
    !src.lowercased().hasPrefix("file://") && matches(scheme, src)
  }

  /// The file a Markdown picture names (model.ts `markdownImagePath`): an absolute path, a `file://` URL, or a path
  /// relative to the session's folder, of a type the chat draws. Nil for anything else (a remote or data URL, another
  /// type, a relative path with no folder to read it against): those show as their alt text, nothing is loaded from the
  /// network.
  public static func markdownImagePath(_ src: String, cwd: String?) -> String? {
    var path: String
    if src.lowercased().hasPrefix("file://") {
      guard let url = URL(string: src) else { return nil }
      path = decoded(url.path(percentEncoded: true))
    } else if matches(scheme, src) {
      return nil
    } else {
      let plain = decoded(String(src.prefix { $0 != "?" && $0 != "#" }))
      if plain.hasPrefix("/") {
        path = plain
      } else if let cwd, !cwd.isEmpty, !plain.isEmpty {
        path = (cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd) + "/" + plain
      } else {
        return nil
      }
    }
    let normal = normalizedPath(path)
    return matches(pictureFile, normal) ? normal : nil
  }

  private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
    regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  /// decodeURIComponent, or the text as it is when it does not decode.
  private static func decoded(_ text: String) -> String { text.removingPercentEncoding ?? text }

  /// `a/./b/../c` → `/a/c`; always absolute.
  private static func normalizedPath(_ path: String) -> String {
    var out: [Substring] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: false) {
      if part.isEmpty || part == "." { continue }
      if part == ".." { _ = out.popLast() } else { out.append(part) }
    }
    return "/" + out.joined(separator: "/")
  }

  // MARK: - The model menu

  /// PRD F23 v1.362: past this many families the picker gets a search field and three columns of smaller tiles.
  public static let modelTilesBeforeSearch = 6

  /// PRD F23 v1.362: a tile per family, in the families' order; the family holding `picked` shows it, the others their
  /// newest. `query` (trimmed, case-insensitive) keeps the families whose name or any model's label contains it.
  public static func modelTiles(_ families: [ModelFamily], picked: String?, query: String = "") -> [ModelTile] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return families.compactMap { family in
      guard let newest = family.versions.first else { return nil }
      if !needle.isEmpty,
        !family.name.lowercased().contains(needle),
        !family.versions.contains(where: { $0.label.lowercased().contains(needle) })
      {
        return nil
      }
      let mine = family.versions.first { $0.value == picked }
      return ModelTile(family: family, shown: mine ?? newest, picked: mine != nil)
    }
  }

  /// A model's version as its tile and the version row write it ("5.5"); its label when it has no number.
  public static func modelNumber(_ version: ModelVersion) -> String {
    version.version.isEmpty ? version.label : version.version.map(String.init).joined(separator: ".")
  }

  /// Figma 103C / 147I: a model list grouped into families. The family is the label with its version number removed
  /// ("Opus 4.7" → "Opus", "GPT-5.5-Codex" → "GPT-Codex"; case-insensitive); a label with no number is its own family.
  /// Families keep the order of their first model; a family's versions go newest first.
  public static func modelFamilies(_ values: [(value: String, label: String)]) -> [ModelFamily] {
    var order: [String] = []
    var families: [String: (name: String, versions: [ModelVersion])] = [:]
    for (value, label) in values {
      let units = Array(label.utf16)
      let token = versionToken(units)
      var name = label
      var version: [Int] = []
      if let token {
        name = String(
          decoding: Array(units[..<token.whole.lowerBound]) + [0x20] + units[token.whole.upperBound...], as: UTF16.self)
        version = String(decoding: units[token.number], as: UTF16.self).split(separator: ".").map { Int($0) ?? 0 }
      }
      name = tidy(name)
      let key = name.lowercased()
      if families[key] == nil {
        order.append(key)
        families[key] = (name, [])
      }
      families[key]?.versions.append(ModelVersion(value: value, label: label, version: version))
    }
    return order.map { key in
      let family = families[key]!
      let sorted = family.versions.enumerated().sorted { a, b in
        let c = compare(b.element.version, a.element.version)
        return c != 0 ? c < 0 : a.offset < b.offset
      }
      return ModelFamily(key: key, name: family.name, versions: sorted.map(\.element))
    }
  }

  private static func compare(_ a: [Int], _ b: [Int]) -> Int {
    for i in 0..<max(a.count, b.count) {
      let diff = (i < a.count ? a[i] : -1) - (i < b.count ? b[i] : -1)
      if diff != 0 { return diff }
    }
    return 0
  }

  private static func isAlnum(_ u: UInt16) -> Bool {
    (0x30...0x39).contains(u) || (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u)
  }

  private static func isDigit(_ u: UInt16) -> Bool { (0x30...0x39).contains(u) }

  /// The first match of /(?<![A-Za-z0-9.])v?(\d{1,3}(?:\.\d+)*)(?![A-Za-z0-9])/i, with the regex's backtracking: the
  /// whole match and the number in it.
  private static func versionToken(_ u: [UInt16]) -> (whole: Range<Int>, number: Range<Int>)? {
    func ok(_ end: Int) -> Bool { end >= u.count || !isAlnum(u[end]) }
    /// Ends of `(?:\.\d+)*` from `p`, in the order a greedy match tries them.
    func groupEnds(_ p: Int) -> [Int] {
      var ends: [Int] = []
      if p + 1 < u.count, u[p] == 0x2E, isDigit(u[p + 1]) {
        var q = p + 1
        while q < u.count, isDigit(u[q]) { q += 1 }
        for end in stride(from: q, to: p + 1, by: -1) { ends += groupEnds(end) }
      }
      ends.append(p)
      return ends
    }
    for start in u.indices {
      if start > 0, isAlnum(u[start - 1]) || u[start - 1] == 0x2E { continue }
      // `v?` then a digit: at a v only the digits after it can follow (the digit itself cannot be a v).
      let numberStart = u[start] == 0x76 || u[start] == 0x56 ? start + 1 : start
      guard numberStart < u.count, isDigit(u[numberStart]) else { continue }
      var run = numberStart
      while run < u.count, run - numberStart < 3, isDigit(u[run]) { run += 1 }
      for end in stride(from: run, to: numberStart, by: -1) {
        if let found = groupEnds(end).first(where: ok) { return (start..<found, numberStart..<found) }
      }
    }
    return nil
  }

  /// .replace(/([-_ ])[-_ ]+/g, '$1').replace(/^[-_ ]+|[-_ ]+$/g, '')
  private static func tidy(_ text: String) -> String {
    func sep(_ c: Character) -> Bool { c == "-" || c == "_" || c == " " }
    var out = ""
    var last: Character?
    for c in text {
      if sep(c), let l = last, sep(l) { continue }
      out.append(c)
      last = c
    }
    // A collapsed run keeps its first character: "_ -" → "_", which the loop did by skipping all after the first.
    while let f = out.first, sep(f) { out.removeFirst() }
    while let l = out.last, sep(l) { out.removeLast() }
    return out
  }
}

// MARK: - The image preview

/// The image preview's view math (image-zoom.ts; PRD F23 v1.246, Figma 112G / 147E): the picture sits at the stage's
/// centre moved by an offset, drawn at a scale of its own size.
public enum ImageZoom {
  public struct Size: Hashable, Sendable {
    public var w: Double
    public var h: Double

    public init(w: Double, h: Double) {
      self.w = w
      self.h = h
    }
  }

  public static let minScale = 0.05
  public static let maxScale = 16.0
  /// One step of ⌘+ / ⌘− and the buttons.
  public static let step = 1.25
  /// A fitted picture keeps this much clear on each side.
  public static let fitMargin = GuiPoint(x: 72, y: 32)

  /// The scale that shows the whole picture inside the stage less the margin, never above 100 %.
  public static func fitScale(_ image: Size, _ stage: Size, margin: GuiPoint = fitMargin) -> Double {
    let w = stage.w - 2 * margin.x
    let h = stage.h - 2 * margin.y
    if image.w <= 0 || image.h <= 0 || w <= 0 || h <= 0 { return 1 }
    return min(1, w / image.w, h / image.h)
  }

  public static func clampScale(_ scale: Double) -> Double { min(maxScale, max(minScale, scale)) }

  /// The offset after scaling from `from` to `to` with the point `at` (from the stage's centre) kept under the cursor.
  public static func zoomOffset(_ offset: GuiPoint, from: Double, to: Double, at: GuiPoint) -> GuiPoint {
    let k = to / from
    return GuiPoint(x: at.x - (at.x - offset.x) * k, y: at.y - (at.y - offset.y) * k)
  }

  /// Keeps the picture from leaving the stage: smaller than the stage on an axis it is centred, larger it stops at its
  /// edges.
  public static func clampOffset(_ offset: GuiPoint, _ image: Size, _ scale: Double, _ stage: Size) -> GuiPoint {
    func limit(_ shown: Double, _ room: Double) -> Double { max(0, (shown - room) / 2) }
    let x = limit(image.w * scale, stage.w)
    let y = limit(image.h * scale, stage.h)
    return GuiPoint(x: min(x, max(-x, offset.x)), y: min(y, max(-y, offset.y)))
  }

  public static func canPan(_ image: Size, _ scale: Double, _ stage: Size) -> Bool {
    image.w * scale > stage.w + 0.5 || image.h * scale > stage.h + 0.5
  }

  /// The ratio as the bar writes it, in whole percent.
  public static func ratioLabel(_ scale: Double) -> String { "\(Int((scale * 100 + 0.5).rounded(.down)))%" }
}
