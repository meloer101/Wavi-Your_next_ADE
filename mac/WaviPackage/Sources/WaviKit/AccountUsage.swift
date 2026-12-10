// The account's plan usage as the CLIs themselves answer for it (PRD F11, §6.6 / §6.7): the port of the account part of
// src/shared/session-meta.ts (parseClaudeAccountUsage, parseCodexAccountRateLimits, sameUsage, windowKey, the usage
// alert levels and the account states). SessionMeta.swift holds the statusLine part and the shared types.
// Tests/WaviKitTests/Vectors/account-usage.json holds the TS outputs.

/// A Wavi usage alert level: one alert per window per period at each.
public enum UsageAlertLevel: Int, CaseIterable, Comparable, Hashable, Sendable {
  case p75 = 75
  case p90 = 90
  case p100 = 100

  public static func < (a: UsageAlertLevel, b: UsageAlertLevel) -> Bool { a.rawValue < b.rawValue }
}

public struct UsageAlert: Hashable, Sendable {
  public var vendor: CliAgent
  public var minutes: Double
  public var scope: String?
  public var percent: Double
  public var level: UsageAlertLevel
  public var resetsAt: Double?
}

/// What the last ask of the account said (PRD F11 · 额度页): `ok`, or why there are no plan figures.
public enum UsageAccountState: String, CaseIterable, Hashable, Sendable {
  case ok
  case signedOut = "signed-out"
  case apiKey = "api-key"
  case noPlan = "no-plan"
  case outdated, missing, error
}

public struct UsageAccount: Hashable, Sendable {
  public var vendor: CliAgent
  public var state: UsageAccountState
  /// The plan as the CLI names it (`max`, `plus`); nil when it did not say.
  public var plan: String?
  /// Epoch ms of the answer.
  public var at: Double

  public init(vendor: CliAgent, state: UsageAccountState, plan: String? = nil, at: Double) {
    self.vendor = vendor
    self.state = state
    self.plan = plan
    self.at = at
  }
}

extension SessionMeta {
  /// A window's identity across readings.
  public static func windowKey(minutes: Double, scope: String?) -> String {
    if let scope, !scope.isEmpty { return "\(JSNumber.string(minutes)):\(scope)" }
    return JSNumber.string(minutes)
  }

  public static func windowKey(_ w: UsageWindow) -> String { windowKey(minutes: w.minutes, scope: w.scope) }

  /// `window()` of session-meta.ts with a scope (a model's own weekly limit).
  static func scopedWindow(_ minutes: Double, _ percent: JSONValue?, _ resetsAt: JSONValue?, scope: String?)
    -> UsageWindow?
  {
    guard var w = window(minutes, percent, resetsAt) else { return nil }
    if let scope, !scope.isEmpty { w.scope = scope }
    return w
  }

  /// `codex app-server` · `account/rateLimits/read` (0.48+; 0.142.5 / 0.163 shapes, PRD §6.7):
  /// `{ rateLimits, rateLimitsByLimitId: { codex: { primary: { usedPercent, windowDurationMins, resetsAt (s) },
  /// secondary } } }`. Only the plan's own `codex` bucket counts. Nil when it names no window.
  public static func parseCodexAccountRateLimits(_ result: JSONValue?, at: Double) -> VendorUsage? {
    guard let result = result?.object else { return nil }
    let byId = result["rateLimitsByLimitId"]?.object
    var plain: [String: JSONValue]?
    if let limits = result["rateLimits"]?.object {
      switch limits["limitId"] {
      case nil, .null?, .string("codex")?: plain = limits
      default: plain = nil
      }
    }
    guard let snapshot = byId?["codex"]?.object ?? plain else { return nil }
    var windows: [UsageWindow] = []
    for raw in [snapshot["primary"], snapshot["secondary"]] {
      guard let raw = raw?.object, let minutes = tokens(raw["windowDurationMins"]), minutes > 0 else { continue }
      if let w = window(minutes, raw["usedPercent"], raw["resetsAt"]),
        !windows.contains(where: { $0.minutes == w.minutes })
      {
        windows.append(w)
      }
    }
    guard !windows.isEmpty else { return nil }
    return VendorUsage(
      vendor: .codex, windows: UsageStats.stableSorted(windows) { $0.minutes - $1.minutes }, at: at, complete: true)
  }

  static let claudeWindowMinutes: [String: Double] = ["session": 300, "weekly": 7 * 24 * 60]

  /// Claude Code's `get_usage` control request answer (2.1.304, experimental; PRD §6.6): `rate_limits.limits[]`
  /// (`{ kind: session | weekly_all | weekly_scoped, group, percent, resets_at (ISO), scope: { model: { display_name } } }`),
  /// else the older `five_hour` / `seven_day` / `seven_day_opus` / `seven_day_sonnet` (`utilization`, `resets_at`).
  /// Scoped weekly limits at 0 % are left out (nothing to say yet). Nil without plan limits (API key, gateway).
  public static func parseClaudeAccountUsage(_ response: JSONValue?, at: Double) -> VendorUsage? {
    guard let limits = response?.object?["rate_limits"]?.object else { return nil }
    var windows: [UsageWindow] = []
    func add(_ w: UsageWindow?) {
      if let w, !windows.contains(where: { windowKey($0) == windowKey(w) }) { windows.append(w) }
    }
    if let list = limits["limits"]?.array, !list.isEmpty {
      for raw in list {
        guard let raw = raw.object, let kind = raw["kind"]?.string,
          let minutes = raw["group"]?.string.flatMap({ claudeWindowMinutes[$0] })
        else { continue }
        if kind == "session" || kind == "weekly_all" {
          add(window(minutes, raw["percent"], raw["resets_at"]))
        } else if kind == "weekly_scoped" {
          let name = raw["scope"]?.object?["model"]?.object?["display_name"]?.string
          let model = name.map { JSText.trim($0).jsSlice(0, 30) } ?? ""
          let w = model.isEmpty ? nil : scopedWindow(minutes, raw["percent"], raw["resets_at"], scope: model)
          if let w, w.percent > 0 { add(w) }
        }
      }
    } else {
      let named: [(String, Double, String?)] = [
        ("five_hour", 300, nil), ("seven_day", 7 * 24 * 60, nil), ("seven_day_opus", 7 * 24 * 60, "Opus"),
        ("seven_day_sonnet", 7 * 24 * 60, "Sonnet"),
      ]
      for (key, minutes, scope) in named {
        guard let raw = limits[key]?.object else { continue }
        let w = scopedWindow(minutes, raw["utilization"], raw["resets_at"], scope: scope)
        if let w, scope == nil || w.percent > 0 { add(w) }
      }
    }
    guard !windows.isEmpty else { return nil }
    let sorted = UsageStats.stableSorted(windows) { a, b in
      a.minutes != b.minutes ? a.minutes - b.minutes : Double((a.scope != nil ? 1 : 0) - (b.scope != nil ? 1 : 0))
    }
    return VendorUsage(vendor: .claude, windows: sorted, at: at, complete: true)
  }

  /// Same figures (the reading time aside).
  public static func sameUsage(_ a: VendorUsage?, _ b: VendorUsage?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    return a.vendor == b.vendor && a.windows.count == b.windows.count
      && zip(a.windows, b.windows).allSatisfy { w, o in
        o.minutes == w.minutes && o.scope == w.scope && o.percent == w.percent && o.resetsAt == w.resetsAt
          && o.rate == w.rate
      }
  }

  /// The highest alert level a percent has crossed; nil below the first.
  public static func usageAlertLevel(_ percent: Double) -> UsageAlertLevel? {
    UsageAlertLevel.allCases.last { percent >= Double($0.rawValue) }
  }
}

extension OrderedJSON {
  /// The same value without its key order, for the parsers that take a `JSONValue`.
  public var jsonValue: JSONValue {
    switch self {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let a): .array(a.map(\.jsonValue))
    case .object(let o): .object(Dictionary(o.entries.map { ($0.key, $0.value.jsonValue) }) { _, last in last })
    }
  }

  /// A `JSONValue` with its object keys in UTF-16 order (a `JSONValue` keeps none): the order `JSON.stringify` gives an
  /// object whose keys were in that order.
  public init(_ value: JSONValue) {
    switch value {
    case .null: self = .null
    case .bool(let b): self = .bool(b)
    case .number(let n): self = .number(n)
    case .string(let s): self = .string(s)
    case .array(let items): self = .array(items.map { OrderedJSON($0) })
    case .object(let object):
      self = .object(
        JSONObject(
          object.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.map { ($0, OrderedJSON(object[$0]!)) }))
    }
  }
}
