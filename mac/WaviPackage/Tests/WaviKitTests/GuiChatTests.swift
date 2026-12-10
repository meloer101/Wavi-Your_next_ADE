// Replays Vectors/gui-chat.json (src/shared/gui-chat.vectors.test.ts): the pickers, picks, labels, `/` menu matching,
// and GuiState.apply (applyGuiEvent) on event sequences.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("gui-chat", as: JSONValue.self)

private func section(_ name: String) -> [VectorCase] {
  (vectors[name]?.array ?? []).enumerated().map { i, v in
    VectorCase(name: "\(name) \(i): \(v["name"]?.string ?? "")", value: v)
  }
}

private let langs: [(Lang, String)] = [(.zh, "zh"), (.en, "en")]

@Suite struct GuiChatTests {
  @Test(arguments: section("permissions")) func permissions(_ c: VectorCase) {
    let level = GuiPermission(rawValue: c.value["level"]!.string!)!
    #expect(level.claudeMode == c.value["claudeMode"]!.string!)
    for (lang, key) in langs { #expect(level.label(lang) == c.value[key]!.string!) }
  }

  @Test func permissionOrder() {
    #expect(GuiPermission.allCases.map(\.rawValue) == section("permissions").map { $0.value["level"]!.string! })
  }

  @Test(arguments: section("claudeLevel")) func claudeLevel(_ c: VectorCase) {
    let before = c.value["before"]?.string.flatMap(GuiPermission.init(rawValue:))
    #expect(GuiPermission.claudeLevel(c.value["mode"]?.string, before: before).rawValue == c.value["out"]!.string!)
  }

  @Test(arguments: section("modelId")) func modelId(_ c: VectorCase) {
    #expect(GuiChat.isModelId(c.value["id"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: section("permissionOption")) func permissionOption(_ c: VectorCase) {
    let levels = c.value["levels"]!.strings!.compactMap(GuiPermission.init(rawValue:))
    let current = GuiPermission(rawValue: c.value["current"]!.string!)!
    for (lang, key) in langs {
      #expect(GuiChat.permissionOption(levels, current, lang: lang).json.unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("planOption")) func planOption(_ c: VectorCase) {
    for (lang, key) in langs {
      #expect(GuiChat.planOption(c.value["on"]!.bool!, lang: lang).json.unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("fastOption")) func fastOption(_ c: VectorCase) {
    for (lang, key) in langs {
      let option = GuiChat.fastOption(c.value["on"]!.bool!, hint: c.value["hint"]?.string, lang: lang)
      #expect(option.json.unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("ultracodeOption")) func ultracodeOption(_ c: VectorCase) {
    for (lang, key) in langs {
      #expect(GuiChat.ultracodeOption(c.value["on"]!.bool!, lang: lang).json.unordered == c.value[key]!)
    }
  }

  @Test(arguments: section("effortLabel")) func effortLabel(_ c: VectorCase) {
    for (lang, key) in langs {
      #expect(
        GuiChat.effortLabel(c.value["value"]!.string!, own: c.value["own"]?.string, lang: lang) == c.value[key]!.string!
      )
    }
  }

  @Test(arguments: section("picksOf")) func picksOf(_ c: VectorCase) {
    let config = c.value["config"]!.array!.compactMap(GuiConfigOption.init(vector:))
    #expect(GuiChat.picksOf(config).json.unordered == c.value["out"]!)
  }

  @Test(arguments: section("sanitizeGuiPicks")) func sanitizeGuiPicks(_ c: VectorCase) {
    let out = GuiChat.sanitizeGuiPicks(c.value["json"]!.parsedText, agents: Set(c.value["agents"]!.strings!))
    #expect(out.json(\.json).unordered == c.value["out"]!)
  }

  @Test(arguments: section("composerPickers")) func composerPickers(_ c: VectorCase) {
    let config = c.value["config"]!.array!.compactMap(GuiConfigOption.init(vector:))
    #expect(GuiChat.composerPickers(config).map(\.id) == c.value["out"]!.strings!)
  }

  @Test(arguments: section("matchCommands")) func matchCommands(_ c: VectorCase) {
    let commands = vectors["commands"]!.strings!.map { GuiCommand(name: $0, description: "") }
    let out = GuiChat.matchCommands(commands, c.value["typed"]!.string!, limit: c.value["limit"]?.int ?? 50)
    #expect(out.map(\.name) == c.value["out"]!.strings!)
  }

  @Test(arguments: section("canEdit")) func canEdit(_ c: VectorCase) {
    let agent = c.value["agent"]!.string!
    #expect(GuiChat.guiCanEdit(agent) == c.value["edit"]!.bool!)
    #expect(GuiChat.guiCanRewindFiles(agent) == c.value["rewindFiles"]!.bool!)
  }

  @Test(arguments: section("reduce")) func reduce(_ c: VectorCase) {
    let events = c.value["events"]!.array!
    let states = c.value["states"]!.array!
    #expect(events.count == states.count)
    var state = GuiState()
    for (i, (event, expected)) in zip(events, states).enumerated() {
      let decoded = GuiEvent(vector: event)
      #expect(decoded != nil, "event \(i)")
      if let decoded {
        #expect(decoded.json.unordered == event, "event \(i) reads back")
        state.apply(decoded)
      }
      #expect(state.json.unordered == expected, "state after event \(i)")
    }
  }
}
