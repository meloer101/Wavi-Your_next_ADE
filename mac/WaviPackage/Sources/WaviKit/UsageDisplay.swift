// Plan usage and context as the windows show them (PRD F11, Figma 139J / 139B): the port of the selection and
// formatting half of src/shared/session-meta.ts (liveWindows … usageAlertText) and of its Codex rollout reading
// (parseCodexTokenCount, lastCodexTokenCount). Local times are read in the zone passed in (the TS used the machine's),
// and the text is in the language passed in. Tests/WaviKitTests/Vectors/usage-display.json holds the TS outputs.
import Foundation

/// How a window is going: how much of its time has passed, and whether the current pace runs out before the reset.
public struct WindowPace: Hashable, Sendable {
  /// 0–1 of the window's time behind us; nil when the reset time is unknown.
  public var elapsed: Double?
  public var exhausted: Bool
  /// When the current pace reaches 100 %, if that is before the reset.
  public var runsOutAt: Double?
}

/// A plan window's bar: under the used part, how much of the window's time has passed (`pace`); the used part past it
/// is `over`. All 0–100.
public struct PaceBar: Hashable, Sendable {
  public var used: Double
  public var over: Double
  public var pace: Double?
  public var ahead: Bool
  public var exhausted: Bool
}

public enum UsageDisplay {
  /// At or above this a context or usage figure is drawn heavier.
  public static let highPercent = 80.0
  /// How close to its own compaction an agent starts warning (Claude Code 2.1.304: 20k before the threshold).
  public static let compactWarnTokens = 20_000.0
  static let minute = 60_000.0
  static let hour = 60 * minute
  /// A projection from the average since the window opened needs at least this much of it behind us.
  public static let paceMinElapsedMs = 15 * minute
  /// Below this much used a projection is mostly noise.
  public static let paceMinPercent = 10.0

  // MARK: Selection

  /// A window whose reset time has passed no longer says anything true about now.
  public static func liveWindows(_ usage: VendorUsage, now: Double) -> [UsageWindow] {
    usage.windows.filter { $0.resetsAt == nil || $0.resetsAt! > now }
  }

  /// The window the meter shows: the most used one (ties: the first, which is the shorter).
  public static func topWindow(_ usage: VendorUsage, now: Double) -> UsageWindow? {
    var best: UsageWindow?
    for w in liveWindows(usage, now: now) where best == nil || w.percent > best!.percent { best = w }
    return best
  }

  /// Vendors with something to show, the current session's vendor first, then Claude before Codex.
  public static func orderVendors(_ all: [VendorUsage], current: CliAgent?, now: Double) -> [VendorUsage] {
    func rank(_ v: CliAgent) -> Int { v == current ? 0 : v == .claude ? 1 : 2 }
    // A stable sort, as Array.prototype.sort is.
    return all.filter { !liveWindows($0, now: now).isEmpty }.enumerated()
      .sorted { (rank($0.element.vendor), $0.offset) < (rank($1.element.vendor), $1.offset) }.map(\.element)
  }

  /// The 额度 page's order: the fullest vendor first (a used-up window counts as 100), Claude before Codex on a tie.
  public static func orderByTightest(_ vendors: [CliAgent], usage: [CliAgent: VendorUsage], now: Double) -> [CliAgent] {
    func top(_ v: CliAgent) -> Double { usage[v].flatMap { topWindow($0, now: now)?.percent } ?? -1 }
    func compare(_ a: CliAgent, _ b: CliAgent) -> Double {
      let d = top(b) - top(a)
      if d != 0 { return d }
      return a == .claude ? -1 : b == .claude ? 1 : 0
    }
    return vendors.enumerated().sorted {
      let c = compare($0.element, $1.element)
      return c != 0 ? c < 0 : $0.offset < $1.offset
    }.map(\.element)
  }

  // MARK: Labels

  /// `VENDOR_LABEL`: the account's name in alerts.
  public static func vendorLabel(_ vendor: CliAgent) -> String {
    vendor == .codex ? "Codex" : "Claude"
  }

  /// Chip form: `5h`, `7d`.
  public static func windowShort(_ minutes: Double) -> String {
    if minutes.truncatingRemainder(dividingBy: 24 * 60) == 0 { return "\(JSNumber.string(minutes / (24 * 60)))d" }
    if minutes.truncatingRemainder(dividingBy: 60) == 0 { return "\(JSNumber.string(minutes / 60))h" }
    return "\(JSNumber.string(minutes))m"
  }

  /// Popover form: `5 小时`, `7 天`, `7 天 · Sonnet`; Codex calls its 7-day window 每周.
  public static func windowLabel(_ vendor: CliAgent, minutes: Double, scope: String?, lang: Lang) -> String {
    let base: String
    if minutes == 7 * 24 * 60 && vendor == .codex {
      base = localized("每周", lang)
    } else if minutes.truncatingRemainder(dividingBy: 24 * 60) == 0 {
      let n = minutes / (24 * 60)
      base = n == 1 ? localized("1 天", lang) : localized("\(JSNumber.string(n)) 天", lang)
    } else if minutes.truncatingRemainder(dividingBy: 60) == 0 {
      let n = minutes / 60
      base = n == 1 ? localized("1 小时", lang) : localized("\(JSNumber.string(n)) 小时", lang)
    } else {
      base = localized("\(JSNumber.string(minutes)) 分钟", lang)
    }
    if let scope, !scope.isEmpty { return "\(base) · \(scope)" }
    return base
  }

  static func pad2(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

  /// `10 月 20 日` / `Oct 20`; month is 1–12.
  static func date(month: Int, day: Int, lang: Lang) -> String {
    switch lang {
    case .zh: return "\(month) 月 \(day) 日"
    case .en:
      let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
      return "\(month >= 1 && month <= 12 ? names[month - 1] : "\(month)") \(day)"
    }
  }

  static func sameDay(_ a: Double, _ b: Double, zone: TimeZone) -> Bool {
    let local = JSLocalDate(zone)
    let x = local.parts(a)
    let y = local.parts(b)
    return x.year == y.year && x.month == y.month && x.day == y.day
  }

  /// `18:30 重置` today, `10 月 20 日重置` later.
  public static func formatReset(_ resetsAt: Double, now: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let at = JSLocalDate(zone).parts(resetsAt)
    if sameDay(resetsAt, now, zone: zone) {
      return localized("\("\(pad2(at.hours)):\(pad2(at.minutes))") 重置", lang)
    }
    return localized("\(date(month: at.month + 1, day: at.day, lang: lang))重置", lang)
  }

  /// A window row's reset (UsageRows.tsx `UsageWindowRow`): `14:20 恢复` once it is used up, else `formatReset`; nil
  /// when the agent did not say.
  public static func windowReset(_ w: UsageWindow, now: Double, zone: TimeZone = .current, lang: Lang) -> String? {
    guard let resetsAt = w.resetsAt else { return nil }
    if windowPace(w, now: now).exhausted {
      return localized("\(formatClock(resetsAt, now: now, zone: zone, lang: lang)) 恢复", lang)
    }
    return formatReset(resetsAt, now: now, zone: zone, lang: lang)
  }

  /// `17:10` today, `10 月 20 日 17:10` on another day.
  public static func formatClock(_ at: Double, now: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let d = JSLocalDate(zone).parts(at)
    let time = "\(pad2(d.hours)):\(pad2(d.minutes))"
    return sameDay(at, now, zone: zone) ? time : "\(date(month: d.month + 1, day: d.day, lang: lang)) \(time)"
  }

  /// `57%`, `12.5%`: a percent as the TS writes it (`${percent}%`).
  public static func percentText(_ percent: Double) -> String { "\(JSNumber.string(percent))%" }

  /// `172k`, `1.2M`, `850`.
  public static func formatTokens(_ count: Double) -> String {
    if count >= 1_000_000 {
      let fixed = UsageStats.toFixed(count / 1_000_000, count >= 10_000_000 ? 0 : 1)
      return "\(JSNumber.string(Double(fixed)!))M"
    }
    if count >= 1_000 { return "\(JSNumber.string(JSCheck.round(count / 1_000)))k" }
    return JSNumber.string(count)
  }

  public static func isHigh(_ percent: Double) -> Bool { percent >= highPercent }

  /// The context is "high" where the agent itself starts warning: 20k tokens before it compacts by itself; 80 % when
  /// that point is unknown.
  public static func contextHigh(_ context: ContextUsage) -> Bool {
    if let compactAt = context.compactAt, let used = context.usedTokens { return used >= compactAt - compactWarnTokens }
    return isHigh(context.percent)
  }

  /// The gauge's mark: where the agent compacts by itself, else 80 %.
  public static func contextMark(_ context: ContextUsage) -> Double { context.compactPercent ?? highPercent }

  /// `max` → `Max`, `chatgpt_plus` → `Plus`; at most 20 characters.
  public static func planLabel(_ plan: String) -> String {
    var units = Array(JSText.trim(plan).utf16)
    let prefix = Array("chatgpt".utf16)
    func sameLetter(_ unit: UInt16, _ lower: UInt16) -> Bool { unit >= 0x41 && unit | 0x20 == lower }
    if units.count >= prefix.count, zip(units.prefix(prefix.count), prefix).allSatisfy(sameLetter) {
      units.removeFirst(prefix.count)
      if let first = units.first, first == 0x5F || first == 0x2D { units.removeFirst() }
    }
    var word: [UInt16] = []
    var i = 0
    while i < units.count {
      if units[i] == 0x5F || units[i] == 0x2D {
        while i < units.count, units[i] == 0x5F || units[i] == 0x2D { i += 1 }
        word.append(0x20)
      } else {
        word.append(units[i])
        i += 1
      }
    }
    word = Array(word.prefix(20))
    func isWord(_ u: UInt16) -> Bool {
      (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
    }
    for j in word.indices where word[j] >= 0x61 && word[j] <= 0x7A && (j == 0 || !isWord(word[j - 1])) {
      word[j] -= 0x20
    }
    return JSText.string(word)
  }

  /// The 额度 page's status text for a vendor without figures.
  public static func accountStateLabel(_ state: UsageAccountState, lang: Lang) -> String {
    switch state {
    case .ok: ""
    case .signedOut: localized("没登录", lang)
    case .apiKey: localized("API key 登录", lang)
    case .noPlan: localized("没有套餐额度", lang)
    case .outdated: localized("CLI 版本太旧", lang)
    case .missing: localized("没装", lang)
    case .error: localized("读取失败", lang)
    }
  }

  /// A plan vendor's status beside its name: the plan next to its windows, or why there are none — what the account
  /// last said, else 读取中… (just asked, nothing answered yet).
  public static func vendorStatus(_ usage: VendorUsage?, account: UsageAccount?, now: Double, lang: Lang)
    -> (text: String, windows: [UsageWindow])
  {
    let windows = usage.map { liveWindows($0, now: now) } ?? []
    if !windows.isEmpty || account?.state == .ok {
      return (account?.plan.map { $0.isEmpty ? "" : planLabel($0) } ?? "", windows)
    }
    if let account { return (accountStateLabel(account.state, lang: lang), windows) }
    return (localized("读取中…", lang), windows)
  }

  // MARK: Pace

  /// The pace is the slope of the last readings (`w.rate`) when there is one, else the average since the window opened.
  /// No projection below 10 % used or in the window's first 15 minutes.
  public static func windowPace(_ w: UsageWindow, now: Double) -> WindowPace {
    let exhausted = w.percent >= 100
    guard let resetsAt = w.resetsAt else { return WindowPace(exhausted: exhausted) }
    let length = w.minutes * minute
    let start = resetsAt - length
    let elapsedMs = Swift.min(length, Swift.max(0, now - start))
    var pace = WindowPace(elapsed: elapsedMs / length, exhausted: exhausted)
    if exhausted || w.percent < paceMinPercent { return pace }
    if let rate = w.rate {
      if rate > 0 {
        let at = now + ((100 - w.percent) / rate) * hour
        if at < resetsAt { pace.runsOutAt = JSCheck.round(at) }
      }
    } else if elapsedMs >= paceMinElapsedMs {
      let at = now + ((100 - w.percent) / w.percent) * elapsedMs
      if at < resetsAt { pace.runsOutAt = JSCheck.round(at) }
    }
    return pace
  }

  public static func paceBar(_ w: UsageWindow, now: Double) -> PaceBar {
    let used = Swift.min(100, Swift.max(0, w.percent))
    let pace = windowPace(w, now: now)
    guard !pace.exhausted, let elapsed = pace.elapsed else {
      return PaceBar(used: used, over: 0, pace: nil, ahead: false, exhausted: pace.exhausted)
    }
    let at = JSCheck.round(elapsed * 1000) / 10
    let ahead = used > at
    return ahead
      ? PaceBar(used: at, over: used - at, pace: at, ahead: true, exhausted: false)
      : PaceBar(used: used, over: 0, pace: at, ahead: false, exhausted: false)
  }

  /// Where the window's time is now, under the bar's now line (Figma 155B′): `3 小时 42 分 / 5 小时`,
  /// `第 3 天 / 7 天` for windows of several days; nil when the reset is unknown, the window is used up or its length
  /// is not whole hours.
  public static func windowNowText(_ w: UsageWindow, now: Double, lang: Lang) -> String? {
    let pace = windowPace(w, now: now)
    guard !pace.exhausted, let elapsed = pace.elapsed, w.minutes.truncatingRemainder(dividingBy: 60) == 0 else {
      return nil
    }
    let minutes = Int((elapsed * w.minutes).rounded(.down))
    if w.minutes > 24 * 60, w.minutes.truncatingRemainder(dividingBy: 24 * 60) == 0 {
      let days = Int(w.minutes) / (24 * 60)
      let day = Swift.min(days, minutes / (24 * 60) + 1)
      return localized("第 \(day) 天 / \(days) 天", lang)
    }
    let total = Int(w.minutes) / 60
    let (h, m) = (minutes / 60, minutes % 60)
    if h == 0 { return localized("\(m) 分 / \(total) 小时", lang) }
    if m == 0 { return localized("\(h) 小时 / \(total) 小时", lang) }
    return localized("\(h) 小时 \(m) 分 / \(total) 小时", lang)
  }

  // MARK: Chip and alerts

  /// `5h 62%`, `7d Sonnet 84%`, or `5h 用完 · 14:20 恢复` once the window is used up.
  public static func usageChipText(_ w: UsageWindow, now: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let name =
      w.scope.map { $0.isEmpty ? windowShort(w.minutes) : "\(windowShort(w.minutes)) \($0)" }
      ?? windowShort(w.minutes)
    if w.percent >= 100 {
      if let resetsAt = w.resetsAt {
        return localized("\(name) 用完 · \(formatClock(resetsAt, now: now, zone: zone, lang: lang)) 恢复", lang)
      }
      return localized("\(name) 用完", lang)
    }
    return "\(name) \(JSNumber.string(w.percent))%"
  }

  /// The system notification for an alert.
  public static func usageAlertText(_ alert: UsageAlert, now: Double, zone: TimeZone = .current, lang: Lang)
    -> (title: String, body: String)
  {
    let vendor = vendorLabel(alert.vendor)
    let window = windowLabel(alert.vendor, minutes: alert.minutes, scope: alert.scope, lang: lang)
    let scoped = alert.scope.map { !$0.isEmpty } ?? false
    // A model name ends in Latin letters, which take a space before the Chinese that follows.
    let name =
      lang == .en
      ? "\(vendor) usage (\(window))" : "\(vendor) \(window)\(scoped ? " " : "")额度"
    if alert.level == .p100 {
      let body =
        alert.resetsAt.map { localized("\(formatClock($0, now: now, zone: zone, lang: lang)) 恢复", lang) }
        ?? localized("等它重置后再继续", lang)
      return (localized("\(name)已用完", lang), body)
    }
    let w = UsageWindow(minutes: alert.minutes, percent: alert.percent, resetsAt: alert.resetsAt)
    let pace = windowPace(w, now: now)
    var parts = [alert.resetsAt.map { formatReset($0, now: now, zone: zone, lang: lang) } ?? ""]
    if let runsOut = pace.runsOutAt {
      parts.append(localized("按这个速度约 \(formatClock(runsOut, now: now, zone: zone, lang: lang)) 用完", lang))
    }
    return (
      localized("\(name)已用 \("\(JSNumber.string(alert.percent))%")", lang),
      parts.filter { !$0.isEmpty }.joined(separator: " · ")
    )
  }

  // MARK: Codex rollout

  /// One rollout line's `event_msg` / `token_count` payload (Codex 0.142.5, PRD §6.7): `{ info: { last_token_usage:
  /// { total_tokens }, model_context_window }, rate_limits: { primary, secondary } }`. Never throws.
  public static func parseCodexTokenCount(_ payload: JSONValue?, at: Double) -> MetaReading {
    var reading = MetaReading()
    guard let payload = payload?.object, payload["type"]?.string == "token_count" else { return reading }
    if let info = payload["info"]?.object {
      let size = SessionMeta.tokens(info["model_context_window"])
      let used = info["last_token_usage"]?.object.flatMap { SessionMeta.tokens($0["total_tokens"]) }
      if let size, size > 0, let used {
        let compactAt = CodexMeta.compactAt(size)
        reading.context = .some(
          ContextUsage(
            percent: CodexMeta.contextPercent(used, size), usedTokens: used, windowTokens: size, compactAt: compactAt,
            compactPercent: CodexMeta.contextPercent(compactAt, size)))
      }
    }
    // A model-specific bucket (`codex_bengalfox`, Spark) can be the last one the headers named; only the plan's own
    // counts.
    if let limits = payload["rate_limits"]?.object {
      let id = limits["limit_id"]
      if id == nil || id == .null || id?.string == "codex" {
        var windows: [UsageWindow] = []
        for raw in [limits["primary"], limits["secondary"]] {
          guard let raw = raw?.object, let minutes = SessionMeta.tokens(raw["window_minutes"]), minutes > 0,
            let w = SessionMeta.window(minutes, raw["used_percent"], raw["resets_at"])
          else { continue }
          if !windows.contains(where: { $0.minutes == w.minutes }) { windows.append(w) }
        }
        if !windows.isEmpty {
          // A stable sort by length, as Array.prototype.sort is.
          let sorted = windows.enumerated().sorted { ($0.element.minutes, $0.offset) < ($1.element.minutes, $1.offset) }
          reading.usage = VendorUsage(vendor: .codex, windows: sorted.map(\.element), at: at)
        }
      }
    }
    return reading
  }

  /// The newest `token_count` reading in a chunk of rollout JSONL (only the tail is read).
  public static func lastCodexTokenCount(_ text: String, at: Double) -> MetaReading {
    let lines = text.jsSplit("\n")
    for line in lines.reversed() where line.jsIncludes("\"token_count\"") {
      guard let entry = JSONValue.parse(line)?.object, entry["type"]?.string == "event_msg" else { continue }
      let reading = parseCodexTokenCount(entry["payload"], at: at)
      if reading.context != nil || reading.usage != nil { return reading }
    }
    return MetaReading()
  }
}
