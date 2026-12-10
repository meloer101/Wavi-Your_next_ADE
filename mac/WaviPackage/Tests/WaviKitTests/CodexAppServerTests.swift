// Replays Vectors/codex-app-server.json (src/main/gui/codex-app-server.vectors.test.ts): the approval settings per
// level, the normalizer on notification / request sequences, answers, pickers, `turn/start` params and
// `parseCodexThreadTokenUsage`.
import Testing

@testable import WaviKit

private func cases(_ section: String) -> [VectorCase] {
  VectorCase.list("codex-app-server", section) { v, i in "\(section) \(i): \(v["name"]?.string ?? "")" }
}

private let langs: [(Lang, String)] = [(.zh, "zh"), (.en, "en")]

extension GuiAnswer {
  fileprivate init?(codexVector j: JSONValue) {
    guard let id = j["id"]?.string else { return nil }
    switch j["kind"]?.string {
    case "permission":
      self = .permission(id: id, optionId: j["optionId"]?.string ?? "", message: j["message"]?.string)
    case "question":
      var answers = JSRecord<String>()
      for (key, value) in (j["answers"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) { answers[key] = value.string }
      self = .question(id: id, answers: answers)
    case "plan":
      self = .plan(
        id: id, decision: j["decision"]?.string.flatMap(GuiPlanDecision.init(rawValue:)) ?? .keepPlanning,
        message: j["message"]?.string)
    default: return nil
    }
  }
}

@Suite struct CodexAppServerTests {
  @Test(arguments: cases("levels")) func levels(_ c: VectorCase) {
    let level = c.value["level"]!.string!
    #expect(CodexAppServer.isCodexLevel(level) == c.value["isCodexLevel"]!.bool!)
    guard let permission = GuiPermission(rawValue: level), CodexAppServer.isCodexLevel(level) else { return }
    #expect(CodexAppServer.approval(permission).json.unordered == c.value["approval"]!)
    #expect(CodexAppServer.sandbox(permission) == c.value["sandbox"]!.string!)
  }

  @Test(arguments: cases("scenarios")) func normalizer(_ c: VectorCase) {
    let steps = c.value["steps"]!.array!
    for (lang, key) in langs {
      let normalizer = CodexNormalizer(
        cwd: "/repo", now: { 7 }, keep: c.value["keep"]!.bool! ? vectorKeep : nil, lang: lang)
      let outputs = c.value[key]!.array!
      #expect(outputs.count == steps.count)
      for (i, (step, expected)) in zip(steps, outputs).enumerated() {
        let params = step["params"]?.ordered.object ?? JSONObject()
        let id = step["id"]?.string ?? ""
        let method = step["method"]?.string ?? ""
        let out: JSONValue
        switch step["call"]!.string! {
        case "notification": out = .array(normalizer.notification(method, params).map(\.json.unordered))
        case "request": out = .array(normalizer.request(id, method, params).map(\.json.unordered))
        case "pending": out = normalizer.pending(id).map { OrderedJSON.object($0.params).unordered } ?? .null
        case "settle": out = .array(normalizer.settle(id).map(\.json.unordered))
        case "failed": out = .array(normalizer.failed(step["message"]!.string!).map(\.json.unordered))
        default:
          Issue.record("unknown call \(step)")
          continue
        }
        #expect(out == expected, "\(key) step \(i): \(step["call"]!.string!) \(method)")
      }
    }
  }

  @Test(arguments: cases("answers")) func answerResult(_ c: VectorCase) {
    let pending = CodexPending(params: c.value["params"]!.ordered.object!)
    let answer = GuiAnswer(codexVector: c.value["answer"]!)!
    #expect(CodexAppServer.answerResult(pending, answer).unordered == c.value["out"]!)
  }

  @Test(arguments: cases("configs")) func config(_ c: VectorCase) {
    let models = c.value["models"]!.array!.map(\.ordered)
    let j = c.value["current"]!
    let current = CodexCurrent(
      model: j["model"]?.string, effort: j["effort"]?.string,
      permission: j["permission"]?.string.flatMap(GuiPermission.init(rawValue:)), fast: j["fast"]?.bool)
    for (lang, key) in langs {
      let out = CodexAppServer.config(models, current, lang: lang)
      #expect(JSONValue.array(out.map(\.json.unordered)) == c.value[key]!, "\(key)")
    }
  }

  @Test(arguments: cases("turnParams")) func turnParams(_ c: VectorCase) {
    let config = c.value["config"]!.array!.compactMap(GuiConfigOption.init(vector:))
    let out = CodexAppServer.turnParams(
      threadId: c.value["threadId"]!.string!, text: c.value["text"]!.string!, config: config,
      images: c.value["images"]?.strings ?? [])
    #expect(OrderedJSON.object(out).unordered == c.value["out"]!)
  }

  @Test(arguments: cases("tokenUsage")) func tokenUsage(_ c: VectorCase) {
    let out = CodexMeta.parseCodexThreadTokenUsage(c.value["params"]!.ordered)
    #expect((out?.json ?? .null) == c.value["out"]!)
  }

  @Test func turnParamsKeepTheTsKeyOrder() {
    let config = CodexAppServer.config(
      [.fields([("id", .string("m")), ("isDefault", .bool(true))])], CodexCurrent(permission: .fullAccess), lang: .zh)
    let out = CodexAppServer.turnParams(threadId: "t", text: "hi", config: config, images: ["/a.png"])
    #expect(
      OrderedJSON.object(out).stringify()
        == #"{"threadId":"t","input":[{"type":"text","text":"hi","text_elements":[]},{"type":"localImage","path":"/a.png"}],"model":"m","serviceTier":null,"approvalPolicy":"never","sandboxPolicy":{"type":"dangerFullAccess"}}"#
    )
  }
}
