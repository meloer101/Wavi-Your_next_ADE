// The account's plan usage per vendor (PRD F11), the pure part of src/main/hooks/usage-store.ts and the cadences of
// src/main/hooks/plan-usage-poller.ts. Any session's reading is the whole account's, so WaviCore's store sends the
// merged figures to every window and keeps them in `plan-usage.json` (alerts announced in `usage-alerts.json`).
// Readings come from several places that see the account at different moments — every session's statusLine or rollout
// and the polled account answer — so they are merged per window: within one period usage only grows, so the higher
// figure is the newer one; a later reset time is a new period. The one exception is the provider lowering a window
// without moving its end (a usage reset the user bought or was given): only the account answer can say so, and the
// sessions' readings of that window are pre-reset until it ends. Tests/WaviKitTests/Vectors/usage-store.json holds the
// TS outputs.
import Foundation

/// The highest level already announced for a window's current period.
public struct AlertMark: Hashable, Sendable {
  public var vendor: CliAgent
  public var minutes: Double
  public var scope: String?
  public var resetsAt: Double?
  public var level: UsageAlertLevel
}

/// What one ask of the account said (the poller's `fetch`).
public enum PollOutcome: Hashable, Sendable {
  /// The account answered; `usage` nil when it has no plan windows right now. `plan` as the CLI names it.
  case ok(usage: VendorUsage?, plan: String?)
  /// It never will (API-key login, CLI too old or missing): stop until the vendor is used again.
  case unsupported(state: UsageAccountState, detail: String)
  case error(detail: String, retryAfterMs: Double?)
}

/// What one reading changed: what to send to the windows, what to write, what to announce.
public struct PlanUsageChange: Hashable, Sendable {
  /// The vendor's merged figures for every window; nil when they are the same as before and recent.
  public var broadcast: VendorUsage?
  /// `plan-usage.json`'s new text; nil when nothing changed.
  public var usageFile: String?
  public var alerts: [UsageAlert] = []
  /// `usage-alerts.json`'s new text; nil when the marks did not change.
  public var marksFile: String?
}

public enum PlanUsage {
  /// The same figures again are passed on at most this often (they refresh the popover's "N 分钟前更新").
  public static let unchangedRefreshMs = 60_000.0
  /// Readings older than this (a replayed log, a stale file) never raise an alert.
  public static let alertFreshMs = 10 * 60_000.0
  /// Two readings of one window whose reset times differ by less than this are the same period.
  static let samePeriodMs = 10 * 60_000.0
  /// A newer account answer this many points below the held figure, same period, means the provider reset the window
  /// early (a small dip is the account's own lag behind a session's live reading).
  public static let resetDrop = 5.0
  /// The pace is the slope over this much of the latest readings…
  public static let rateLookbackMs = 60 * 60_000.0
  /// …and needs readings at least this far apart (a 5-minute poll gives three).
  public static let rateMinSpanMs = 15 * 60_000.0

  static func isVendor(_ value: String) -> CliAgent? {
    CliAgent(rawValue: value).flatMap { $0.isUsageVendor ? $0 : nil }
  }

  static func scopeOf(_ value: OrderedJSON?) -> String? {
    guard let s = value?.string, !s.isEmpty, s.utf16.count <= 30 else { return nil }
    return s
  }

  public static func parseStoredMarks(_ raw: OrderedJSON?) -> [AlertMark] {
    guard let list = raw?.array else { return [] }
    return list.compactMap { m in
      guard let vendor = m["vendor"]?.string.flatMap(isVendor), let minutes = JSCheck.finite(m["minutes"]),
        let level = m["level"]?.number.flatMap({ n in UsageAlertLevel.allCases.first { Double($0.rawValue) == n } })
      else { return nil }
      return AlertMark(
        vendor: vendor, minutes: minutes, scope: scopeOf(m["scope"]), resetsAt: JSCheck.finite(m["resetsAt"]),
        level: level)
    }
  }

  /// What a stored file may say; anything else is dropped.
  public static func parseStoredUsage(_ raw: OrderedJSON?) -> [VendorUsage] {
    guard let list = raw?.array else { return [] }
    var out: [VendorUsage] = []
    for item in list {
      guard let vendor = item["vendor"]?.string.flatMap(isVendor), let at = JSCheck.finite(item["at"]),
        let raws = item["windows"]?.array
      else { continue }
      let windows = raws.compactMap { w -> UsageWindow? in
        guard w.object != nil, let minutes = JSCheck.finite(w["minutes"]), minutes > 0,
          let percent = JSCheck.finite(w["percent"]), percent >= 0, percent <= 100
        else { return nil }
        return UsageWindow(
          minutes: minutes, scope: scopeOf(w["scope"]), percent: percent, resetsAt: JSCheck.finite(w["resetsAt"]))
      }
      if !windows.isEmpty && !out.contains(where: { $0.vendor == vendor }) {
        out.append(VendorUsage(vendor: vendor, windows: windows, at: at))
      }
    }
    return out
  }

  static func samePeriod(_ a: Double?, _ b: Double?) -> Bool {
    if a == b { return true }
    guard let a, let b else { return false }
    return abs(a - b) < samePeriodMs
  }

  /// The alert a window's new reading raises, if it crossed a level not yet announced this period.
  public static func crossedAlert(_ vendor: CliAgent, _ w: UsageWindow, _ mark: AlertMark?) -> UsageAlert? {
    guard let level = SessionMeta.usageAlertLevel(w.percent) else { return nil }
    if let mark, samePeriod(mark.resetsAt, w.resetsAt), level <= mark.level { return nil }
    return UsageAlert(
      vendor: vendor, minutes: w.minutes, scope: w.scope.flatMap { $0.isEmpty ? nil : $0 }, percent: w.percent,
      level: level, resetsAt: w.resetsAt)
  }

  /// Whether a newer account answer says the provider lowered this window within its period.
  public static func lowered(_ held: UsageWindow, _ next: UsageWindow, nextIsAccountAndNewer: Bool) -> Bool {
    nextIsAccountAndNewer && samePeriod(held.resetsAt, next.resetsAt) && held.percent - next.percent >= resetDrop
  }

  /// One window from two readings of it.
  static func mergeWindow(_ held: UsageWindow, _ next: UsageWindow, nextIsNewer: Bool, nextIsAccount: Bool)
    -> UsageWindow
  {
    guard let heldReset = held.resetsAt, let nextReset = next.resetsAt else { return nextIsNewer ? next : held }
    if lowered(held, next, nextIsAccountAndNewer: nextIsAccount && nextIsNewer) { return next }
    if samePeriod(heldReset, nextReset) {
      // A reader that has not heard of the latest use (an idle session, a cached answer) reports less, never more.
      var top = next.percent >= held.percent ? next : held
      top.resetsAt = max(heldReset, nextReset)
      return top
    }
    // A later reset is a newer period (also when the provider resets a window early); an earlier one is an old reading.
    return nextReset > heldReset ? next : held
  }

  static func stripRate(_ w: UsageWindow) -> UsageWindow {
    var w = w
    w.rate = nil
    return w
  }

  /// The account as it stands after `next`. A complete reading (the polled account answer) names every window there
  /// is, so windows it leaves out are gone; a session's reading only names some, so the others are kept.
  public static func mergeUsage(_ held: VendorUsage?, _ next: VendorUsage) -> VendorUsage {
    guard let held else { return VendorUsage(vendor: next.vendor, windows: next.windows.map(stripRate), at: next.at) }
    let nextIsNewer = next.at >= held.at
    // A `Map` of the held windows: one per key, the last one, at the first one's place.
    var heldKeys: [String] = []
    var heldByKey: [String: UsageWindow] = [:]
    for w in held.windows {
      let key = SessionMeta.windowKey(w)
      if heldByKey[key] == nil { heldKeys.append(key) }
      heldByKey[key] = w
    }
    var windows: [UsageWindow] = []
    for w in next.windows {
      let key = SessionMeta.windowKey(w)
      let h = heldByKey[key]
      windows.append(
        stripRate(h.map { mergeWindow($0, w, nextIsNewer: nextIsNewer, nextIsAccount: next.complete == true) } ?? w))
      heldByKey[key] = nil
      heldKeys.removeAll { $0 == key }
    }
    if next.complete != true {
      for key in heldKeys { if let h = heldByKey[key] { windows.append(stripRate(h)) } }
    }
    let sorted = UsageStats.stableSorted(windows) { a, b in
      a.minutes != b.minutes ? a.minutes - b.minutes : Double(UsageStats.localeCompare(a.scope ?? "", b.scope ?? ""))
    }
    return VendorUsage(vendor: next.vendor, windows: sorted, at: max(held.at, next.at))
  }

  public struct Sample: Hashable, Sendable {
    public var at: Double
    public var percent: Double

    public init(at: Double, percent: Double) {
      self.at = at
      self.percent = percent
    }
  }

  /// Percent per hour from one period's samples, measured back from the newest; nil when they span too little.
  public static func recentRate(_ samples: [Sample]) -> Double? {
    guard let newest = samples.last else { return nil }
    // The last sample before the lookback anchors its start, so a quiet hour still counts as a slope of 0.
    var first = samples.firstIndex { $0.at >= newest.at - rateLookbackMs } ?? -1
    if first > 0 { first -= 1 }
    let oldest = samples[max(0, first)]
    let span = newest.at - oldest.at
    if span < rateMinSpanMs { return nil }
    return JSCheck.round(max(0, newest.percent - oldest.percent) / span * 3_600_000 * 10) / 10
  }

  /// Codex's own TUI cadence (0.154+): every 60 s in use, 30 s from 75 %, 15 s from 90 %; idle every 10 minutes.
  public static func codexInterval(active: Bool, top: Double) -> Double {
    if !active { return 10 * 60_000 }
    if top >= 90 { return 15_000 }
    if top >= 75 { return 30_000 }
    return 60_000
  }

  /// Claude's usage endpoint turns away clients that ask too often (a 429 that can last an hour), and a running
  /// session's statusLine already brings the live 5 h / 7 d figures: every 5 minutes in use (2 from 90 %), 15 idle.
  public static func claudeInterval(active: Bool, top: Double) -> Double {
    if !active { return 15 * 60_000 }
    return top >= 90 ? 2 * 60_000 : 5 * 60_000
  }

  /// `JSON.stringify` of the stored usage (without the paces).
  public static func usageFileText(_ list: [VendorUsage]) -> String {
    OrderedJSON.array(
      list.map { u in
        .fields([
          ("vendor", .string(u.vendor.rawValue)), ("at", .number(u.at)),
          ("windows", .array(u.windows.map { windowJSON(stripRate($0)) })),
        ])
      }
    ).stringify()
  }

  static func windowJSON(_ w: UsageWindow) -> OrderedJSON {
    .fields([
      ("minutes", .number(w.minutes)), ("scope", w.scope.map(OrderedJSON.string)), ("percent", .number(w.percent)),
      ("resetsAt", w.resetsAt.map(OrderedJSON.number)), ("rate", w.rate.map(OrderedJSON.number)),
    ])
  }

  public static func marksFileText(_ marks: [AlertMark]) -> String {
    OrderedJSON.array(
      marks.map { m in
        .fields([
          ("vendor", .string(m.vendor.rawValue)), ("minutes", .number(m.minutes)),
          ("scope", m.scope.map(OrderedJSON.string)), ("level", .number(Double(m.level.rawValue))),
          ("resetsAt", m.resetsAt.map(OrderedJSON.number)),
        ])
      }
    ).stringify()
  }
}

/// What the store holds: each vendor's merged figures, the alerts announced, and (memory only) each window's recent
/// readings for the pace and the periods the account lowered. WaviCore's store keeps one, loads it from the two files
/// and carries out each `update`'s change.
public struct PlanUsageState: Sendable {
  private var vendors: [CliAgent] = []
  private var byVendor: [CliAgent: VendorUsage] = [:]
  private var markKeys: [String] = []
  private var marks: [String: AlertMark] = [:]
  /// Per vendor and window: the current period's readings (memory only; a restart starts over).
  private var samples: [String: (period: Double?, points: [PlanUsage.Sample])] = [:]
  /// Per vendor and window: the period the account lowered (memory only); sessions' readings of it are pre-reset.
  private var loweredPeriods: [String: Double?] = [:]

  /// From the stored files' parsed JSON (nil or anything unreadable starts empty).
  public init(stored: OrderedJSON? = nil, marks: OrderedJSON? = nil) {
    for usage in PlanUsage.parseStoredUsage(stored) {
      vendors.append(usage.vendor)
      byVendor[usage.vendor] = usage
    }
    for mark in PlanUsage.parseStoredMarks(marks) { setMark("\(mark.vendor.rawValue):\(markKey(mark))", mark) }
  }

  private func markKey(_ m: AlertMark) -> String { SessionMeta.windowKey(minutes: m.minutes, scope: m.scope) }

  private mutating func setMark(_ key: String, _ mark: AlertMark) {
    if marks[key] == nil { markKeys.append(key) }
    marks[key] = mark
  }

  private mutating func deleteMark(_ key: String) -> Bool {
    guard marks.removeValue(forKey: key) != nil else { return false }
    markKeys.removeAll { $0 == key }
    return true
  }

  public var list: [VendorUsage] { vendors.compactMap { byVendor[$0] } }

  public var alertMarks: [AlertMark] { markKeys.compactMap { marks[$0] } }

  /// A new reading from a session or the poller, merged into what is held (sessions report out of order). `now` is
  /// the clock, for the alerts.
  public mutating func update(_ reading: VendorUsage, now: Double) -> PlanUsageChange {
    var change = PlanUsageChange()
    let held = byVendor[reading.vendor]
    var marksChanged = false
    let usage = withoutPreReset(held, reading, marksChanged: &marksChanged)
    let merged = withRates(PlanUsage.mergeUsage(held, usage), usage)
    change.alerts = checkAlerts(merged, readAt: usage.at, now: now, marksChanged: &marksChanged)
    if marksChanged { change.marksFile = PlanUsage.marksFileText(alertMarks) }
    if let held, SessionMeta.sameUsage(held, merged), merged.at - held.at < PlanUsage.unchangedRefreshMs {
      return change
    }
    if byVendor[usage.vendor] == nil { vendors.append(usage.vendor) }
    byVendor[usage.vendor] = merged
    change.broadcast = merged
    change.usageFile = PlanUsage.usageFileText(list)
    return change
  }

  /// Notes the windows a newer account answer lowered within their period (their alerts start over), and leaves out
  /// of a session's reading the windows lowered this period: until its next response a session repeats the pre-reset
  /// figure.
  private mutating func withoutPreReset(_ held: VendorUsage?, _ reading: VendorUsage, marksChanged: inout Bool)
    -> VendorUsage
  {
    if reading.complete == true {
      var heldByKey: [String: UsageWindow] = [:]
      for w in held?.windows ?? [] { heldByKey[SessionMeta.windowKey(w)] = w }
      for w in reading.windows {
        let key = "\(reading.vendor.rawValue):\(SessionMeta.windowKey(w))"
        guard let held, let h = heldByKey[SessionMeta.windowKey(w)],
          PlanUsage.lowered(h, w, nextIsAccountAndNewer: reading.at >= held.at)
        else { continue }
        loweredPeriods[key] = .some(w.resetsAt)
        samples[key] = nil
        if deleteMark(key) { marksChanged = true }
      }
      return reading
    }
    var filtered = reading
    filtered.windows = reading.windows.filter { w in
      let key = "\(reading.vendor.rawValue):\(SessionMeta.windowKey(w))"
      guard let period = loweredPeriods[key] else { return true }
      if PlanUsage.samePeriod(period, w.resetsAt) { return false }
      loweredPeriods[key] = nil
      return true
    }
    return filtered
  }

  /// Records the windows the reading named (at the reading's time) and attaches each window's recent pace.
  private mutating func withRates(_ merged: VendorUsage, _ reading: VendorUsage) -> VendorUsage {
    let named = Set(reading.windows.map(SessionMeta.windowKey))
    var out = merged
    out.windows = merged.windows.map { w in
      let key = "\(merged.vendor.rawValue):\(SessionMeta.windowKey(w))"
      var list = samples[key] ?? (w.resetsAt, [])
      // A new period starts its own samples.
      if let reset = w.resetsAt, let period = list.period, !PlanUsage.samePeriod(period, reset) { list = (reset, []) }
      if named.contains(SessionMeta.windowKey(w)) {
        let prev = list.points.last
        let at = max(reading.at, prev?.at ?? 0)
        if prev == nil || prev!.percent != w.percent || at - prev!.at >= 60_000 {
          list.points.append(PlanUsage.Sample(at: at, percent: w.percent))
        }
        list.points = list.points.filter { $0.at >= at - 2 * PlanUsage.rateLookbackMs }
      }
      samples[key] = list
      var w = w
      if let rate = PlanUsage.recentRate(list.points) { w.rate = rate }
      return w
    }
    return out
  }

  private mutating func checkAlerts(_ usage: VendorUsage, readAt: Double, now: Double, marksChanged: inout Bool)
    -> [UsageAlert]
  {
    if now - readAt > PlanUsage.alertFreshMs { return [] }
    var alerts: [UsageAlert] = []
    for w in usage.windows {
      if let reset = w.resetsAt, reset <= now { continue }
      let key = "\(usage.vendor.rawValue):\(SessionMeta.windowKey(w))"
      guard let alert = PlanUsage.crossedAlert(usage.vendor, w, marks[key]) else { continue }
      setMark(
        key,
        AlertMark(
          vendor: usage.vendor, minutes: w.minutes, scope: w.scope.flatMap { $0.isEmpty ? nil : $0 },
          resetsAt: w.resetsAt, level: alert.level))
      marksChanged = true
      alerts.append(alert)
    }
    return alerts
  }
}
