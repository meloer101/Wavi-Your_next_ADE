// Replays Vectors/pi-rpc.json (src/main/gui/pi-rpc.vectors.test.ts): Pi's pickers, `/` menu, Wavi's confirm, answers,
// the stream normalizer step by step, a session file read back, and parsePiContextUsage.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("pi-rpc", as: JSONValue.self).expandingRuns

private func cases(_ section: String, in root: JSONValue = vectors) -> [VectorCase] {
  (root[section]?.array ?? []).enumerated().map { i, v in
    VectorCase(name: "\(section) \(i): \(v["name"]?.string ?? v["json"]?.string?.jsSlice(0, 60) ?? "")", value: v)
  }
}

private func langOf(_ v: JSONValue?) -> Lang { v?.string == "en" ? .en : .zh }

/// Each language's sections, with its language.
private func perLang(_ section: String) -> [VectorCase] {
  (vectors["langs"]?.array ?? []).flatMap { l in
    cases(section, in: l).map {
      VectorCase(name: "\(l["lang"]?.string ?? "") \($0.name)", value: .fields([("lang", l["lang"]), ("v", $0.value)]))
    }
  }
}

extension PiCall {
  var json: OrderedJSON { .fields([("tool", .string(tool)), ("input", input)]) }
}

extension PiPending {
  var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("method", .string(method)), ("call", call?.json),
      ("question", question.map(OrderedJSON.string)), ("options", options.map(OrderedJSON.strings)),
    ])
  }
}

extension GuiAnswer {
  init?(vector j: JSONValue) {
    guard let id = j["id"]?.string else { return nil }
    switch j["kind"]?.string {
    case "permission":
      self = .permission(id: id, optionId: j["optionId"]?.string ?? "", message: j["message"]?.string)
    case "question":
      var answers = JSRecord<String>()
      for (key, value) in j["answers"]?.object ?? [:] { answers[key] = value.string }
      self = .question(id: id, answers: answers)
    default: return nil
    }
  }
}

@Suite struct PiRpcTests {
  @Test func constants() {
    #expect(JSONValue.array(PiRpc.levels.map { .string($0.rawValue) }) == vectors["levels"]!)
    #expect(PiRpc.fileChangeTools == Set(vectors["fileChangeTools"]!.strings!))
  }

  @Test(arguments: cases("toolNames")) func toolName(_ c: VectorCase) {
    #expect(PiRpc.toolName(c.value["name"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: cases("modelValue")) func modelValue(_ c: VectorCase) {
    #expect(PiRpc.modelValue(c.value["json"]?.parsedText) == c.value["out"]!.string)
  }

  @Test(arguments: cases("thinkingLevels")) func thinkingLevels(_ c: VectorCase) {
    #expect(PiRpc.thinkingLevels(c.value["json"]?.parsedText) == c.value["out"]!.strings!)
  }

  @Test(arguments: perLang("config")) func config(_ c: VectorCase) {
    let v = c.value["v"]!
    let picks = PiPicks(
      model: v["picks"]?["model"]?.string, effort: v["picks"]?["effort"]?.string,
      permission: GuiPermission(rawValue: v["picks"]!["permission"]!.string!)!)
    let out = PiRpc.config(
      (v["models"]?.array ?? []).map(\.ordered), picks, levels: v["levels"]?.strings, lang: langOf(c.value["lang"]))
    #expect(JSONValue.array(out.map(\.json.unordered)) == v["out"]!)
  }

  @Test(arguments: cases("commands")) func commands(_ c: VectorCase) {
    #expect(JSONValue.array(PiRpc.commands(c.value["json"]?.parsedText).map(\.json.unordered)) == c.value["out"]!)
  }

  @Test(arguments: cases("waviConfirm")) func waviConfirm(_ c: VectorCase) {
    let out = PiRpc.waviConfirm(c.value["json"]!.parsedText!.object!)
    #expect((out?.json.unordered ?? .null) == c.value["out"]!)
  }

  @Test(arguments: cases("callKey")) func callKey(_ c: VectorCase) {
    #expect(PiRpc.callKey(c.value["tool"]!.string!, c.value["json"]?.parsedText) == c.value["out"]!.string!)
  }

  @Test(arguments: cases("branchMessages")) func branchMessages(_ c: VectorCase) {
    let out = PiRpc.branchMessages(c.value["lines"]!.strings!).map { OrderedJSON.object($0).stringify() }
    #expect(out == c.value["out"]!.strings!)
  }

  @Test(arguments: cases("contextUsage")) func contextUsage(_ c: VectorCase) {
    let out = SessionMeta.parsePiContextUsage(c.value["json"]?.parsedText)
    switch c.value["out"] {
    case nil: #expect(out == nil)
    case .null?: #expect(out == .some(nil))
    case let expected?: #expect(out??.json == expected)
    }
  }

  @Test(arguments: perLang("history")) func history(_ c: VectorCase) {
    let v = c.value["v"]!
    let messages = (v["json"]?.parsedText?.array ?? []).compactMap(\.object)
    let out = PiRpc.historyItems(
      messages, cwd: vectors["cwd"]!.string!, keep: v["keep"] == .bool(true) ? vectorKeep : nil,
      lang: langOf(c.value["lang"]))
    #expect(JSONValue.array(out.map(\.json.unordered)) == v["out"]!)
  }

  @Test(arguments: perLang("branches")) func branches(_ c: VectorCase) {
    let v = c.value["v"]!
    let out = PiRpc.historyItems(
      PiRpc.branchMessages(v["lines"]!.strings!), cwd: vectors["cwd"]!.string!, lang: langOf(c.value["lang"]))
    #expect(JSONValue.array(out.map(\.json.unordered)) == v["out"]!)
  }

  @Test(arguments: perLang("sequences")) func sequence(_ c: VectorCase) {
    let v = c.value["v"]!
    var t = 1_000.0
    let n = PiNormalizer(
      cwd: vectors["cwd"]!.string!,
      now: {
        t += 7
        return t
      }, keep: v["keep"] == .bool(true) ? vectorKeep : nil, lang: langOf(c.value["lang"]))
    func events(_ e: [GuiEvent]) -> JSONValue { .array(e.map(\.json.unordered)) }
    for (i, step) in (v["steps"]?.array ?? []).enumerated() {
      let line = step["line"]?.string.flatMap(OrderedJSON.parse)?.object ?? JSONObject()
      let id = step["id"]?.string ?? ""
      let out: JSONValue
      switch step["op"]?.string {
      case "event": out = events(n.event(line))
      case "request": out = events(n.request(line))
      case "pending": out = n.pending(id)?.json.unordered ?? .null
      case "waitingCalls": out = .array(n.waitingCalls().map(\.json.unordered))
      case "answer":
        let answer = GuiAnswer(vector: step["answer"]!)!
        out =
          n.pending(id).flatMap { PiRpc.answerResponse($0, answer) }.map { OrderedJSON.object($0).unordered } ?? .null
      case "settle": out = events(n.settle(id))
      case "failed": out = events(n.failed(step["message"]!.string!))
      case "dropPrompts": out = events(n.dropPrompts())
      default:
        Issue.record("step \(i): unknown op")
        continue
      }
      #expect(out == step["out"]!, "step \(i) (\(step["op"]?.string ?? ""))")
    }
  }
}
