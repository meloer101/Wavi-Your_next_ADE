// Replays Vectors/gui-catalog.json (src/main/gui/catalog.vectors.test.ts): each agent's model answer as a catalog, and
// the agents that are asked. The failure texts are checked here in both languages.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("gui-catalog", as: JSONValue.self)

private func cases(_ section: String) -> [VectorCase] {
  (vectors[section]?.array ?? []).enumerated().map { VectorCase(name: "\(section) \($0)", value: $1) }
}

/// The TS shape of a catalog (null for none).
private func json(_ catalog: GuiModelCatalog?) -> JSONValue {
  guard let catalog else { return .null }
  var o: [String: JSONValue] = [
    "models": .array(catalog.models.map { .object(["value": .string($0.value), "label": .string($0.label)]) })
  ]
  if let current = catalog.current { o["current"] = .string(current) }
  return .object(o)
}

@Suite struct GuiCatalogTests {
  @Test func asksTheSameAgents() {
    #expect(CliAgent.allCases.filter(GuiCatalog.agents.contains).map(\.rawValue) == vectors["agents"]?.strings)
  }

  @Test(arguments: cases("claude")) func claude(_ c: VectorCase) {
    let out = GuiCatalog.claudeCatalog(c.value["input"]!.ordered.object!, lang: .zh)
    #expect(json(out) == c.value["out"])
  }

  @Test(arguments: cases("codex")) func codex(_ c: VectorCase) {
    let out = GuiCatalog.codexCatalog(c.value["input"]!.ordered.array!, lang: .zh)
    #expect(json(out) == c.value["out"])
  }

  @Test(arguments: cases("grok")) func grok(_ c: VectorCase) {
    #expect(json(GuiCatalog.grokCatalog(c.value["input"]!.ordered.object!)) == c.value["out"])
  }

  @Test(arguments: cases("cursor")) func cursor(_ c: VectorCase) {
    #expect(json(GuiCatalog.cursorCatalog(c.value["input"]!.string!)) == c.value["out"])
  }

  @Test(arguments: cases("pi")) func pi(_ c: VectorCase) {
    let out = GuiCatalog.piCatalog(c.value["models"]!.ordered.array!, state: c.value["state"]!.ordered.object!)
    #expect(json(out) == c.value["out"])
  }

  @Test func failureTexts() {
    #expect(GuiCatalog.exited("2", lang: .zh) == "退出了（退出码 2）")
    #expect(GuiCatalog.exited("?", lang: .en) == "Exited (exit code ?)")
    #expect(GuiCatalog.noAnswer(.zh) == "没有在 15 秒内回答")
    #expect(GuiCatalog.noAnswer(.en) == "Didn't answer within 15 seconds")
    #expect(GuiCatalog.notFound("cursor-agent", lang: .zh) == "没有找到 cursor-agent")
    #expect(GuiCatalog.notFound("pi", lang: .en) == "Can't find pi")
    #expect(GuiCatalog.noModels(.zh) == "没有列出模型")
    #expect(GuiCatalog.noModels(.en) == "No models listed")
  }
}
