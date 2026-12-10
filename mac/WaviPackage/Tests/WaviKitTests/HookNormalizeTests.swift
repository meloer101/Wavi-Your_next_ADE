// Replays Vectors/hook-normalize.json (src/main/hooks/normalize.vectors.test.ts): normalizeHook in both languages for
// Claude, Codex, Gemini, Qwen, Pi and OpenCode payloads, agentSettings, summarizeToolUse and classifyNotification.
import Testing

@testable import WaviKit

@Suite struct HookNormalizeTests {
  static let at = Vectors.load("hook-normalize", as: JSONValue.self)["at"]!.number!
  static let cases = VectorCase.list("hook-normalize", "normalize") { v, _ in
    "\(v["agent"]?.string ?? "") \(v["name"]?.string ?? "")"
  }
  /// Cuts inside a surrogate pair: the vectors hold U+FFFD where the TS keeps the lone surrogate.
  static let loneSurrogates = VectorCase.list("hook-normalize", "loneSurrogates") { v, _ in v["name"]?.string ?? "" }
  static let settings = VectorCase.list("hook-normalize", "settings") { v, i in
    "\(v["agent"]?.string ?? "") \(v["event"]?.string ?? "") \(i)"
  }
  static let summaries = VectorCase.list("hook-normalize", "summaries") { v, i in "\(v["tool"]?.string ?? "") \(i)" }
  static let notifications = VectorCase.list("hook-normalize", "notifications") { v, i in
    "\(v["type"]?.string ?? "-") \(i)"
  }

  /// The environment the vectors were made in: auto-compaction on, no overrides.
  static let rule = AutoCompactRule(enabled: true)

  @Test(arguments: cases) func normalizeHook(_ c: VectorCase) {
    let v = c.value
    let agent = HookAgent(rawValue: v["agent"]!.string!)!
    let event = v["event"]!.string!
    let payload = v["payload"] ?? .null
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let out = HookNormalize.normalizeHook(agent, event, payload, at: Self.at, rule: Self.rule, lang: lang)
      #expect(out.json == v[key]!, "\(key)")
    }
    #expect(HookNormalize.agentSettings(agent, event, payload)?.json ?? .null == v["settings"]!)
  }

  @Test(arguments: loneSurrogates) func loneSurrogateCuts(_ c: VectorCase) {
    let v = c.value
    let agent = HookAgent(rawValue: v["agent"]!.string!)!
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let out = HookNormalize.normalizeHook(
        agent, v["event"]!.string!, v["payload"]!, at: Self.at, rule: Self.rule, lang: lang)
      #expect(out.json == v[key]!, "\(key)")
    }
  }

  @Test(arguments: settings) func agentSettings(_ c: VectorCase) {
    let v = c.value
    let out = HookNormalize.agentSettings(HookAgent(rawValue: v["agent"]!.string!)!, v["event"]!.string!, v["payload"]!)
    #expect(out?.json ?? .null == v["out"]!)
  }

  @Test(arguments: summaries) func summarizeToolUse(_ c: VectorCase) {
    let v = c.value
    let tool = v["tool"]!.string!
    let input = v["input"]?.object ?? [:]
    #expect(HookNormalize.summarizeToolUse(tool, input, lang: .zh) == v["zh"]!.string!)
    #expect(HookNormalize.summarizeToolUse(tool, input, lang: .en) == v["en"]!.string!)
  }

  /// normalize.ts:426: a shell named by its path (`/bin/bash -lc x`) gives only the script, as a bare name does.
  @Test func codexCommandUnwrapsAShellNamedByItsPath() {
    func argv(_ items: [String]) -> JSONValue { .array(items.map { .string($0) }) }
    #expect(HookNormalize.codexCommand(argv(["/bin/bash", "-lc", "npm test"])) == "npm test")
    #expect(HookNormalize.codexCommand(argv(["/bin/zsh", "-c", "ls"])) == "ls")
    #expect(HookNormalize.codexCommand(argv(["bash", "-lc", "npm test"])) == "npm test")
    #expect(HookNormalize.codexCommand(argv(["/usr/bin/fish", "-c", "ls"])) == "/usr/bin/fish -c ls")
  }

  @Test(arguments: notifications) func classifyNotification(_ c: VectorCase) {
    let v = c.value
    let kind = HookNormalize.classifyNotification(v["type"]?.string, v["message"]!.string!)
    #expect(kind.rawValue == v["out"]!.string!)
  }
}
