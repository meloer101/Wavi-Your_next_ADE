// A session's model, effort and permission for the phone's 会话设置 (PRD F22 v1.144, Figma 64B–64F): a GUI session's
// composer pickers as the phone's three rows (src/shared/session-settings.ts `guiSettings`, `guiSettingChanges`), and
// Claude in a terminal read off its screen and changed by keys for this session only (src/shared/terminal-settings.ts,
// measured in PRD §6.16 on Claude Code 2.1.319: its pickers' `s` keeps a pick to the session; Enter, a number or
// `/model <name>` would save it as the default, so they are never used). Pure; replayed against
// Vectors/session-settings.json (src/shared/session-settings.vectors.test.ts).

extension SessionSettings {
  /// A picker the phone can show: a current value and at most `maxValues` choices, each cut to 100 UTF-16 units.
  static func byCategory(_ config: [GuiConfigOption], _ category: GuiConfigOption.Category) -> GuiConfigOption? {
    guard var option = config.first(where: { $0.category == category }), !option.current.isEmpty,
      !option.values.isEmpty
    else { return nil }
    option.values = option.values.filter { !$0.value.isEmpty && !$0.label.isEmpty }.prefix(maxValues).map {
      GuiConfigValue(value: $0.value.jsSlice(0, 100), label: $0.label.jsSlice(0, 100))
    }
    return option
  }

  /// A GUI session's pickers as the phone's rows (absent ones left out); nil when it has none of them.
  public static func gui(_ config: [GuiConfigOption], lang: Lang) -> SessionSettings? {
    var items: [SessionSetting] = []
    func values(_ option: GuiConfigOption) -> [SettingValue] {
      option.values.map { SettingValue(value: $0.value, label: $0.label) }
    }
    if let model = byCategory(config, .model) {
      items.append(SessionSetting(kind: .model, current: model.current, values: values(model)))
    }
    if let effort = byCategory(config, .thoughtLevel) {
      items.append(SessionSetting(kind: .effort, current: effort.current, values: values(effort)))
    }
    if let permission = byCategory(config, .permission) {
      let plan = byCategory(config, .plan)
      var list = values(permission)
      // 计划 before 自动 (64C), else before 完全访问, at the end when there is neither.
      if plan != nil {
        let before = list.firstIndex { $0.value == "auto" || $0.value == "full-access" } ?? list.count
        list.insert(SettingValue(value: planValue, label: localized("计划", lang)), at: before)
      }
      items.append(
        SessionSetting(
          kind: .permission, current: plan?.current == "on" ? planValue : permission.current, values: list))
    }
    return items.isEmpty ? nil : SessionSettings(items: items, lockedRunning: false, readOnly: false)
  }

  /// The picker changes (option id → value) that set `kind` to `value` in a GUI session; nil when it cannot be set.
  public static func guiChanges(_ config: [GuiConfigOption], _ kind: SettingKind, _ value: String)
    -> [(option: String, value: String)]?
  {
    func pick(_ option: GuiConfigOption?, _ v: String) -> [(option: String, value: String)]? {
      guard let option, option.values.contains(where: { $0.value == v }) else { return nil }
      return [(option.id, v)]
    }
    switch kind {
    case .model: return pick(byCategory(config, .model), value)
    case .effort: return pick(byCategory(config, .thoughtLevel), value)
    case .permission:
      let plan = byCategory(config, .plan)
      if value == planValue { return plan.map { [($0.id, "on")] } }
      guard let level = pick(byCategory(config, .permission), value) else { return nil }
      if let plan, plan.current == "on" { return [(plan.id, "off")] + level }
      return level
    }
  }
}

/// Claude Code's TUI, read and driven for the phone's 会话设置.
public enum ClaudeTerminalSettings {
  public enum Key {
    public static let down = "\u{1b}[B"
    public static let up = "\u{1b}[A"
    public static let left = "\u{1b}[D"
    public static let right = "\u{1b}[C"
    public static let shiftTab = "\u{1b}[Z"
    public static let esc = "\u{1b}"
    public static let modelPicker = "\u{1b}p"
    public static let sessionOnly = "s"
  }

  /// Claude's own names for the families its `/model` picker lists (2.1.319), in its order.
  public static let models = ["opus", "fable", "sonnet", "haiku"]
  public static let efforts = ["low", "medium", "high", "xhigh", "max"]
  /// The gap between a slash command's keys (send-protocol.ts `SLASH_KEY_GAP_MS`, §6.9).
  public static let slashKeyGapMs = 150
  /// shift+tab's cycle, in order (2.1.319): manual → accept edits → plan → auto → manual.
  public static let permissions = ["default", "acceptEdits", "plan", "auto"]

  static func permissionLabel(_ value: String, lang: Lang) -> String {
    switch value {
    case "default": localized("询问", lang)
    case "acceptEdits": localized("接受编辑", lang)
    case "plan": localized("计划", lang)
    case "auto": localized("自动", lang)
    default: value
    }
  }

  /// `charAt(0).toUpperCase() + slice(1)`.
  static func cap(_ s: String) -> String {
    guard let first = s.utf16.first else { return s }
    return JSText.string([first]).uppercased() + s.jsSlice(1)
  }

  static func isAsciiDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }
  static func isAsciiLower(_ u: UInt16) -> Bool { u >= 0x61 && u <= 0x7A }
  /// JavaScript's `\w` without the `u` flag.
  static func isWord(_ u: UInt16) -> Bool {
    isAsciiDigit(u) || isAsciiLower(u) || (u >= 0x41 && u <= 0x5A) || u == 0x5F
  }

  /// `claude-opus-5-5` → `Opus 5.5`, `claude-haiku-4-5-20251001` → `Haiku 4.5` (a date is no minor version); the family
  /// name alone when there is no version (`/claude-([a-z]+)-(\d+)(?:-(\d{1,2})(?!\d))?/`).
  public static func modelLabel(_ id: String) -> String {
    let u = Array(id.utf16)
    let prefix = Array("claude-".utf16)
    var start = 0
    while start + prefix.count <= u.count {
      defer { start += 1 }
      guard Array(u[start..<start + prefix.count]) == prefix else { continue }
      var i = start + prefix.count
      let familyStart = i
      while i < u.count, isAsciiLower(u[i]) { i += 1 }
      guard i > familyStart, i < u.count, u[i] == 0x2D else { continue }
      let family = JSText.string(Array(u[familyStart..<i]))
      i += 1
      let majorStart = i
      while i < u.count, isAsciiDigit(u[i]) { i += 1 }
      guard i > majorStart else { continue }
      let major = JSText.string(Array(u[majorStart..<i]))
      var minor = ""
      if i < u.count, u[i] == 0x2D {
        let minorStart = i + 1
        var j = minorStart
        while j < u.count, j < minorStart + 2, isAsciiDigit(u[j]) { j += 1 }
        // One or two digits not followed by another digit; with backtracking a 3+ digit run gives none.
        if j > minorStart, j == u.count || !isAsciiDigit(u[j]) { minor = JSText.string(Array(u[minorStart..<j])) }
      }
      return "\(cap(family)) \(major)\(minor.isEmpty ? "" : ".\(minor)")"
    }
    return cap(id)
  }

  /// The family of a model id or alias (`claude-sonnet-5-5` → sonnet), when Claude's picker lists it.
  public static func family(_ id: String?) -> String? {
    guard let id, !id.isEmpty else { return nil }
    let lower = id.lowercased()
    return models.first { lower.contains($0) }
  }

  /// The permission mode the footer shows (`⏵⏵ accept edits on`, `⏸ plan mode on`, …); nil when none is shown.
  public static func permissionOnScreen(_ screen: String) -> String? {
    let lines = screen.components(separatedBy: "\n")
    let tail = lines.suffix(6).joined(separator: "\n")
    if tail.contains("⏵⏵ accept edits on") { return "acceptEdits" }
    if tail.contains("⏸ plan mode on") { return "plan" }
    if tail.contains("⏵⏵ auto mode on") { return "auto" }
    if tail.contains("⏸ manual mode on") { return "default" }
    return nil
  }

  /// What Claude last reported (hooks, statusLine): the rows of the phone's 会话设置. A value Claude has not reported
  /// leaves its row out (never a guess).
  public static func settings(model: String?, effort: String?, permission: String?, running: Bool, lang: Lang)
    -> SessionSettings?
  {
    var items: [SessionSetting] = []
    if let family = family(model), let model {
      items.append(
        SessionSetting(
          kind: .model, current: family,
          values: models.map { SettingValue(value: $0, label: $0 == family ? modelLabel(model) : cap($0)) }))
    }
    if let effort, efforts.contains(effort) {
      items.append(
        SessionSetting(
          kind: .effort, current: effort,
          values: efforts.map { SettingValue(value: $0, label: GuiChat.effortLabel($0, lang: lang)) }))
    }
    if let permission, permissions.contains(permission) {
      items.append(
        SessionSetting(
          kind: .permission, current: permission,
          values: permissions.map { SettingValue(value: $0, label: permissionLabel($0, lang: lang)) }))
    }
    return items.isEmpty ? nil : SessionSettings(items: items, lockedRunning: running, readOnly: false)
  }

  /// The `/model` picker's rows (`❯ 2. Opus  Opus 5.5 · …`): each row's first word, lowercased, and the cursor's row.
  public static func modelPickerRows(_ screen: String) -> (names: [String], cursor: Int)? {
    guard screen.contains("Select model") else { return nil }
    var names: [String] = []
    var cursor = -1
    for line in screen.components(separatedBy: "\n") {
      guard let row = pickerRow(line) else { continue }
      if row.marked { cursor = names.count }
      names.append(row.name.lowercased())
    }
    return !names.isEmpty && cursor >= 0 ? (names, cursor) : nil
  }

  /// `/^\s*(❯)?\s*\d+\.\s+(\S+)/`.
  static func pickerRow(_ line: String) -> (marked: Bool, name: String)? {
    let u = Array(line.utf16)
    var i = 0
    func spaces() { while i < u.count, JSText.isWhitespace(u[i]) { i += 1 } }
    spaces()
    var marked = false
    if i < u.count, u[i] == 0x276F {
      marked = true
      i += 1
    }
    spaces()
    let digits = i
    while i < u.count, isAsciiDigit(u[i]) { i += 1 }
    guard i > digits, i < u.count, u[i] == 0x2E else { return nil }
    i += 1
    let gap = i
    spaces()
    guard i > gap else { return nil }
    let word = i
    while i < u.count, !JSText.isWhitespace(u[i]) { i += 1 }
    guard i > word else { return nil }
    return (marked, JSText.string(u[word..<i]))
  }

  /// The keys that move the `/model` picker's cursor onto `family`; nil when the picker does not list it.
  public static func modelPickerMoves(_ screen: String, _ family: String) -> String? {
    guard let rows = modelPickerRows(screen), let target = rows.names.firstIndex(of: family) else { return nil }
    let steps = target - rows.cursor
    return String(repeating: steps > 0 ? Key.down : Key.up, count: abs(steps))
  }

  /// The UTF-16 offset of the first `\b<word>\b` in `units` (ASCII word characters), or nil.
  static func wordAt(_ units: [UInt16], _ word: [UInt16], from: Int = 0) -> Int? {
    guard units.count >= word.count else { return nil }
    var i = from
    while i + word.count <= units.count {
      if Array(units[i..<i + word.count]) == word, i == 0 || !isWord(units[i - 1]),
        i + word.count == units.count || !isWord(units[i + word.count])
      {
        return i
      }
      i += 1
    }
    return nil
  }

  /// `/\blow\s+medium\s+high\b/`.
  static func isEffortLine(_ units: [UInt16]) -> Bool {
    var from = 0
    while let low = wordAt(units, Array("low".utf16), from: from) {
      from = low + 1
      var i = low + 3
      var ok = true
      for next in ["medium", "high"] {
        let gap = i
        while i < units.count, JSText.isWhitespace(units[i]) { i += 1 }
        let w = Array(next.utf16)
        guard i > gap, i + w.count <= units.count, Array(units[i..<i + w.count]) == w else {
          ok = false
          break
        }
        i += w.count
      }
      // `\b` after high; `medium` needs none (whitespace follows).
      if ok, i == units.count || !isWord(units[i]) { return true }
    }
    return false
  }

  /// The level under the `/effort` picker's ▲ (the levels line sits right under the ▲ line).
  public static func effortOnPicker(_ screen: String) -> String? {
    let lines = screen.components(separatedBy: "\n").map { Array($0.utf16) }
    guard lines.count > 1 else { return nil }
    for i in 1..<lines.count {
      let labels = lines[i]
      guard isEffortLine(labels) else { continue }
      guard let at = lines[i - 1].firstIndex(of: 0x25B2) else { return nil }
      var best: String?
      var distance = Double.infinity
      for level in efforts {
        guard let start = wordAt(labels, Array(level.utf16)) else { continue }
        let d = abs(Double(start) + Double(level.utf16.count) / 2 - Double(at))
        if d < distance {
          best = level
          distance = d
        }
      }
      return best
    }
    return nil
  }

  /// The keys that move the `/effort` picker from what it shows to `target`; nil when it shows no level.
  public static func effortPickerMoves(_ screen: String, _ target: String) -> String? {
    guard let now = effortOnPicker(screen), let from = efforts.firstIndex(of: now),
      let to = efforts.firstIndex(of: target)
    else { return nil }
    let steps = to - from
    return String(repeating: steps > 0 ? Key.right : Key.left, count: abs(steps))
  }

  /// Claude asks again before switching a conversation's model ("Switch model?", 1 Yes / 2 No).
  public static func isSwitchModelPrompt(_ screen: String) -> Bool { screen.contains("Switch model?") }

  /// What Claude prints once a pick is kept to the session (2.1.319: "… for this session only").
  public static func keptToSession(_ screen: String) -> Bool { screen.contains("this session only") }
}
