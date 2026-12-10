// Replays Vectors/claude-stream.json (src/main/gui/claude-stream.vectors.test.ts): the stream-json normalizer on the
// cases of claude-stream.test.ts and fake-claude.mjs's messages, the prompts, pickers, control requests and answers,
// the workflow and task trackers, and the Claude stream context readings, in both languages.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("claude-stream", as: JSONValue.self).expandingRuns

private func section(_ name: String) -> [VectorCase] {
  (vectors[name]?.array ?? []).enumerated().map { i, v in
    VectorCase(name: "\(name) \(i): \(v["name"]?.string ?? "")", value: v)
  }
}

private let langs: [(Lang, String)] = [(.zh, "zh"), (.en, "en")]

/// A vector's JSON text field as an object (`{}` when it is not one).
private func object(_ v: JSONValue, _ key: String = "json") -> JSONObject {
  v[key]?.parsedText?.object ?? JSONObject()
}

private func pending(_ v: JSONValue, requestId: String = "r") -> ClaudePending {
  ClaudePending(
    requestId: requestId, tool: v["tool"]!.string!, input: object(v, "input"),
    suggestions: v["suggestions"]?.parsedText?.array ?? [])
}

private func text(_ object: JSONObject?) -> JSONValue {
  object.map { .string(OrderedJSON.object($0).stringify()) } ?? .string("null")
}

extension GuiWorkflowCall {
  fileprivate var json: OrderedJSON {
    .fields([
      ("name", .string(name)),
      (
        "phases",
        .array(phases.map { .fields([("title", .string($0.title)), ("detail", $0.detail.map(OrderedJSON.string))]) })
      ),
    ])
  }
}

extension ClaudePickerState {
  fileprivate init(vector j: JSONValue) {
    self.init(
      model: j["model"]?.string, effort: j["effort"]?.string, mode: j["mode"]?.string,
      level: j["level"]?.string.flatMap(GuiPermission.init(rawValue:)), fast: j["fast"]?.bool,
      fastBlocked: j["fastBlocked"]?.string, ultracode: j["ultracode"]?.bool,
      ultracodeAvailable: j["ultracodeAvailable"]?.bool)
  }
}

@Suite struct ClaudeStreamTests {
  @Test(arguments: section("fastHint")) func fastHint(_ c: VectorCase) {
    for (lang, key) in langs {
      #expect(ClaudeStream.claudeFastHint(c.value["reason"]?.string, lang: lang) == c.value[key]!.string)
    }
  }

  @Test(arguments: section("asTranscriptLine")) func asTranscriptLine(_ c: VectorCase) {
    let line = ClaudeStream.asTranscriptLine(object(c.value), cwd: c.value["cwd"]!.string!)
    #expect(text(line) == c.value["out"]!)
  }

  @Test(arguments: section("permissionDiff")) func permissionDiff(_ c: VectorCase) {
    let out = ClaudeStream.permissionDiff(c.value["tool"]!.string!, object(c.value), cwd: c.value["cwd"]?.string)
    #expect((out?.json.unordered ?? .null) == c.value["out"]!)
  }

  @Test(arguments: section("workflowCall")) func workflowCall(_ c: VectorCase) {
    #expect(ClaudeStream.workflowCall(object(c.value)).json.unordered == c.value["out"]!)
  }

  @Test(arguments: section("promptOf")) func promptOf(_ c: VectorCase) {
    for (lang, key) in langs {
      let prompt = ClaudeStream.promptOf(
        pending(c.value), description: c.value["description"]?.string, cwd: c.value["cwd"]?.string, lang: lang)
      #expect(prompt.json.unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("commandsOf")) func commandsOf(_ c: VectorCase) {
    let out = ClaudeStream.commandsOf(c.value["json"]!.parsedText!.array!)
    #expect(OrderedJSON.array(out.map(\.json)).unordered == c.value["out"]!)
  }

  @Test(arguments: section("markSkills")) func markSkills(_ c: VectorCase) {
    let commands = (c.value["commands"]!.array!).map {
      GuiCommand(name: $0["name"]!.string!, description: $0["description"]!.string!, kind: .command)
    }
    let out = ClaudeStream.markSkills(commands, skills: Set(c.value["skills"]!.strings!))
    #expect(OrderedJSON.array(out.map(\.json)).unordered == c.value["out"]!)
  }

  @Test(arguments: section("claudeConfig")) func claudeConfig(_ c: VectorCase) {
    let state = ClaudePickerState(vector: c.value["current"]!)
    for (lang, key) in langs {
      let out = ClaudeStream.claudeConfig(object(c.value), state, lang: lang)
      #expect(OrderedJSON.array(out.map(\.json)).unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("settingsUltracode")) func settingsUltracode(_ c: VectorCase) {
    let out = ClaudeStream.settingsUltracode(object(c.value))
    let expected = c.value["out"]!
    #expect(out?.on == expected["on"]?.bool)
    #expect(out?.available == expected["available"]?.bool)
  }

  @Test(arguments: section("claudeConfigRequest")) func claudeConfigRequest(_ c: VectorCase) {
    let v = c.value
    let out = ClaudeStream.claudeConfigRequest(
      v["id"]!.string!, v["value"]!.string!,
      level: v["level"]?.string.flatMap(GuiPermission.init(rawValue:)) ?? .ask, ultracode: v["ultracode"]?.bool)
    #expect(text(out) == v["out"]!)
  }

  @Test(arguments: section("claudeAnswerResponse")) func claudeAnswerResponse(_ c: VectorCase) throws {
    let answer = try #require(GuiValidate.parseGuiAnswer(c.value["answer"]!.ordered))
    #expect(text(ClaudeStream.claudeAnswerResponse(pending(c.value), answer)) == c.value["out"]!)
  }

  @Test(arguments: section("streams")) func streams(_ c: VectorCase) {
    let v = c.value
    for (lang, key) in langs {
      let normalizer = ClaudeStreamNormalizer(
        cwd: v["cwd"]!.string!, lang: lang, now: { 1_700_000_000_000 },
        keep: v["keep"] == .bool(true) ? vectorKeep : nil)
      let expected = v[key]!.array!
      for (i, step) in v["steps"]!.array!.enumerated() {
        let out: JSONValue
        if let json = step["json"] {
          out = OrderedJSON.array(normalizer.push(json.parsedText!.object!).map(\.json)).unordered
        } else if let id = step["settle"]?.string {
          out = OrderedJSON.array(normalizer.settle(id).map(\.json)).unordered
        } else {
          let p = normalizer.pending(step["pending"]!.string!)
          out =
            p.map {
              JSONValue.object([
                "requestId": .string($0.requestId), "tool": .string($0.tool),
                "input": .string(OrderedJSON.object($0.input).stringify()),
                "suggestions": .string(OrderedJSON.array($0.suggestions).stringify()),
              ])
            } ?? .null
        }
        #expect(out == expected[i], "\(lang) step \(i)")
      }
    }
  }

  @Test(arguments: section("workflowTracker")) func workflowTracker(_ c: VectorCase) {
    var clock = 0.0
    let tracker = ClaudeWorkflowTracker(now: { clock })
    for (i, step) in c.value["steps"]!.array!.enumerated() {
      clock = step["clock"]!.number!
      let out = tracker.push(step["json"]!.parsedText!.object!)
      #expect((out.map { JSONValue.array($0.map(\.json)) } ?? .null) == step["out"]!, "step \(i)")
    }
    #expect(JSONValue.array(tracker.runs().map(\.json)) == c.value["runs"]!)
  }

  @Test(arguments: section("taskTracker")) func taskTracker(_ c: VectorCase) {
    let tracker = ClaudeTaskTracker()
    for (i, step) in c.value["steps"]!.array!.enumerated() {
      #expect(tracker.push(step["json"]!.parsedText!.object!) == step["out"]!.bool!, "step \(i)")
      #expect(tracker.open() == step["open"]!.bool!, "step \(i)")
    }
  }

  @Test(arguments: section("streamTokens")) func streamTokens(_ c: VectorCase) {
    let out = SessionMeta.claudeStreamTokens(c.value["json"]!.parsedText)
    let expected = c.value["out"]!
    #expect(out?.used == expected["used"]?.number)
    #expect(out?.model == expected["model"]?.string)
  }

  @Test(arguments: section("streamWindow")) func streamWindow(_ c: VectorCase) {
    let out = SessionMeta.claudeStreamWindow(c.value["json"]!.parsedText, model: c.value["model"]?.string)
    #expect(out == c.value["out"]!.number)
  }

  @Test(arguments: section("streamContext")) func streamContext(_ c: VectorCase) {
    let reply = c.value["reply"]!
    let rule = c.value["rule"].map(AutoCompactRule.init(json:)) ?? AutoCompactRule(enabled: true)
    let out = SessionMeta.claudeStreamContext(
      ClaudeStreamTokens(model: reply["model"]?.string, used: reply["used"]!.number!),
      windowTokens: c.value["window"]!.number!, rule: rule)
    #expect(out.json == c.value["out"]!)
  }
}
