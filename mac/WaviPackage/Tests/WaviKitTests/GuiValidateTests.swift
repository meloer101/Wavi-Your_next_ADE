// Replays Vectors/gui-validate.json (src/main/gui/validate.vectors.test.ts): good and bad GUI payloads through
// GuiValidate, compared with what validate.ts accepts and returns.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("gui-validate", as: JSONValue.self)

private func section(_ name: String) -> [VectorCase] {
  (vectors[name]?.array ?? []).enumerated().map { i, v in
    let value = v.expandingRuns
    return VectorCase(name: "\(name) \(i): \(value["json"]?.string?.jsSlice(0, 60) ?? "")", value: value)
  }
}

/// The TS shape of a launch (undefined fields left out).
private func launchJSON(_ l: GuiLaunch) -> JSONValue {
  var o: [String: JSONValue] = [
    "sessionId": .string(l.sessionId), "cwd": .string(l.cwd), "agent": .string(l.agent.rawValue),
  ]
  if let v = l.resumeAgentSessionId { o["resumeAgentSessionId"] = .string(v) }
  if let v = l.model { o["model"] = .string(v) }
  if let v = l.initialPrompt { o["initialPrompt"] = .string(v) }
  if let v = l.dispatched { o["dispatched"] = .bool(v) }
  if let v = l.resumeAt { o["resumeAt"] = .string(v) }
  if let v = l.permission { o["permission"] = .string(v.rawValue) }
  if let v = l.plan { o["plan"] = .bool(v) }
  if let v = l.effort { o["effort"] = .string(v) }
  if let v = l.fast { o["fast"] = .bool(v) }
  return .object(o)
}

@Suite struct GuiValidateTests {
  @Test(arguments: section("launch")) func launch(_ c: VectorCase) {
    let out = GuiValidate.parseGuiLaunch(c.value["json"]!.parsedText)
    #expect(out.map(launchJSON) == c.value["out"]!.orNil)
  }

  @Test(arguments: section("message")) func message(_ c: VectorCase) {
    let out = GuiValidate.parseGuiMessage(c.value["json"]!.parsedText).map { m -> JSONValue in
      .object(["text": .string(m.text), "attachments": .array(m.attachments.map(JSONValue.string))])
    }
    #expect(out == c.value["out"]!.orNil)
  }

  @Test(arguments: section("answer")) func answer(_ c: VectorCase) {
    let out = GuiValidate.parseGuiAnswer(c.value["json"]!.parsedText)
    #expect(out?.json.unordered == c.value["out"]!.orNil)
    if let keys = c.value["keys"]?.strings {
      guard case .question(_, let answers) = out else {
        Issue.record("not a question answer")
        return
      }
      #expect(answers.keys == keys)
    }
  }

  @Test(arguments: section("value")) func value(_ c: VectorCase) {
    #expect(GuiValidate.parseGuiValue(c.value["json"]!.parsedText) == c.value["out"]!.string)
  }

  @Test(arguments: section("text")) func text(_ c: VectorCase) {
    #expect(GuiValidate.parseGuiText(c.value["json"]!.parsedText) == c.value["out"]!.string)
  }

  @Test(arguments: section("sessionId")) func sessionId(_ c: VectorCase) {
    #expect(GuiValidate.parseGuiSessionId(c.value["json"]!.parsedText) == c.value["out"]!.string)
  }
}
