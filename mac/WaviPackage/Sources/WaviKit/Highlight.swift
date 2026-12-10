// Code coloured by its language (PRD F23 / F17; src/renderer/gui/highlight.ts): lowlight (highlight.js's common
// grammars) splits code into scopes as a hast tree; this walks that tree into lines of tokens, each keeping its innermost
// scope's names (`keyword`, `title class`, `title function` …). The grammars run in WaviCore's CodeHighlighter (the same
// lowlight bundle in JavaScriptCore); what is here is pure. `role` is src/renderer/gui/Chat.module.css's scope → colour
// table, the one table every code view colours by. Replays Vectors/highlight.json (src/renderer/gui/highlight.vectors.test.ts).

/// One run of a line: its text and, unless plain, its highlight scope's names, space-separated.
public struct HighlightToken: Hashable, Sendable, Decodable {
  public var text: String
  public var kind: String?

  public init(text: String, kind: String? = nil) {
    self.text = text
    self.kind = kind
  }
}

/// A node of lowlight's hast tree (root, element or text), as `JSON.stringify` writes it.
public struct HastNode: Decodable, Sendable {
  public struct Properties: Decodable, Sendable {
    public var className: JSONValue?
  }

  public var type: String
  public var value: String?
  public var properties: Properties?
  public var children: [HastNode]?

  /// The tree from JSONSerialization's objects: a 2000-line file's tree (about 1.9 MB of JSON) reads in a tenth of the
  /// time Decodable takes. Nil when `object` is not a node.
  public init?(json object: Any) {
    guard let node = object as? [String: Any], let type = node["type"] as? String else { return nil }
    self.type = type
    value = node["value"] as? String
    if let properties = node["properties"] as? [String: Any] {
      let names = (properties["className"] as? [Any])?.map { ($0 as? String).map(JSONValue.string) ?? .null }
      self.properties = Properties(className: names.map(JSONValue.array))
    }
    children = (node["children"] as? [Any])?.compactMap { HastNode(json: $0) }
  }
}

/// The colour a scope is drawn in (Chat.module.css `.hl`): the terminal theme's colours, named by what they colour.
public enum HighlightRole: String, Sendable, CaseIterable {
  /// keyword, selector-tag, literal, `variable language` (this, self): the terminal's violet.
  case keyword
  /// string, regexp, symbol, char, addition: green.
  case string
  /// number, attr, attribute, `variable constant`: yellow.
  case number
  /// title (a function's name), section, name, selector-id, selector-class: blue.
  case title
  /// type, built_in, tag, `title class`: cyan.
  case type
  /// comment, quote, doctag, meta: the dim text colour.
  case comment
  /// deletion: red.
  case deletion
}

public enum Highlight {
  /// Longer code is drawn plain (highlight.ts MAX_HIGHLIGHT_CHARS): a chat's code block, diff or file card.
  public static let maxChars = 20_000
  /// Longer previews are drawn plain (preview-model.ts MAX_PREVIEW_HIGHLIGHT_CHARS).
  public static let maxPreviewChars = 200_000

  /// The code as lines of tokens (highlight.ts `highlightLines`): nil when `language` is not registered or the code is
  /// over `max` UTF-16 units, or when the grammar throws (`highlight` returns nil), so the code stays readable, plain.
  public static func lines(
    _ code: String, language: String, max: Int = maxChars, registered: (String) -> Bool,
    highlight: (_ language: String, _ code: String) -> HastNode?
  ) -> [[HighlightToken]]? {
    if code.utf16.count > max || !registered(language) { return nil }
    guard let tree = highlight(language, code) else { return nil }
    return lines(tree)
  }

  /// lowlight's tree as lines of tokens. The innermost scope decides, as in VS Code: a type inside a function's
  /// parameters keeps its own colour.
  public static func lines(_ tree: HastNode) -> [[HighlightToken]] {
    var lines: [[HighlightToken]] = [[]]
    func walk(_ node: HastNode, _ kind: String?) {
      if node.type == "text" {
        for (i, text) in (node.value ?? "").components(separatedBy: "\n").enumerated() {
          if i > 0 { lines.append([]) }
          if !text.isEmpty { lines[lines.count - 1].append(HighlightToken(text: text, kind: kind)) }
        }
        return
      }
      let own = scope(node)
      for child in node.children ?? [] { walk(child, own ?? kind) }
    }
    walk(tree, nil)
    return lines
  }

  /// `hljs-title class_ inherited__` → `title class inherited`: a function and a type are both a `title`, told apart by
  /// the rest.
  static func scope(_ node: HastNode) -> String? {
    guard case .array(let names)? = node.properties?.className else { return nil }
    guard let first = names.firstIndex(where: { $0.string?.hasPrefix("hljs-") == true }) else { return nil }
    let rest = names[(first + 1)...].compactMap(\.string).filter { $0.hasSuffix("_") }.map { name in
      String(name[..<(name.lastIndex { $0 != "_" }.map { name.index(after: $0) } ?? name.startIndex)])
    }
    return ([String(names[first].string!.dropFirst("hljs-".count))] + rest).joined(separator: " ")
  }

  // Extensions whose language is not their own name in highlight.js (highlight.ts BY_EXTENSION, BY_NAME).
  static let byExtension: [String: String] = [
    "ts": "typescript", "tsx": "typescript", "mts": "typescript", "cts": "typescript", "js": "javascript",
    "jsx": "javascript", "mjs": "javascript", "cjs": "javascript", "py": "python", "rb": "ruby", "rs": "rust",
    "go": "go", "kt": "kotlin", "kts": "kotlin", "swift": "swift", "m": "objectivec", "mm": "objectivec", "h": "c",
    "hpp": "cpp", "cc": "cpp", "cs": "csharp", "sh": "bash", "zsh": "bash", "yml": "yaml", "md": "markdown",
    "html": "xml", "svg": "xml", "vue": "xml", "css": "css", "scss": "scss", "json": "json", "toml": "ini",
    "sql": "sql",
  ]
  static let byName: [String: String] = ["makefile": "makefile", "dockerfile": "dockerfile"]

  /// A file's language by its extension (or name, for a Makefile); nil when none is registered.
  public static func language(ofPath path: String, registered: (String) -> Bool) -> String? {
    let name = (path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? "").lowercased()
    if let language = byName[name] { return language }
    // /\.([a-z0-9]+)$/: the ASCII letters and digits after the last dot.
    let tail = name.unicodeScalars.reversed().prefix { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    let ext = String(String.UnicodeScalarView(tail.reversed()))
    guard !ext.isEmpty, name.unicodeScalars.dropLast(ext.unicodeScalars.count).last == "." else { return nil }
    let language = byExtension[ext] ?? ext
    return registered(language) ? language : nil
  }

  /// Chat.module.css's rules, in order: the scope names each matches (a pair must both be present) and its
  /// specificity. `:is()` takes its most specific argument, so a rule with a pair weighs 3 for every name it matches.
  private static let rules: [(role: HighlightRole, names: [[String]], weight: Int)] = [
    (.keyword, [["keyword"], ["selector-tag"], ["literal"], ["variable", "language"]], 3),
    (.string, [["string"], ["regexp"], ["symbol"], ["char"], ["addition"]], 2),
    (.number, [["number"], ["attr"], ["attribute"], ["variable", "constant"]], 3),
    (.title, [["title"], ["section"], ["name"], ["selector-id"], ["selector-class"]], 2),
    (.type, [["type"], ["built_in"], ["tag"], ["title", "class"]], 3),
    (.comment, [["comment"], ["quote"], ["doctag"], ["meta"]], 2),
    (.deletion, [["deletion"]], 2),
  ]

  /// The colour of a token's scope: the most specific matching rule, the later one on a tie (CSS); nil keeps the text's.
  public static func role(_ kind: String?) -> HighlightRole? {
    guard let kind else { return nil }
    let names = Set(kind.split(separator: " ").map(String.init))
    var best: (role: HighlightRole, weight: Int)?
    for rule in rules where rule.names.contains(where: { names.isSuperset(of: $0) }) {
      if rule.weight >= (best?.weight ?? 0) { best = (rule.role, rule.weight) }
    }
    return best?.role
  }
}
