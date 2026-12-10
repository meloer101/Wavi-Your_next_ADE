// Replays Vectors/git-failures.json (src/shared/git-failures.vectors.test.ts): every output (the TS tests' fixtures,
// real git and gh output) classified at every step.
import Testing

@testable import WaviKit

@Suite struct GitFailuresTests {
  static let file = "git-failures"
  static let outputs = Vectors.load(file, as: JSONValue.self)["outputs"]!.expandingRuns.object!
  static let cases = VectorCase.list(file, "cases") { v, _ in
    "\(v["output"]?.string ?? "") · \(v["step"]?.string ?? "") · \(v["base"]?.string ?? "")"
  }

  @Test func constants() {
    #expect(GitFailures.tailLines == Vectors.load(Self.file, as: JSONValue.self)["tailLines"]!.int)
  }

  @Test(arguments: cases) func classify(_ c: VectorCase) {
    let step = GitFailureStep(rawValue: c.value["step"]!.string!)!
    let output = Self.outputs[c.value["output"]!.string!]!.string!
    let base = c.value["base"]!.string!
    let expected = JSONValue.object(["kind": c.value["kind"]!, "next": c.value["next"]!, "tail": c.value["tail"]!])
    let zh = GitFailures.classify(step, output, base: base, lang: .zh)
    let en = GitFailures.classify(step, output, base: base, lang: .en)
    #expect(zh.json == expected)
    #expect(en.json == expected)
    #expect(zh.message == c.value["zh"]!.string!)
    #expect(en.message == c.value["en"]!.string!)
  }
}
