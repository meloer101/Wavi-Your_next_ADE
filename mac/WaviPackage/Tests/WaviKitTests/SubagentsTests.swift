// Replays Vectors/subagents.json (src/main/hooks/subagents.vectors.test.ts): which agent ids are safe, Claude's model
// labels, and what a subagent's meta file and transcript head say.
import Testing

@testable import WaviKit

private let idCases = VectorCase.list("subagents", "subagentId") { _, i in "id \(i)" }
private let labelCases = VectorCase.list("subagents", "modelLabel") { v, i in "label \(i): \(v["raw"]?.string ?? "-")" }
private let metaCases = VectorCase.list("subagents", "meta") { _, i in "meta \(i)" }
private let headCases = VectorCase.list("subagents", "transcriptModel") { _, i in "head \(i)" }

extension SubagentMeta {
  var json: JSONValue {
    .fields([
      ("title", title.map(JSONValue.string)), ("model", model.map(JSONValue.string)), ("foreground", .bool(foreground)),
      ("teammate", teammate ? .bool(true) : nil),
    ])
  }
}

@Suite struct SubagentsTests {
  @Test(arguments: idCases) func subagentId(_ c: VectorCase) {
    #expect(Subagents.subagentId(of: c.value["payload"]!).map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: labelCases) func modelLabel(_ c: VectorCase) {
    let out = Subagents.claudeModelLabel(c.value["raw"]?.string)
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: metaCases) func meta(_ c: VectorCase) {
    #expect(Subagents.parseMeta(c.value["text"]!.string!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: headCases) func transcriptModel(_ c: VectorCase) {
    let out = Subagents.transcriptModel(c.value["text"]!.string!)
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }
}
