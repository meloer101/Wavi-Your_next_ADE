// Replays Vectors/agents-installed-main.json (src/main/agents-installed.vectors.test.ts): which agents and adapters a
// PATH has and where each agent's binary is, over fixed sets of executable files.
import Testing

@testable import WaviKit

@Suite struct AgentsInstalledTests {
  static let file = "agents-installed-main"
  static let vectors = Vectors.load(file, as: JSONValue.self)
  static func numbered(_ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { _, i in "\(section) \(i)" }
  }

  static func path(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }

  @Test(arguments: numbered("cases")) func onPath(_ c: VectorCase) {
    let disk = Set(c.value["disk"]!.strings!)
    let pathValue = c.value["path"]!.string!
    let home = Self.vectors["home"]!.string!
    let found = AgentsInstalled.findOnPath(pathValue, isExecutable: disk.contains, home: home)
    var expected = c.value["findOnPath"]!.object!
    let adapters = expected.removeValue(forKey: "adapters")!.object!
    #expect(Set(expected.keys) == Set(CliAgent.allCases.map(\.rawValue)))
    for (key, value) in expected { #expect(found[CliAgent(rawValue: key)!] == value.bool!, "\(key)") }
    #expect(found.adapters == adapters.mapValues { $0.bool! })
    for (key, value) in c.value["agentBinaryPath"]!.object! {
      let got = AgentsInstalled.agentBinaryPath(
        CliAgent(rawValue: key)!, pathValue, isExecutable: disk.contains, home: home)
      #expect(Self.path(got) == value, "\(key)")
    }
    for (name, value) in c.value["executableOnPath"]!.object! {
      #expect(Self.path(AgentsInstalled.executableOnPath(pathValue, name, isExecutable: disk.contains)) == value)
    }
  }

  @Test(arguments: numbered("fallbackBinary")) func fallbackBinary(_ c: VectorCase) {
    let disk = Set(c.value["disk"]!.strings!)
    let home = c.value["home"]!.string!
    for (key, value) in c.value["out"]!.object! {
      let got = AgentsInstalled.fallbackBinary(CliAgent(rawValue: key)!, isExecutable: disk.contains, home: home)
      #expect(Self.path(got) == value, "\(key)")
    }
  }
}
