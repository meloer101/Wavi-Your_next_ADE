// The pure rules of the hook plumbing against the TS: Vectors/daemon-endpoint.json (`relayOutlastsHold`,
// src/main/hooks/daemon-endpoint.vectors.test.ts) and the package.json texts of Vectors/package-scripts.json
// (src/main/hooks/package-scripts.vectors.test.ts). The file work is replayed in WaviCoreTests/HookInfraTests.swift.
import Foundation
import Testing

@testable import WaviKit

@Suite struct HookInfraRulesTests {
  @Test func relayOutlastsHoldIsTheTSs() {
    let cases = Vectors.load("daemon-endpoint", as: JSONValue.self)["relay"]?.array ?? []
    #expect(cases.count == 9)
    for item in cases {
      let target =
        item["none"]?.bool == true
        ? nil
        : HookEndpointInfo(
          socketPath: "/s", token: "t", permissionRelayMs: item["permissionRelayMs"]?.number.map(Int.init))
      let holdMs = Int(item["holdMs"]?.number ?? 0)
      #expect(HookEndpointInfo.relayOutlastsHold(target, holdMs: holdMs) == item["out"]?.bool, "\(item)")
    }
  }

  @Test func packageScriptsTextsParseAsTheTSs() {
    let cases = Vectors.load("package-scripts", as: JSONValue.self).array ?? []
    var replayed = 0
    for item in cases {
      guard let text = item["text"]?.string else { continue }
      let expected = item["out"]?.object?.mapValues { $0.string ?? "" }
      let out = PackageScripts.parse(text).map { record in
        Dictionary(uniqueKeysWithValues: record.entries.map { ($0.key, $0.value) })
      }
      #expect(out == expected, "\(item["name"]?.string ?? "")")
      replayed += 1
    }
    #expect(replayed == 16)
  }

  @Test func commentLinesFollowJavaScriptsLines() {
    #expect(CliAdapterRules.stripLineComments("// a\n{}") == "\n{}")
    #expect(CliAdapterRules.stripLineComments("\u{FEFF}// a\n{}") == "\n{}")
    #expect(CliAdapterRules.stripLineComments("\"x\u{2028}// y\"") == "\"x\u{2028}")
    #expect(CliAdapterRules.stripLineComments("{\"u\": \"http://x\"}") == "{\"u\": \"http://x\"}")
  }

  @Test func staleHookFolderNames() {
    #expect(StaleHookDirs.accepts(.profile, name: "123", uid: 501))
    #expect(!StaleHookDirs.accepts(.profile, name: "12a", uid: 501))
    #expect(!StaleHookDirs.accepts(.profile, name: "\u{663}", uid: 501))
    #expect(StaleHookDirs.accepts(.legacy, name: "tr-hooks-aZ9", uid: 501))
    #expect(!StaleHookDirs.accepts(.legacy, name: "tr-hooks-", uid: 501))
    #expect(StaleHookDirs.accepts(.fallback, name: "tr-501-deadbeef", uid: 501))
    #expect(!StaleHookDirs.accepts(.fallback, name: "tr-501-deadbeef\n", uid: 501))
    #expect(!StaleHookDirs.accepts(.fallback, name: "tr-501-ptyh-0123456789ab", uid: 501))
    #expect(!StaleHookDirs.accepts(.fallback, name: "tr-502-deadbeef", uid: 501))
  }
}
