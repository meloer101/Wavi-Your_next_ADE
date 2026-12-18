// The chat's Markdown at block level (PRD F23, Figma 147; src/renderer/gui/ChatMarkdown.tsx draws GitHub Markdown with
// react-markdown): headings, paragraphs, fenced code with its language, lists (ordered, task items, nested by indent),
// quotes, tables and rules; GitHub's alerts (`> [!NOTE]`) and Claude Code's `★ Insight ───` blocks as callouts (PRD
// v1.351, as T3 Code draws them). Inline styles stay in each block's text, for the app's inline Markdown. And the composer's
// Markdown input (src/renderer/gui/ComposerEditor.tsx, a rich editor there): a list goes on to its next item, a code fence
// keeps ⏎ a newline. Pure.

public enum ChatMarkdownBlock: Hashable, Sendable {
  case heading(level: Int, text: String)
  case paragraph(String)
  /// `language` as written after the fence (lower case), nil without one.
  case code(language: String?, code: String)
  case list(ordered: Bool, items: [ChatMarkdownItem])
  case quote([ChatMarkdownBlock])
  case table(header: [String], alignments: [ChatMarkdownAlignment], rows: [[String]])
  case rule
  /// A GitHub alert (a quote whose first line is `[!NOTE]` …) or an Insight block (from a `★ Insight ───` line to a
  /// `───` line, either in backticks or not; one not closed yet runs to the end), with the blocks inside it.
  case callout(ChatCallout, [ChatMarkdownBlock])
}

/// The kinds of callout: GitHub's five alerts and Claude Code's Insight (its explanatory output style).
public enum ChatCallout: String, Hashable, Sendable, CaseIterable {
  case note, tip, important, warning, caution, insight
}

public struct ChatMarkdownItem: Hashable, Sendable {
  /// The number written before it in an ordered list; nil in a bulleted one.
  public var number: Int?
  /// A task item's box (`- [x]`); nil for a plain item.
  public var checked: Bool?
  public var text: String
  /// Indent level under the list's first item (0 at the top).
  public var depth: Int
}

public enum ChatMarkdownAlignment: String, Hashable, Sendable { case leading, center, trailing }

public enum ChatMarkdown {
  /// The blocks of `text`, top to bottom.
  public static func blocks(_ text: String) -> [ChatMarkdownBlock] {
    var parser = Parser(lines: text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"))
    return parser.parse()
  }

  private struct Parser {
    let lines: [String]
    var i = 0

    mutating func parse() -> [ChatMarkdownBlock] {
      var out: [ChatMarkdownBlock] = []
      var paragraph: [String] = []
      func flush() {
        if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))) }
        paragraph = []
      }
      while i < lines.count {
        let line = lines[i]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
          flush()
          i += 1
        } else if let fence = ChatMarkdown.fence(line) {
          flush()
          out.append(code(fence))
        } else if let heading = ChatMarkdown.heading(trimmed) {
          flush()
          out.append(heading)
          i += 1
        } else if ChatMarkdown.isInsightOpen(line) {
          flush()
          i += 1
          var inner: [String] = []
          var fenced = false
          while i < lines.count {
            // A `───` line inside a code fence of the block is code, not its end.
            if !fenced, ChatMarkdown.isInsightClose(lines[i]) {
              i += 1
              break
            }
            if ChatMarkdown.fence(lines[i]) != nil { fenced.toggle() }
            inner.append(lines[i])
            i += 1
          }
          out.append(.callout(.insight, ChatMarkdown.blocks(inner.joined(separator: "\n"))))
        } else if ChatMarkdown.isRule(trimmed) {
          flush()
          out.append(.rule)
          i += 1
        } else if trimmed.hasPrefix(">") {
          flush()
          var quoted: [String] = []
          while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix(">") else { break }
            var rest = t.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
            quoted.append(String(rest))
            i += 1
          }
          if let first = quoted.first, let kind = ChatMarkdown.alert(first) {
            out.append(.callout(kind, ChatMarkdown.blocks(quoted.dropFirst().joined(separator: "\n"))))
          } else {
            out.append(.quote(ChatMarkdown.blocks(quoted.joined(separator: "\n"))))
          }
        } else if ChatMarkdown.listMarker(line) != nil {
          flush()
          out.append(list())
        } else if i + 1 < lines.count, line.contains("|"), let alignments = ChatMarkdown.delimiterRow(lines[i + 1]),
          ChatMarkdown.cells(line).count == alignments.count
        {
          // As on GitHub, a table may follow a paragraph's line with no blank line between (`**验证**` then the
          // table); its header has as many cells as its delimiter row.
          flush()
          out.append(table(alignments))
        } else {
          paragraph.append(trimmed)
          i += 1
        }
      }
      flush()
      return out
    }

    mutating func code(_ fence: (marker: String, indent: Int, language: String?)) -> ChatMarkdownBlock {
      i += 1
      var body: [String] = []
      while i < lines.count {
        let line = lines[i]
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix(fence.marker), t.allSatisfy({ $0 == fence.marker.first }) {
          i += 1
          break
        }
        // The fence's own indent is taken off each line, as CommonMark does.
        var drop = fence.indent
        var chars = Substring(line)
        while drop > 0, chars.first == " " {
          chars = chars.dropFirst()
          drop -= 1
        }
        body.append(String(chars))
        i += 1
      }
      return .code(language: fence.language, code: body.joined(separator: "\n"))
    }

    mutating func list() -> ChatMarkdownBlock {
      guard let first = ChatMarkdown.listMarker(lines[i]) else { return .paragraph(lines[i]) }
      var items: [ChatMarkdownItem] = []
      var indents: [Int] = [first.indent]
      while i < lines.count {
        let line = lines[i]
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
          // A blank line ends the list unless an item follows it.
          if i + 1 < lines.count, ChatMarkdown.listMarker(lines[i + 1]) != nil {
            i += 1
            continue
          }
          break
        }
        if let marker = ChatMarkdown.listMarker(line) {
          // Of the top level, only items of the same kind go on.
          if marker.indent <= first.indent, marker.ordered != first.ordered { break }
          while let last = indents.last, marker.indent < last, indents.count > 1 { indents.removeLast() }
          if let last = indents.last, marker.indent > last + 1 { indents.append(marker.indent) }
          items.append(
            ChatMarkdownItem(
              number: marker.number, checked: marker.checked, text: marker.text, depth: indents.count - 1))
          i += 1
        } else if !items.isEmpty, line.first == " " || line.first == "\t" {
          // A continuation line of the item before it.
          items[items.count - 1].text += "\n" + line.trimmingCharacters(in: .whitespaces)
          i += 1
        } else {
          break
        }
      }
      return .list(ordered: first.ordered, items: items)
    }

    mutating func table(_ alignments: [ChatMarkdownAlignment]) -> ChatMarkdownBlock {
      let header = ChatMarkdown.cells(lines[i])
      i += 2
      var rows: [[String]] = []
      while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
        var row = ChatMarkdown.cells(lines[i])
        // GitHub pads or cuts a row to the header's width.
        if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
        rows.append(Array(row.prefix(header.count)))
        i += 1
      }
      let aligned = (0..<header.count).map { $0 < alignments.count ? alignments[$0] : .leading }
      return .table(header: header, alignments: aligned, rows: rows)
    }
  }

  // MARK: - Lines

  /// ``` or ~~~ (three or more), up to three spaces in, and the info string's first word as the language.
  static func fence(_ line: String) -> (marker: String, indent: Int, language: String?)? {
    let indent = line.prefix(while: { $0 == " " }).count
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
    let run = rest.prefix(while: { $0 == mark })
    guard run.count >= 3 else { return nil }
    let info = rest.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
    // A backtick fence's info string has no backtick.
    if mark == "`", info.contains("`") { return nil }
    let language = info.split(separator: " ").first.map { $0.lowercased() }
    return (String(run), indent, language)
  }

  static func heading(_ trimmed: String) -> ChatMarkdownBlock? {
    let hashes = trimmed.prefix(while: { $0 == "#" }).count
    guard (1...6).contains(hashes) else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard rest.isEmpty || rest.first == " " else { return nil }
    var text = rest.trimmingCharacters(in: .whitespaces)
    // A closing run of #s goes.
    while text.hasSuffix("#") { text.removeLast() }
    return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
  }

  /// A quote's first line naming a GitHub alert: `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`.
  static func alert(_ line: String) -> ChatCallout? {
    let t = line.trimmingCharacters(in: .whitespaces)
    guard t.hasPrefix("[!"), t.hasSuffix("]") else { return nil }
    let name = t.dropFirst(2).dropLast().lowercased()
    guard let kind = ChatCallout(rawValue: name), kind != .insight else { return nil }
    return kind
  }

  /// Claude Code's `★ Insight ─────` line (up to three spaces in, in backticks or not) that opens an Insight block.
  public static func isInsightOpen(_ line: String) -> Bool {
    guard let t = insightLine(line), t.hasPrefix("★ Insight") else { return false }
    let rule = t.dropFirst("★ Insight".count).trimmingCharacters(in: .whitespaces)
    return rule.count >= 3 && rule.allSatisfy { $0 == "─" } && t.dropFirst("★ Insight".count).first == " "
  }

  /// The `─────` line that closes an Insight block.
  public static func isInsightClose(_ line: String) -> Bool {
    guard let t = insightLine(line) else { return false }
    return t.count >= 3 && t.allSatisfy { $0 == "─" }
  }

  /// A line up to three spaces in, without the backticks around it and its trailing spaces.
  private static func insightLine(_ line: String) -> String? {
    let indent = line.prefix(while: { $0 == " " }).count
    guard indent <= 3 else { return nil }
    var t = Substring(line.dropFirst(indent))
    while t.last == " " || t.last == "\t" { t = t.dropLast() }
    if t.hasPrefix("`") {
      guard t.count >= 2, t.hasSuffix("`") else { return nil }
      t = t.dropFirst().dropLast()
    }
    return String(t)
  }

  static func isRule(_ trimmed: String) -> Bool {
    let chars = trimmed.filter { $0 != " " }
    guard chars.count >= 3, let first = chars.first, first == "-" || first == "*" || first == "_" else { return false }
    return chars.allSatisfy { $0 == first }
  }

  struct ListMarker {
    var indent: Int
    var ordered: Bool
    var number: Int?
    var checked: Bool?
    var text: String
  }

  /// `- a`, `* a`, `+ a`, `1. a`, `1) a`, with a task box after the marker (`- [ ] a`).
  static func listMarker(_ line: String) -> ListMarker? {
    let expanded = line.replacingOccurrences(of: "\t", with: "  ")
    let indent = expanded.prefix(while: { $0 == " " }).count
    var rest = Substring(expanded.dropFirst(indent))
    var ordered = false
    var number: Int?
    if let c = rest.first, c == "-" || c == "*" || c == "+" {
      rest = rest.dropFirst()
    } else {
      let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
      guard (1...9).contains(digits.count) else { return nil }
      rest = rest.dropFirst(digits.count)
      guard let c = rest.first, c == "." || c == ")" else { return nil }
      rest = rest.dropFirst()
      ordered = true
      number = Int(digits)
    }
    guard rest.isEmpty || rest.first == " " else { return nil }
    var text = rest.trimmingCharacters(in: .whitespaces)
    // A rule (`- - -`, `***`) is not an item.
    if !ordered, isRule(expanded.trimmingCharacters(in: .whitespaces)) { return nil }
    var checked: Bool?
    for (box, value) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)]
    where text.hasPrefix(box) || text == String(box.dropLast()) {
      checked = value
      text = String(text.dropFirst(min(box.count, text.count)))
    }
    return ListMarker(indent: indent, ordered: ordered, number: number, checked: checked, text: text)
  }

  /// A table's delimiter row (`| --- | :-: |`): each cell's alignment; nil when the line is not one.
  static func delimiterRow(_ line: String) -> [ChatMarkdownAlignment]? {
    // As on GitHub, a delimiter row has a pipe: a bare `---` under a line is a rule, never a one-column table.
    guard line.contains("-"), line.contains("|") else { return nil }
    let cells = cells(line)
    guard !cells.isEmpty else { return nil }
    var out: [ChatMarkdownAlignment] = []
    for cell in cells {
      let c = cell.trimmingCharacters(in: .whitespaces)
      guard !c.isEmpty, c.allSatisfy({ $0 == "-" || $0 == ":" }), c.contains("-") else { return nil }
      let left = c.hasPrefix(":")
      let right = c.hasSuffix(":")
      out.append(left && right ? .center : right ? .trailing : .leading)
    }
    return out
  }

  /// A table row's cells, without its outer pipes; `\|` is a pipe inside a cell.
  static func cells(_ line: String) -> [String] {
    var t = line.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("|") { t.removeFirst() }
    if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
    var cells: [String] = []
    var cell = ""
    var escaped = false
    for c in t {
      if escaped {
        cell.append(c == "|" ? "|" : "\\\(c)")
        escaped = false
      } else if c == "\\" {
        escaped = true
      } else if c == "|" {
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        cell = ""
      } else {
        cell.append(c)
      }
    }
    if escaped { cell.append("\\") }
    cells.append(cell.trimmingCharacters(in: .whitespaces))
    return cells
  }

  // MARK: - The composer

  /// What a new line after `line` starts with in a list (⇧⏎ in the composer): the same bullet, the next number, an
  /// empty task box. `""` when the item is empty (the list ends: its marker goes); nil when the line is no list item.
  public static func continuation(of line: String) -> String? {
    guard let marker = listMarker(line) else { return nil }
    if marker.text.isEmpty { return "" }
    let indent = String(repeating: " ", count: marker.indent)
    let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
    var lead: String
    if let number = marker.number {
      let delimiter = trimmed.dropFirst(String(number).count).first ?? "."
      lead = "\(number + 1)\(delimiter) "
    } else {
      lead = "\(trimmed.first ?? "-") "
    }
    if marker.checked != nil { lead += "[ ] " }
    return indent + lead
  }

  /// Whether the caret at UTF-16 offset `caret` is inside an open code fence of `text` (⏎ is a newline there).
  public static func inCodeFence(_ text: String, caret: Int) -> Bool {
    let units = Array(text.utf16)
    let before = String(decoding: units[..<min(max(caret, 0), units.count)], as: UTF16.self)
    var open: String?
    // The caret's own line counts only once it is past it: on the opening fence's line it is not in the code yet.
    let lines = before.components(separatedBy: "\n").dropLast()
    for line in lines {
      if let fence = fence(line) {
        if let marker = open {
          if fence.marker.first == marker.first, fence.marker.count >= marker.count, fence.language == nil {
            open = nil
          }
        } else {
          open = fence.marker
        }
      }
    }
    return open != nil
  }
}
