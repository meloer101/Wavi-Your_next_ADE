// A session's model, effort and permission as the phone shows and changes them (PRD F22 v1.144, Figma 64B–64F): the
// validating half of src/shared/session-settings.ts (the GUI picker mapping is not ported yet). Replayed against
// Vectors/remote.json (window sessions carry them).

public enum SettingKind: String, CaseIterable, Hashable, Sendable {
  case model, effort, permission
}

public struct SettingValue: Hashable, Sendable {
  public var value: String
  public var label: String
}

public struct SessionSetting: Hashable, Sendable {
  public var kind: SettingKind
  public var current: String
  public var values: [SettingValue]
}

public struct SessionSettings: Hashable, Sendable {
  /// In the order the phone lists them: model, effort, permission.
  public var items: [SessionSetting]
  /// Nothing can change right now: a terminal session's agent is mid-turn (64E).
  public var lockedRunning: Bool
  /// Shown, never changed (64F).
  public var readOnly: Bool

  static let maxValues = 40
  /// The plan switch shows on the permission page as one more choice (64C).
  public static let planValue = "plan"

  /// A short single line: 1–`max` UTF-16 units, no control characters.
  static func text(_ raw: OrderedJSON?, _ max: Int) -> String? {
    guard let s = raw?.string, !s.isEmpty, s.jsLength <= max, !s.utf16.contains(where: { $0 < 32 || $0 == 127 })
    else { return nil }
    return s
  }

  /// A setting value from the phone or the window: a short single line.
  public static func settingValue(_ raw: OrderedJSON?) -> String? { text(raw, 100) }

  /// The window's settings for one session, validated; nil when anything is off.
  public static func parse(_ raw: OrderedJSON?) -> SessionSettings? {
    guard let v = raw?.object, let list = v["items"]?.array, list.count <= SettingKind.allCases.count else {
      return nil
    }
    var items: [SessionSetting] = []
    for it in list {
      let r = it.object
      guard let r, let kind = r["kind"]?.string.flatMap(SettingKind.init(rawValue:)),
        let current = text(r["current"], 100), let raw = r["values"]?.array, raw.count <= maxValues
      else { return nil }
      var values: [SettingValue] = []
      for x in raw {
        guard let value = text(x.object?["value"], 100), let label = text(x.object?["label"], 100) else { return nil }
        values.append(SettingValue(value: value, label: label))
      }
      items.append(SessionSetting(kind: kind, current: current, values: values))
    }
    var out = SessionSettings(items: items, lockedRunning: false, readOnly: false)
    if v["locked"] == .string("running") {
      out.lockedRunning = true
    } else if v["locked"] != nil {
      return nil
    }
    if v["readOnly"] == .bool(true) {
      out.readOnly = true
    } else if v["readOnly"] != nil {
      return nil
    }
    return out
  }

  public var json: OrderedJSON {
    .fields([
      (
        "items",
        .array(
          items.map { item in
            .fields([
              ("kind", .string(item.kind.rawValue)), ("current", .string(item.current)),
              (
                "values",
                .array(item.values.map { .fields([("value", .string($0.value)), ("label", .string($0.label))]) })
              ),
            ])
          })
      ),
      ("locked", lockedRunning ? .string("running") : nil), ("readOnly", readOnly ? .bool(true) : nil),
    ])
  }
}
