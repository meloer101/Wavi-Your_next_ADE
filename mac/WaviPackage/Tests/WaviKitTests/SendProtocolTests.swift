// Replays Vectors/send-protocol.json (src/shared/send-protocol.vectors.test.ts): every agent's profile, the plan for
// plain, multi-line, long, CJK, slash and control-char text, the echo needles, the input-line text, and the refusals in
// both languages.
import Foundation
import Testing

@testable import WaviKit

private let file = Vectors.load("send-protocol", as: JSONValue.self).expandingRuns

extension SendStep {
  /// The step as the TS serializes it.
  var json: JSONValue {
    switch self {
    case .write(let data): .fields([("type", .string("write")), ("data", .string(data))])
    case .waitForText(let needles, let timeoutMs):
      .fields([
        ("type", .string("waitForText")), ("needles", .array(needles.map(JSONValue.string))),
        ("timeoutMs", .number(Double(timeoutMs))),
      ])
    case .delay(let ms): .fields([("type", .string("delay")), ("ms", .number(Double(ms)))])
    }
  }
}

private func int(_ value: JSONValue?) -> Int? { value?.number.map { Int($0) } }

@Suite struct SendProtocolTests {
  @Test func constants() {
    let c = file["constants"]!
    #expect(SendProtocol.pasteStart == c["pasteStart"]!.string)
    #expect(SendProtocol.pasteEnd == c["pasteEnd"]!.string)
    #expect(SendProtocol.submitKey == c["submitKey"]!.string)
    #expect(SendProtocol.newlineKey == c["newlineKey"]!.string)
    #expect(SendProtocol.slashKeyGapMs == int(c["slashKeyGapMs"]))
    #expect(SendProtocol.typedChunkChars == int(c["typedChunkChars"]))
    #expect(SendProtocol.typedChunkGapMs == int(c["typedChunkGapMs"]))
  }

  @Test func profiles() {
    let cases = file["profiles"]!.array!
    #expect(cases.count == CliAgent.allCases.count)
    for v in cases {
      let agent = CliAgent(rawValue: v["kind"]!.string!)!
      let p = SendProtocol.profile(agent)
      let want = v["profile"]!
      #expect(p.placeholderOverChars == int(want["placeholderOverChars"]), "\(agent)")
      #expect(p.placeholderAtNewlines == int(want["placeholderAtNewlines"]), "\(agent)")
      #expect(p.placeholderNeedle == want["placeholderNeedle"]?.string, "\(agent)")
      #expect(p.preEnterDelayMs == int(want["preEnterDelayMs"]), "\(agent)")
    }
  }

  @Test func timeouts() {
    for v in file["timeouts"]!.array! {
      #expect(SendProtocol.pasteTimeoutMs(int(v["bytes"])!) == int(v["out"]), "\(v["bytes"]!)")
    }
  }

  @Test func texts() {
    let kinds = Set(file["texts"]!.array!.first!["agents"]!.array!.map { $0["kind"]!.string! })
    #expect(kinds == Set(CliAgent.allCases.map(\.rawValue) + ["shell"]))
    for v in file["texts"]!.array! {
      let name = v["name"]!.string!
      let text = v["text"]!.string!
      let normalized = SendProtocol.normalizeSendText(text)
      #expect(normalized == v["normalized"]!.string, "\(name)")
      #expect(SendProtocol.utf8ByteLength(text) == int(v["bytes"]), "\(name)")
      #expect(SendProtocol.isBareSlashCommand(text) == v["bareSlash"]!.bool, "\(name)")
      #expect(SendProtocol.isSlashText(text) == v["slash"]!.bool, "\(name)")
      #expect(
        SendProtocol.inputLineText(normalized, bracketed: true) == v["inputLine"]!["bracketed"]!.string, "\(name)")
      #expect(SendProtocol.inputLineText(normalized, bracketed: false) == v["inputLine"]!["plain"]!.string, "\(name)")
      for a in v["agents"]!.array! {
        let kind = AgentKind(rawValue: a["kind"]!.string!)!
        #expect(SendProtocol.becomesPlaceholder(text, kind) == a["placeholder"]!.bool, "\(name) \(kind)")
        let needles = SendProtocol.echoNeedles(text, kind)
        #expect(JSONValue.array(needles.map(JSONValue.string)) == a["needles"]!, "\(name) \(kind)")
        let plan = SendProtocol.planSend(text, kind)
        #expect(JSONValue.array(plan.map(\.json)) == a["plan"]!, "\(name) \(kind)")
      }
    }
  }

  @Test func refusals() {
    for group in file["refusals"]!.array! {
      let lang: Lang = group["lang"]!.string == "en" ? .en : .zh
      for v in group["cases"]!.array! {
        let kind = v["kind"]?.string.flatMap(AgentKind.init(rawValue:))
        let out = SendProtocol.refusal(kind, screen: v["screen"]!.string!)?.text(lang)
        #expect(out == v["out"]!.string, "\(v["name"]!) \(v["kind"] ?? .null) \(lang)")
      }
    }
  }
}
