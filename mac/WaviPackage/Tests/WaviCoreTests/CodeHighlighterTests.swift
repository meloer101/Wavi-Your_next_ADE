// CodeHighlighter runs the bundled lowlight in JavaScriptCore: every case of Vectors/highlight.json
// (src/renderer/gui/highlight.vectors.test.ts, highlightLines under Node) gives the same lines, and every path the same
// language, so the native app colours code exactly as the Electron app does.
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

private struct HighlightCases: Decodable, Sendable {
  struct Case: Decodable, Sendable, CustomTestStringConvertible {
    var name: String
    var language: String
    var code: String?
    var length: Int
    var max: Int
    var out: [[HighlightToken]]?
    var testDescription: String { name }
  }

  struct PathCase: Decodable, Sendable, CustomTestStringConvertible {
    var path: String
    var out: String?
    var testDescription: String { path }
  }

  var highlight: [Case]
  var languageOfPath: [PathCase]

  static let file: HighlightCases = {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../WaviKitTests/Vectors/highlight.json").standardized
    guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(HighlightCases.self, from: data)
    else {
      fatalError("\(url.path) is missing or not the highlight vectors")
    }
    return value
  }()
}

@Suite struct CodeHighlighterTests {
  @Test(arguments: HighlightCases.file.highlight) fileprivate func lines(_ c: HighlightCases.Case) async {
    let code = c.code ?? String(repeating: "x", count: c.length)
    let out = await CodeHighlighter.shared.lines(code, language: c.language, max: c.max)
    #expect(out == c.out)
  }

  @Test(arguments: HighlightCases.file.languageOfPath) fileprivate func languageOfPath(_ c: HighlightCases.PathCase)
    async
  {
    #expect(await CodeHighlighter.shared.language(ofPath: c.path) == c.out)
  }
}
