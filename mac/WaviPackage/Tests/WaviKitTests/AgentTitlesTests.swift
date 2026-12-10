// Replays Vectors/agent-title.json (src/main/hooks/agent-title.vectors.test.ts): the session title Claude and Codex
// write into their own files.
import Testing

@testable import WaviKit

private let claudeCases = VectorCase.list("agent-title", "claude") { _, i in "claude \(i)" }
private let codexCases = VectorCase.list("agent-title", "codex") { _, i in "codex \(i)" }

@Suite struct AgentTitlesTests {
  @Test(arguments: claudeCases) func claudeTitle(_ c: VectorCase) {
    let out = AgentTitle.parseClaudeTitle(c.value["text"]!.string!)
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: codexCases) func codexTitle(_ c: VectorCase) {
    let out = AgentTitle.parseCodexTitle(c.value["text"]!.string!, threadId: c.value["threadId"]!.string!)
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }
}
