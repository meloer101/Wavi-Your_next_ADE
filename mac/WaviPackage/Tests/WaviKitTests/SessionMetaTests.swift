// Replays Vectors/session-meta.json (src/shared/session-meta.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct SessionMetaTests {
  static let at = Vectors.load("session-meta", as: JSONValue.self)["at"]!.number!
  static let envs = VectorCase.list("session-meta", "ruleFromEnv") { v, i in "env \(i)" }
  static let compactAts = VectorCase.list("session-meta", "compactAt") { _, i in "compactAt \(i)" }
  static let statusLines = VectorCase.list("session-meta", "statusLine") { v, i in
    "\(v["name"]?.string ?? "") · rule \(i % 3)"
  }

  @Test(arguments: envs) func autoCompactRuleFromEnv(_ c: VectorCase) {
    let env = (c.value["env"]?.object ?? [:]).compactMapValues(\.string)
    #expect(SessionMeta.autoCompactRuleFromEnv(env).json == c.value["out"]!)
  }

  @Test(arguments: compactAts) func claudeCompactAt(_ c: VectorCase) {
    let rule = AutoCompactRule(json: c.value["rule"]!)
    let out = SessionMeta.claudeCompactAt(c.value["window"]?.number, rule: rule)
    #expect(out.map(JSONValue.number) ?? .null == c.value["out"]!)
  }

  @Test(arguments: statusLines) func parseClaudeStatusLine(_ c: VectorCase) {
    let rule = c.value["rule"].map(AutoCompactRule.init(json:))
    let reading = SessionMeta.parseClaudeStatusLine(c.value["payload"] ?? .null, at: Self.at, rule: rule)
    #expect(reading.json == c.value["out"]!)
  }
}
