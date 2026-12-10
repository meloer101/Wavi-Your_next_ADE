// Replays Vectors/instruction-files.json (src/shared/instruction-files.vectors.test.ts): every agent's instruction file
// for each set of its candidates existing, and the 设置 · 指令 rows.
import Testing

@testable import WaviKit

extension InstructionFileRow {
  var json: JSONValue {
    .object([
      "path": .string(path), "exists": .bool(exists), "agents": .array(agents.map { .string($0.rawValue) }),
    ])
  }
}

@Suite struct InstructionFilesTests {
  static let file = "instruction-files"
  static func numbered(_ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { _, i in "\(section) \(i)" }
  }

  @Test(arguments: numbered("fileOf")) func fileOf(_ c: VectorCase) {
    let agent = CliAgent(rawValue: c.value["agent"]!.string!)!
    let existing = c.value["existing"]!.strings!
    #expect(InstructionFiles.fileOf(agent, exists: existing.contains).map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: numbered("rows")) func rows(_ c: VectorCase) {
    var installed: [CliAgent: Bool] = [:]
    for (key, value) in c.value["installed"]!.object! { installed[CliAgent(rawValue: key)!] = value.bool! }
    let existing = c.value["existing"]!.strings!
    let rows = InstructionFiles.rows(installed: installed, exists: { existing.contains($0) })
    #expect(.array(rows.map(\.json)) == c.value["out"]!)
  }
}
