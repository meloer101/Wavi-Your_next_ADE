// An agent's models for an empty GUI session's agent menu (PRD F23 v1.159, Figma 65B), asked without starting a
// conversation: the pure half of src/main/gui/catalog.ts — what each agent's answer says, as a catalog, the agents that
// are asked, and the failure texts. The asking (a short-lived process per agent) is WaviCore's GuiCatalogProbe.
// Replayed against Vectors/gui-catalog.json.

public enum GuiCatalog {
  /// The agents asked (`CATALOG_AGENTS`); any other answers `unsupported`.
  public static let agents: Set<CliAgent> = [.claude, .codex, .grok, .cursor, .pi]

  /// A non-empty string (catalog.ts `str`).
  private static func str(_ value: OrderedJSON?) -> String? {
    guard let s = value?.string, !s.isEmpty else { return nil }
    return s
  }

  private static func fromModelOption(_ config: [GuiConfigOption]) -> GuiModelCatalog? {
    guard let model = config.first(where: { $0.category == .model }), !model.values.isEmpty else { return nil }
    return GuiModelCatalog(models: model.values, current: model.current)
  }

  /// Claude's `initialize` answer (its picker without 「Default」, claudeConfig).
  public static func claudeCatalog(_ initialize: JSONObject, lang: Lang) -> GuiModelCatalog? {
    fromModelOption(ClaudeStream.claudeConfig(initialize, ClaudePickerState(), lang: lang))
  }

  /// Codex's `model/list` data.
  public static func codexCatalog(_ models: [OrderedJSON], lang: Lang) -> GuiModelCatalog? {
    fromModelOption(CodexAppServer.config(models, CodexCurrent(), lang: lang))
  }

  /// Grok's ACP `initialize` result: `_meta.modelState` (grok 1.0.77).
  public static func grokCatalog(_ result: JSONObject) -> GuiModelCatalog? {
    let state = result["_meta"]?.object?["modelState"]?.object
    let list = (state?["availableModels"]?.array ?? []).compactMap(\.object)
    let models = list.compactMap { m -> GuiConfigValue? in
      guard let value = str(m["modelId"]) else { return nil }
      return GuiConfigValue(value: value, label: str(m["name"]) ?? value)
    }
    if models.isEmpty { return nil }
    return GuiModelCatalog(models: models, current: str(state?["currentModelId"]))
  }

  /// `cursor-agent models`: `id - Name`, the default marked `(default)`, the one in use `(current)`.
  public static func cursorCatalog(_ output: String) -> GuiModelCatalog? {
    var current: String?
    var fallback: String?
    var models: [GuiConfigValue] = []
    for raw in Array(output.utf16).split(separator: 0x0A, omittingEmptySubsequences: false) {
      guard let (value, rest) = cursorLine(JSText.trim(raw)) else { continue }
      if contains(rest, currentMark) { current = value }
      if contains(rest, defaultMark) { fallback = value }
      models.append(GuiConfigValue(value: value, label: JSText.string(JSText.trim(withoutMarks(rest)))))
    }
    if models.isEmpty { return nil }
    return GuiModelCatalog(models: models, current: current ?? fallback)
  }

  private static let currentMark = Array("(current)".utf16)
  private static let defaultMark = Array("(default)".utf16)

  private static func contains(_ units: ArraySlice<UInt16>, _ mark: [UInt16]) -> Bool {
    units.indices.contains { units[$0...].starts(with: mark) }
  }

  /// `/^(\S+) - (.+?)\s*$/` on a trimmed line: the id and the rest.
  private static func cursorLine(_ line: ArraySlice<UInt16>) -> (String, ArraySlice<UInt16>)? {
    let end = line.firstIndex(where: JSText.isWhitespace) ?? line.endIndex
    guard end > line.startIndex, line.endIndex - end >= 3, line[end] == 0x20, line[end + 1] == 0x2D,
      line[end + 2] == 0x20
    else { return nil }
    // `.` takes no line terminator; the rest has no trailing whitespace (the line is trimmed).
    let rest = line[(end + 3)...]
    let terminators: Set<UInt16> = [0x0A, 0x0D, 0x2028, 0x2029]
    guard !rest.isEmpty, !rest.contains(where: terminators.contains) else { return nil }
    return (JSText.string(line[..<end]), rest)
  }

  /// `rest.replace(/\s*\((default|current)\)/g, '')`.
  private static func withoutMarks(_ units: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var out: [UInt16] = []
    var i = units.startIndex
    while i < units.endIndex {
      if let mark = [defaultMark, currentMark].first(where: { units[i...].starts(with: $0) }) {
        while let last = out.last, JSText.isWhitespace(last) { out.removeLast() }
        i += mark.count
      } else {
        out.append(units[i])
        i += 1
      }
    }
    return ArraySlice(out)
  }

  /// Pi's rpc `get_available_models` models and `get_state` data; a model is `provider/id`, as `--model` takes it.
  public static func piCatalog(_ models: [OrderedJSON], state: JSONObject) -> GuiModelCatalog? {
    let values = models.compactMap(\.object).compactMap { m -> GuiConfigValue? in
      guard let provider = str(m["provider"]), let id = str(m["id"]) else { return nil }
      return GuiConfigValue(value: "\(provider)/\(id)", label: str(m["name"]) ?? id)
    }
    if values.isEmpty { return nil }
    var current: String?
    if let now = state["model"]?.object, let provider = str(now["provider"]), let id = str(now["id"]) {
      current = "\(provider)/\(id)"
    }
    return GuiModelCatalog(models: values, current: current)
  }

  // MARK: - Failure texts (shown with 重试)

  /// The probe's process ended before it answered; `code` is "?" when a signal ended it.
  public static func exited(_ code: String, lang: Lang) -> String { localized("退出了（退出码 \(code)）", lang) }
  public static func noAnswer(_ lang: Lang) -> String { localized("没有在 15 秒内回答", lang) }
  public static func notFound(_ binary: String, lang: Lang) -> String { localized("没有找到 \(binary)", lang) }
  public static func noModels(_ lang: Lang) -> String { localized("没有列出模型", lang) }
}
