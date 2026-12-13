// Replays Vectors/session-settings.json (src/shared/session-settings.vectors.test.ts): the phone's 会话设置 for a GUI
// session's pickers and for Claude in a terminal (PRD F22 v1.144).
import Testing

@testable import WaviKit

extension GuiConfigOption {
  init?(vector raw: OrderedJSON) {
    guard let o = raw.object, let id = o["id"]?.string,
      let category = o["category"]?.string.flatMap(Category.init(rawValue:)), let current = o["current"]?.string
    else { return nil }
    self.init(
      id: id, category: category, label: o["label"]?.string ?? "", current: current,
      values: (o["values"]?.array ?? []).map {
        GuiConfigValue(value: $0.object?["value"]?.string ?? "", label: $0.object?["label"]?.string ?? "")
      })
  }
}

private func config(_ raw: OrderedJSON?) -> [GuiConfigOption] {
  (raw?.array ?? []).compactMap(GuiConfigOption.init(vector:))
}

private func strings(_ list: [String]?) -> OrderedJSON { list.map { .array($0.map(OrderedJSON.string)) } ?? .null }

@Test(arguments: OrderedCase.list("session-settings", "gui"))
private func guiRows(_ c: OrderedCase) {
  for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
    let out = SessionSettings.gui(config(c["config"]), lang: lang)
    #expect(OrderedJSON.text(out?.json) == OrderedJSON.text(c["out"]?.object?[key]), "\(key)")
  }
}

@Test(arguments: OrderedCase.list("session-settings", "changes"))
private func guiChanges(_ c: OrderedCase) throws {
  let kind = try #require(c["kind"]?.string.flatMap(SettingKind.init(rawValue:)))
  let out = SessionSettings.guiChanges(config(c["config"]), kind, c["value"]?.string ?? "")
  let json: OrderedJSON =
    out.map { list in .array(list.map { .fields([("option", .string($0.option)), ("value", .string($0.value))]) }) }
    ?? .null
  #expect(json.stringify() == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("session-settings", "terminal"))
private func terminalRows(_ c: OrderedCase) {
  let r = c["reported"]?.object
  for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
    let out = ClaudeTerminalSettings.settings(
      model: r?["model"]?.string, effort: r?["effort"]?.string, permission: r?["permission"]?.string,
      running: c["running"] == .bool(true), lang: lang)
    #expect(OrderedJSON.text(out?.json) == OrderedJSON.text(c["out"]?.object?[key]), "\(key)")
  }
}

@Test(arguments: OrderedCase.list("session-settings", "labels"))
private func modelLabels(_ c: OrderedCase) {
  let id = c["id"]?.string ?? ""
  #expect(ClaudeTerminalSettings.modelLabel(id) == c["label"]?.string)
  #expect(ClaudeTerminalSettings.family(id) == c["family"]?.string)
}

@Test(arguments: OrderedCase.list("session-settings", "screens"))
private func screens(_ c: OrderedCase) {
  let screen = c["screen"]?.string ?? ""
  #expect(ClaudeTerminalSettings.permissionOnScreen(screen) == c["permission"]?.string)
  let rows = ClaudeTerminalSettings.modelPickerRows(screen)
  let rowsJSON: OrderedJSON =
    rows.map { .fields([("names", strings($0.names)), ("cursor", .number(Double($0.cursor)))]) } ?? .null
  #expect(rowsJSON.stringify() == OrderedJSON.text(c["rows"]))
  let moves = ["opus", "sonnet", "haiku", "gpt"].map { ClaudeTerminalSettings.modelPickerMoves(screen, $0) }
  #expect(
    OrderedJSON.array(moves.map { $0.map(OrderedJSON.string) ?? .null }).stringify() == OrderedJSON.text(c["moves"]))
  #expect(ClaudeTerminalSettings.effortOnPicker(screen) == c["effort"]?.string)
  let effortMoves = ["low", "medium", "max", "huge"].map { ClaudeTerminalSettings.effortPickerMoves(screen, $0) }
  #expect(
    OrderedJSON.array(effortMoves.map { $0.map(OrderedJSON.string) ?? .null }).stringify()
      == OrderedJSON.text(c["effortMoves"]))
  #expect(ClaudeTerminalSettings.isSwitchModelPrompt(screen) == (c["switchModel"] == .bool(true)))
}
