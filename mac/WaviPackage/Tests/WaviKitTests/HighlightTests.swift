// Replays Vectors/highlight.json (src/renderer/gui/highlight.vectors.test.ts): lowlight's tree for each case walks into
// the lines highlightLines gives, and languageOfPath names the same language; plus Chat.module.css's colour rules.
import Foundation
import Testing

@testable import WaviKit

/// Vectors/highlight.json, typed.
struct HighlightVectors: Decodable, Sendable {
  struct Case: Decodable, Sendable, CustomTestStringConvertible {
    var name: String
    var language: String
    /// Absent for the over-the-limit case, which keeps only its length.
    var code: String?
    var length: Int
    var max: Int
    var tree: HastNode?
    var out: [[HighlightToken]]?
    var testDescription: String { name }

    /// The code, or text of its length when only that is stored.
    var text: String { code ?? String(repeating: "x", count: length) }
  }

  struct PathCase: Decodable, Sendable, CustomTestStringConvertible {
    var path: String
    var out: String?
    var testDescription: String { path }
  }

  struct Registered: Decodable, Sendable {
    var name: String
    var out: Bool
  }

  struct Constants: Decodable, Sendable {
    var maxChars: Int
    var maxPreviewChars: Int
    var maxPreviewLines: Int

    enum CodingKeys: String, CodingKey {
      case maxChars = "MAX_HIGHLIGHT_CHARS"
      case maxPreviewChars = "MAX_PREVIEW_HIGHLIGHT_CHARS"
      case maxPreviewLines = "MAX_PREVIEW_LINES"
    }
  }

  var constants: Constants
  var registered: [Registered]
  var languageOfPath: [PathCase]
  var highlight: [Case]

  static let file = Vectors.load("highlight", as: HighlightVectors.self)

  /// Whether lowlight registers `name`, as the vectors recorded it; nil when they did not ask.
  func isRegistered(_ name: String) -> Bool? { registered.first { $0.name == name }?.out }
}

@Suite struct HighlightTests {
  static let vectors = HighlightVectors.file

  @Test func constants() {
    #expect(Highlight.maxChars == Self.vectors.constants.maxChars)
    #expect(Highlight.maxPreviewChars == Self.vectors.constants.maxPreviewChars)
  }

  @Test(arguments: vectors.highlight) func lines(_ c: HighlightVectors.Case) {
    var asked = false
    let out = Highlight.lines(
      c.text, language: c.language, max: c.max, registered: { Self.vectors.isRegistered($0) ?? false },
      highlight: { _, _ in
        asked = true
        return c.tree
      })
    #expect(out == c.out)
    // The grammar never sees code over the limit or in a language it does not know.
    #expect(asked == (c.tree != nil))
  }

  /// The tree read from JSONSerialization's objects (what CodeHighlighter reads) walks into the same lines.
  @Test func treesFromJSONObjects() throws {
    let url = try #require(Bundle.module.url(forResource: "highlight", withExtension: "json", subdirectory: "Vectors"))
    let file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let cases = try #require(file["highlight"] as? [[String: Any]])
    #expect(cases.count == Self.vectors.highlight.count)
    for (raw, c) in zip(cases, Self.vectors.highlight) {
      guard let tree = raw["tree"], !(tree is NSNull) else { continue }
      let node = try #require(HastNode(json: tree), "\(c.name)")
      #expect(Highlight.lines(node) == c.out, "\(c.name)")
    }
  }

  @Test(arguments: vectors.languageOfPath) func languageOfPath(_ c: HighlightVectors.PathCase) {
    let out = Highlight.language(ofPath: c.path) { name in
      guard let known = Self.vectors.isRegistered(name) else {
        Issue.record("the vectors do not say whether \(name) is registered")
        return false
      }
      return known
    }
    #expect(out == c.out)
  }

  @Test func roles() {
    let expected: [(String?, HighlightRole?)] = [
      ("keyword", .keyword), ("variable language", .keyword), ("variable", nil), ("string", .string),
      ("addition", .string), ("number", .number), ("attr", .number), ("variable constant", .number),
      ("title", .title), ("title function", .title), ("title function invoke", .title), ("title class", .type),
      ("title class inherited", .type), ("type", .type), ("built_in", .type), ("tag", .type),
      ("comment", .comment), ("meta", .comment), ("deletion", .deletion), ("params", nil), ("punctuation", nil),
      (nil, nil), ("section", .title), ("selector-tag", .keyword), ("selector-class", .title),
      ("meta keyword", .keyword),
    ]
    for (kind, role) in expected { #expect(Highlight.role(kind) == role, "\(kind ?? "plain")") }
  }
}
