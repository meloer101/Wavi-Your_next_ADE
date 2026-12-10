// Per-session context window use and per-vendor plan usage (PRD F11, §6.6). Port of the Claude statusLine part of
// src/shared/session-meta.ts (parseClaudeStatusLine, autoCompactRuleFromEnv, claudeCompactAt);
// Tests/WaviKitTests/Vectors/session-meta.json holds its outputs. Token counts and times are JavaScript numbers.

/// How full the session's context window is, and where it compacts (Figma 18 ContextPopover).
public struct ContextUsage: Hashable, Sendable {
  /// 0–100.
  public var percent: Double
  public var usedTokens: Double?
  public var windowTokens: Double?
  /// Tokens at which the agent compacts the conversation by itself (§6.6).
  public var compactAt: Double?
  /// Where `compactAt` sits on this reading's 0–100 scale.
  public var compactPercent: Double?

  public init(
    percent: Double, usedTokens: Double? = nil, windowTokens: Double? = nil, compactAt: Double? = nil,
    compactPercent: Double? = nil
  ) {
    self.percent = percent
    self.usedTokens = usedTokens
    self.windowTokens = windowTokens
    self.compactAt = compactAt
    self.compactPercent = compactPercent
  }
}

/// One plan-usage window (5 h, 7 d / weekly, or a weekly limit of one model).
public struct UsageWindow: Hashable, Sendable {
  /// Window length in minutes (300, 10080, …).
  public var minutes: Double
  /// The model a scoped limit counts; nil for the account-wide windows.
  public var scope: String?
  /// 0–100.
  public var percent: Double
  /// Epoch ms; nil when the agent did not say.
  public var resetsAt: Double?
  /// Percent per hour over the last readings of this period; nil until there are enough.
  public var rate: Double?

  public init(minutes: Double, scope: String? = nil, percent: Double, resetsAt: Double? = nil, rate: Double? = nil) {
    self.minutes = minutes
    self.scope = scope
    self.percent = percent
    self.resetsAt = resetsAt
    self.rate = rate
  }
}

/// The account's plan usage as one vendor last reported it.
public struct VendorUsage: Hashable, Sendable {
  public var vendor: CliAgent
  public var windows: [UsageWindow]
  /// Epoch ms of the reading.
  public var at: Double
  /// Every window the account has (the polled account answer).
  public var complete: Bool?

  public init(vendor: CliAgent, windows: [UsageWindow], at: Double, complete: Bool? = nil) {
    self.vendor = vendor
    self.windows = windows
    self.at = at
    self.complete = complete
  }
}

/// What the agent does by itself as the window fills; resolved from the launch environment (§6.6).
public struct AutoCompactRule: Hashable, Sendable {
  /// False when the user turned auto-compaction off (`DISABLE_AUTO_COMPACT`, `DISABLE_COMPACT`).
  public var enabled: Bool
  /// `CLAUDE_CODE_AUTO_COMPACT_WINDOW`: the window compaction is measured against, capped at the model's.
  public var window: Double?
  /// `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`: compact at this percent of the effective window instead, if lower.
  public var percentOverride: Double?

  public init(enabled: Bool, window: Double? = nil, percentOverride: Double? = nil) {
    self.enabled = enabled
    self.window = window
    self.percentOverride = percentOverride
  }
}

public struct MetaReading: Hashable, Sendable {
  /// `.some(nil)`: the agent says it does not know right now (Claude after /compact); nil: this reading says nothing.
  public var context: ContextUsage??
  public var usage: VendorUsage?
  /// False when the session is off the vendor's plan (a Codex rollout's provider); nil when this reading does not say.
  public var plan: Bool?

  public init(context: ContextUsage?? = nil, usage: VendorUsage? = nil, plan: Bool? = nil) {
    self.context = context
    self.usage = usage
    self.plan = plan
  }
}

public enum SessionMeta {
  /// Claude Code 2.1.304: room kept for the reply.
  static let claudeOutputReserve = 20_000.0
  /// Claude Code 2.1.304: the summary buffer below the effective window.
  static let claudeSummaryBuffer = 13_000.0

  static func percentOf(_ value: JSONValue?) -> Double? {
    guard let n = value?.number, n.isFinite else { return nil }
    return Swift.min(100, Swift.max(0, JSCheck.round(n)))
  }

  static func tokens(_ value: JSONValue?) -> Double? {
    guard let n = value?.number, n.isFinite, n >= 0 else { return nil }
    return JSCheck.round(n)
  }

  /// Epoch seconds -> ms; implausible values are dropped rather than shown as a wrong time.
  static func resetMs(_ value: JSONValue?) -> Double? {
    guard let n = value?.number, n.isFinite, n > 1e9, n < 1e11 else { return nil }
    return JSCheck.round(n * 1000)
  }

  static func window(_ minutes: Double, _ percent: JSONValue?, _ resetsAt: JSONValue?) -> UsageWindow? {
    guard let value = percentOf(percent) else { return nil }
    let reset = resetMs(resetsAt) ?? resetsAt?.string.flatMap(JSDate.parse)
    return UsageWindow(minutes: minutes, percent: value, resetsAt: reset)
  }

  static func truthy(_ value: String?) -> Bool {
    guard let value else { return false }
    return value != "" && value != "0" && value.lowercased() != "false"
  }

  /// `400000`, `400k`, `1m` (Claude's own forms); nil otherwise.
  static func tokenCount(_ value: String?) -> Double? {
    guard let value else { return nil }
    let units = Array(JSText.trim(value).lowercased().utf16)
    var i = 0
    func digitRun() -> Int {
      let from = i
      while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
      return i - from
    }
    guard digitRun() > 0 else { return nil }
    if i < units.count, units[i] == 0x2E {
      let dot = i
      i += 1
      if digitRun() == 0 { i = dot }
    }
    let number = JSText.string(units[..<i])
    while i < units.count, JSText.isWhitespace(units[i]) { i += 1 }
    var scale = 1.0
    if i < units.count, units[i] == 0x6B || units[i] == 0x6D {
      scale = units[i] == 0x6D ? 1_000_000 : 1_000
      i += 1
    }
    guard i == units.count, let parsed = Double(number) else { return nil }
    let n = parsed * scale
    return n.isFinite && n > 0 ? JSCheck.round(n) : nil
  }

  /// The rule as the environment Claude is launched with sets it. The caller passes that environment.
  public static func autoCompactRuleFromEnv(_ env: [String: String]) -> AutoCompactRule {
    if truthy(env["DISABLE_AUTO_COMPACT"]) || truthy(env["DISABLE_COMPACT"]) { return AutoCompactRule(enabled: false) }
    let window = tokenCount(env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"])
    let raw = env["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] ?? ""
    let pct = raw.isEmpty ? Double.nan : JSNumberParse.parseFloat(raw)
    return AutoCompactRule(
      enabled: true, window: window, percentOverride: pct.isFinite && pct > 0 && pct <= 100 ? pct : nil)
  }

  /// Where Claude Code compacts by itself (2.1.304, PRD §6.6): `window − 20k − 13k`. Nil when auto-compaction is off
  /// or the window is unknown.
  public static func claudeCompactAt(_ contextWindow: Double?, rule: AutoCompactRule = AutoCompactRule(enabled: true))
    -> Double?
  {
    guard rule.enabled, let contextWindow, contextWindow > claudeOutputReserve + claudeSummaryBuffer else { return nil }
    let window = rule.window.map { $0 > 0 ? Swift.min(contextWindow, $0) : contextWindow } ?? contextWindow
    let effective = window - claudeOutputReserve
    let threshold = effective - claudeSummaryBuffer
    if let pct = rule.percentOverride, pct > 0, pct <= 100 {
      return Swift.min((effective * (pct / 100)).rounded(.down), threshold)
    }
    return threshold
  }

  /// Claude Code statusLine JSON (PRD §6.6). `at` is the reading's time (epoch ms); never throws.
  public static func parseClaudeStatusLine(_ payload: JSONValue, at: Double, rule: AutoCompactRule? = nil)
    -> MetaReading
  {
    var reading = MetaReading()
    guard let payload = payload.object else { return reading }
    if let cw = payload["context_window"]?.object {
      let percent = percentOf(cw["used_percentage"])
      let used = cw["current_usage"]?.object.map { usage in
        (tokens(usage["input_tokens"]) ?? 0) + (tokens(usage["cache_creation_input_tokens"]) ?? 0)
          + (tokens(usage["cache_read_input_tokens"]) ?? 0)
      }
      // After a compaction Claude reports no usage until its next response: both null, or 0 % from zeroed usage.
      if (percent == nil && cw["used_percentage"] == .null && cw["current_usage"] == .null) || used == 0 {
        reading.context = .some(nil)
      } else if let percent {
        let windowTokens = tokens(cw["context_window_size"])
        let usedTokens = used ?? windowTokens.map { JSCheck.round((percent / 100) * $0) }
        let compactAt = claudeCompactAt(windowTokens, rule: rule ?? AutoCompactRule(enabled: true))
        var compactPercent: Double?
        if let compactAt, let windowTokens, windowTokens != 0 {
          compactPercent = JSCheck.round((compactAt / windowTokens) * 100)
        }
        reading.context = ContextUsage(
          percent: percent, usedTokens: usedTokens, windowTokens: windowTokens, compactAt: compactAt,
          compactPercent: compactPercent)
      }
    }
    if let limits = payload["rate_limits"]?.object {
      let windows = [
        limits["five_hour"]?.object.flatMap { window(300, $0["used_percentage"], $0["resets_at"]) },
        limits["seven_day"]?.object.flatMap { window(7 * 24 * 60, $0["used_percentage"], $0["resets_at"]) },
      ].compactMap { $0 }
      if !windows.isEmpty { reading.usage = VendorUsage(vendor: .claude, windows: windows, at: at) }
    }
    return reading
  }
}

/// `Number.parseFloat`: the longest decimal prefix after leading whitespace, NaN when there is none.
enum JSNumberParse {
  static func parseFloat(_ text: String) -> Double {
    let units = Array(JSText.trim(ArraySlice(text.utf16)))
    var i = 0
    var sign = ""
    if i < units.count, units[i] == 0x2B || units[i] == 0x2D {
      sign = units[i] == 0x2D ? "-" : ""
      i += 1
    }
    let infinity = Array("Infinity".utf16)
    if units.count - i >= infinity.count, Array(units[i..<i + infinity.count]) == infinity {
      return sign == "-" ? -.infinity : .infinity
    }
    let start = i
    func digits() -> Int {
      let from = i
      while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
      return i - from
    }
    var count = digits()
    if i < units.count, units[i] == 0x2E {
      let dot = i
      i += 1
      let fraction = digits()
      if count == 0 && fraction == 0 { i = dot }
      count += fraction
    }
    guard count > 0 else { return .nan }
    if i < units.count, units[i] == 0x65 || units[i] == 0x45 {
      let mark = i
      i += 1
      if i < units.count, units[i] == 0x2B || units[i] == 0x2D { i += 1 }
      if digits() == 0 { i = mark }
    }
    // `1.` and `1.e5` are numbers in JavaScript: leave a dot without digits after it out of the text Swift parses.
    var literal = Array(units[start..<i])
    if let dot = literal.firstIndex(of: 0x2E), dot + 1 == literal.count || !JSCheck.isDigit(literal[dot + 1]) {
      literal.remove(at: dot)
    }
    return Double(sign + JSText.string(literal)) ?? .nan
  }
}

/// `Date.parse` for the ECMAScript date-time string format with a time zone (`2026-12-09T17:00:00.000Z`,
/// `…+08:00`), date-only forms (UTC), and what V8 also reads of that shape (`t` / `z` in lower case, an offset without
/// its colon, any number of fraction digits, a day past the month's end rolling over). Nil for anything else, also a
/// date-time without a zone (JavaScript reads that as local time) and the free-form strings V8 also accepts.
enum JSDate {
  static func parse(_ text: String) -> Double? {
    let u = Array(text.utf16)
    var i = 0
    func number(_ count: Int) -> Int? {
      guard i + count <= u.count, u[i..<i + count].allSatisfy(JSCheck.isDigit) else { return nil }
      defer { i += count }
      return u[i..<i + count].reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }
    func take(_ unit: UInt16) -> Bool {
      // `T` and `Z` also in lower case.
      guard i < u.count, u[i] == unit || (unit >= 0x41 && unit <= 0x5A && u[i] == unit + 0x20) else { return false }
      i += 1
      return true
    }
    var year: Int
    if i < u.count, u[i] == 0x2B || u[i] == 0x2D {
      let negative = u[i] == 0x2D
      i += 1
      guard let y = number(6), !(negative && y == 0) else { return nil }
      year = negative ? -y : y
    } else {
      guard let y = number(4) else { return nil }
      year = y
    }
    var month = 1
    var day = 1
    if take(0x2D) {
      guard let m = number(2), (1...12).contains(m) else { return nil }
      month = m
      if take(0x2D) {
        guard let d = number(2), (1...31).contains(d) else { return nil }
        day = d
      }
    }
    var ms = 0.0
    if take(0x54) {
      guard let hour = number(2), take(0x3A), let minute = number(2), minute < 60 else { return nil }
      var second = 0
      var millis = 0
      if take(0x3A) {
        guard let s = number(2), s < 60 else { return nil }
        second = s
        if take(0x2E) {
          let from = i
          while i < u.count, JSCheck.isDigit(u[i]) { i += 1 }
          guard i > from else { return nil }
          millis = u[from..<Swift.min(from + 3, i)].reduce(0) { $0 * 10 + Int($1 - 0x30) }
          for _ in 0..<Swift.max(0, 3 - (i - from)) { millis *= 10 }
        }
      }
      guard hour < 24 || (hour == 24 && minute == 0 && second == 0 && millis == 0) else { return nil }
      var offset = 0
      if take(0x5A) {
        offset = 0
      } else if i < u.count, u[i] == 0x2B || u[i] == 0x2D {
        let sign = u[i] == 0x2D ? -1 : 1
        i += 1
        guard let oh = number(2), oh < 24 else { return nil }
        _ = take(0x3A)
        guard let om = number(2), om < 60 else { return nil }
        offset = sign * (oh * 60 + om)
      } else {
        return nil
      }
      ms = Double(((hour * 60 + minute - offset) * 60 + second) * 1000 + millis)
    }
    guard i == u.count else { return nil }
    let value = Double(daysFromCivil(year, month, day)) * 86_400_000 + ms
    return abs(value) <= 8.64e15 ? value : nil
  }

  /// Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's algorithm).
  static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
  }
}
