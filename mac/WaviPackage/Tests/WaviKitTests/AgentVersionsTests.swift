// Replays Vectors/agent-versions.json (src/main/agent-versions.vectors.test.ts: the version in a `--version` output)
// and Vectors/agents-model.json (src/renderer/settings/agents-model.vectors.test.ts: version parts and order, and each
// agent's 准确 / 估计 and update note).
import Testing

@testable import WaviKit

@Suite struct AgentVersionsTests {
  static func numbered(_ file: String, _ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { _, i in "\(section) \(i)" }
  }

  @Test(arguments: numbered("agent-versions", "outputs")) func fromOutput(_ c: VectorCase) {
    let out = AgentVersions.fromOutput(c.value["output"]!.string!)
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: numbered("agents-model", "parts")) func parts(_ c: VectorCase) {
    let out = AgentVersions.parts(c.value["version"]!.string!)
    #expect(out.map { .array($0.map(JSONValue.number)) } ?? .null == c.value["out"]!)
  }

  @Test(arguments: numbered("agents-model", "below")) func below(_ c: VectorCase) {
    #expect(AgentVersions.below(c.value["a"]!.string!, c.value["b"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: numbered("agents-model", "agents")) func agent(_ c: VectorCase) {
    let agent = CliAgent(rawValue: c.value["agent"]!.string!)!
    let version = c.value["version"]!.string
    #expect(AgentVersions.belowStatusVersion(agent, version) == c.value["below"]!.bool!)
    let words: [AgentVersions.Accuracy: String] = [.precise: "准确", .estimated: "估计"]
    #expect(words[AgentVersions.accuracy(agent, version)] == c.value["accuracy"]!.string!)
    let note = AgentVersions.upgradeFor(agent, version).map { "升级到 \($0) 以上才有准确状态" }
    #expect(note.map(JSONValue.string) ?? .null == c.value["note"]!)
  }
}
