import Testing

@testable import WaviKit

private struct CurrentActionVectors: Decodable, Sendable {
  struct Basename: Decodable, Sendable {
    let path: String
    let out: String
  }
  struct Action: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let tool: String
    let input: [String: JSONValue]
    let zh: String
    let en: String
    var testDescription: String { name }
  }
  let basename: [Basename]
  let currentAction: [Action]
}

private let vectors = Vectors.load("current-action", as: CurrentActionVectors.self)

@Test(arguments: vectors.basename.map { ($0.path, $0.out) })
func basename(path: String, out: String) {
  #expect(CurrentAction.basename(path) == out)
}

@Test(arguments: vectors.currentAction)
private func currentAction(_ vector: CurrentActionVectors.Action) {
  #expect(CurrentAction.line(tool: vector.tool, input: vector.input, lang: .zh) == vector.zh)
  #expect(CurrentAction.line(tool: vector.tool, input: vector.input, lang: .en) == vector.en)
}

// Plain `swift test` copies the String Catalog without compiling it; the English vectors need Xcode's build system.
@Test func stringCatalogIsCompiled() {
  #expect(
    CurrentAction.line(tool: "ExitPlanMode", input: [:], lang: .en) == "Confirm plan",
    "Localizable.xcstrings was not compiled: run the tests with xcodebuild (npm run check:mac), not swift test")
}
