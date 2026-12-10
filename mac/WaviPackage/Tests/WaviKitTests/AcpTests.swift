// Replays Vectors/acp.json (src/main/gui/acp.vectors.test.ts): the ACP normalizer on call sequences (acp.test.ts's
// cases and fake-acp.mjs's shapes), the pickers, auto-allow, config requests, commands, answers, and
// SessionMeta.parseAcpUsageUpdate.
import Testing

@testable import WaviKit

private func section(_ name: String) -> [VectorCase] {
  VectorCase.list("acp", name) { v, i in "\(name) \(i): \(v["name"]?.string ?? "")" }
}

private let langs: [(Lang, String)] = [(.zh, "zh"), (.en, "en")]

/// The vectors' clock: 1, 2, 3, …
private final class Clock {
  var t = 0.0
  func tick() -> Double {
    t += 1
    return t
  }
}

private func json(_ pending: AcpPending?) -> JSONValue {
  guard let pending else { return .null }
  return OrderedJSON.fields([
    (
      "options",
      .array(pending.options.map { .fields([("optionId", .string($0.optionId)), ("kind", .string($0.kind))]) })
    )
  ]).unordered
}

private func events(_ events: [GuiEvent]) -> JSONValue { OrderedJSON.array(events.map(\.json)).unordered }

private func answer(_ j: JSONValue) -> GuiAnswer {
  let id = j["id"]!.string!
  switch j["kind"]!.string! {
  case "permission": return .permission(id: id, optionId: j["optionId"]!.string!, message: j["message"]?.string)
  case "question": return .question(id: id, answers: JSRecord())
  default: return .plan(id: id, decision: .approveAsk, message: nil)
  }
}

private func state(_ j: JSONValue) -> AcpPickerState {
  AcpPickerState(
    levels: j["levels"]!.strings!.compactMap(GuiPermission.init(rawValue:)),
    permission: GuiPermission(rawValue: j["permission"]!.string!)!, launchPlan: j["launchPlan"]?.bool,
    modeBefore: j["modeBefore"]?.string)
}

@Suite struct AcpTests {
  @Test(arguments: section("toolNameOfTitle")) func toolNameOfTitle(_ c: VectorCase) {
    #expect(Acp.toolNameOfTitle(c.value["title"]!.string!) == c.value["out"]!.string)
  }

  @Test func toolNameOfNoTitle() {
    #expect(Acp.toolNameOfTitle(nil) == nil)
  }

  @Test(arguments: section("normalizer")) func normalizer(_ c: VectorCase) {
    let ops = c.value["ops"]!.array!
    let keep = c.value["keep"]!.bool!
    for (lang, key) in langs {
      let clock = Clock()
      let n = AcpNormalizer(cwd: "/repo", now: clock.tick, keep: keep ? vectorKeep : nil, lang: lang)
      let expected = c.value[key]!.array!
      #expect(expected.count == ops.count)
      for (i, (op, out)) in zip(ops, expected).enumerated() {
        let got: JSONValue
        switch op["op"]!.string! {
        case "update": got = events(n.update(op["update"]!.ordered.object!))
        case "promptDone": got = events(n.promptDone(op["stopReason"]?.string, failure: op["failure"]?.string))
        case "sent":
          got = events(
            n.sent(
              op["id"]!.string!, text: op["text"]!.string!, images: op["images"]!.int!,
              attachments: op["attachments"]?.strings))
        case "request": got = events(n.request(op["id"]!.string!, params: op["params"]!.ordered.object!))
        case "allowed": got = events(n.allowed(op["params"]!.ordered.object!))
        case "pending": got = json(n.pending(op["id"]!.string!))
        case "settle": got = events(n.settle(op["id"]!.string!))
        default:
          Issue.record("unknown op \(op)")
          continue
        }
        #expect(got == out, "\(key) op \(i)")
      }
    }
  }

  @Test(arguments: section("answerResult")) func answerResult(_ c: VectorCase) {
    let pending = AcpPending(options: c.value["options"]!.strings!.map { .init(optionId: $0, kind: "allow_once") })
    #expect(Acp.answerResult(pending, answer(c.value["answer"]!)).unordered == c.value["out"]!)
  }

  @Test(arguments: section("commands")) func commands(_ c: VectorCase) {
    #expect(OrderedJSON.array(Acp.commands(c.value["raw"]!.ordered).map(\.json)).unordered == c.value["out"]!)
  }

  @Test(arguments: section("config")) func config(_ c: VectorCase) {
    let session = c.value["session"]!.ordered.object ?? JSONObject()
    for (lang, key) in langs {
      #expect(OrderedJSON.array(Acp.config(session, lang: lang).map(\.json)).unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("planValue")) func planValue(_ c: VectorCase) {
    let values = c.value["values"]!.strings!
    let mode = GuiConfigOption(
      id: "mode", category: .mode, label: "mode", current: values.first ?? "",
      values: values.map { GuiConfigValue(value: $0, label: $0.uppercased()) })
    #expect(Acp.planValue(mode) == c.value["out"]!.string)
  }

  @Test func planValueOfNoMode() {
    #expect(Acp.planValue(nil) == nil)
  }

  @Test(arguments: section("pickers")) func pickers(_ c: VectorCase) {
    let agent = c.value["agent"]!.array!.compactMap(GuiConfigOption.init(vector:))
    for (lang, key) in langs {
      let shown = Acp.pickers(agent, state(c.value["state"]!), lang: lang)
      #expect(OrderedJSON.array(shown.map(\.json)).unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("autoAllow")) func autoAllow(_ c: VectorCase) {
    let params = c.value["params"]!.ordered.object!
    let permission = GuiPermission(rawValue: c.value["permission"]!.string!)!
    #expect(Acp.autoAllow(params, permission) == c.value["out"]!.string)
  }

  @Test(arguments: section("configRequest")) func configRequest(_ c: VectorCase) {
    let option = GuiConfigOption(vector: c.value["option"]!)!
    let request = Acp.configRequest(
      sessionId: "s1", option: option, value: c.value["value"]!.string!, viaConfigOptions: c.value["via"]!.bool!)
    #expect(
      OrderedJSON.fields([("method", .string(request.method)), ("params", request.params)]).unordered
        == c.value["out"]!)
  }

  @Test(arguments: section("usageUpdate")) func usageUpdate(_ c: VectorCase) {
    let out = SessionMeta.parseAcpUsageUpdate(c.value["update"]!.ordered).map { u in
      OrderedJSON.fields([
        ("percent", .number(u.percent)), ("usedTokens", u.usedTokens.map(OrderedJSON.number)),
        ("windowTokens", u.windowTokens.map(OrderedJSON.number)),
        ("compactAt", u.compactAt.map(OrderedJSON.number)),
        ("compactPercent", u.compactPercent.map(OrderedJSON.number)),
      ]).unordered
    }
    #expect((out ?? .null) == c.value["out"]!)
  }
}
