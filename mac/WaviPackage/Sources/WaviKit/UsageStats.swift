// 设置 · 额度's token statistics (PRD F11 · 额度页, Figma 69″), the port of src/shared/usage-stats.ts: the views by
// week / month / year / all and the past-year heatmap, computed from the hourly buckets WaviCore's scanner reads out of
// the agents' own logs. Each agent counts from its own oldest log line, so every view says where each agent starts and
// never extrapolates. Days, months and hours are local time in the zone passed in (the TS used the machine's);
// Tests/WaviKitTests/Vectors/usage-stats.json holds the TS outputs in two zones.
import Foundation

/// Agents whose logs carry per-message token counts and that Wavi reads (others show 暂不支持).
public enum StatsAgent: String, CaseIterable, Hashable, Sendable {
  case claude, codex, opencode, pi, grok

  public var agent: CliAgent { CliAgent(rawValue: rawValue)! }
}

public struct TokenSplit: Hashable, Sendable {
  /// Uncached input.
  public var input: Double
  /// Output, reasoning included.
  public var output: Double
  public var cacheRead: Double
  public var cacheWrite: Double

  public init(input: Double = 0, output: Double = 0, cacheRead: Double = 0, cacheWrite: Double = 0) {
    self.input = input
    self.output = output
    self.cacheRead = cacheRead
    self.cacheWrite = cacheWrite
  }

  public var tokens: Double { input + output + cacheRead + cacheWrite }
}

/// One agent's use in one local hour, for one model and project.
public struct UsageBucket: Hashable, Sendable {
  /// Epoch ms of the local hour's start.
  public var hour: Double
  public var agent: StatsAgent
  public var model: String
  public var project: String
  public var split: TokenSplit
  /// USD at API prices (the log's own cost when it has one, else the price table) for the priced part.
  public var cost: Double
  /// Tokens of a model with no known price.
  public var unpriced: Double

  public init(
    hour: Double, agent: StatsAgent, model: String, project: String, split: TokenSplit, cost: Double,
    unpriced: Double
  ) {
    self.hour = hour
    self.agent = agent
    self.model = model
    self.project = project
    self.split = split
    self.cost = cost
    self.unpriced = unpriced
  }
}

/// One stretch of a conversation: its usage lines with no gap over half an hour. A conversation may have several.
public struct SessionSpan: Hashable, Sendable {
  public var agent: StatsAgent
  /// The conversation's id: stretches with one id are one session.
  public var id: String
  public var start: Double
  public var end: Double

  public init(agent: StatsAgent, id: String, start: Double, end: Double) {
    self.agent = agent
    self.id = id
    self.start = start
    self.end = end
  }
}

public struct UsageDataset: Hashable, Sendable {
  public var buckets: [UsageBucket]
  public var sessions: [SessionSpan]
  /// Each agent's oldest usage line still on disk.
  public var firstAt: [StatsAgent: Double]

  public init(buckets: [UsageBucket] = [], sessions: [SessionSpan] = [], firstAt: [StatsAgent: Double] = [:]) {
    self.buckets = buckets
    self.sessions = sessions
    self.firstAt = firstAt
  }
}

public enum StatsPeriod: String, CaseIterable, Sendable {
  case week, month, year, all
}

public struct UsageBar: Hashable, Sendable {
  public var start: Double
  public var end: Double
  public var tokens: Double
  public var perAgent: [StatsAgent: Double]
  /// Before the oldest log of any agent: drawn as an empty frame.
  public var noRecord: Bool
}

public struct ShareRow: Hashable, Sendable {
  public var key: String
  public var tokens: Double
  /// 0–1 of the period's tokens.
  public var share: Double

  public init(key: String, tokens: Double, share: Double) {
    self.key = key
    self.tokens = tokens
    self.share = share
  }
}

public struct AgentShareRow: Hashable, Sendable {
  public var row: ShareRow
  public var agent: StatsAgent
  public var firstAt: Double
}

public struct UsageView: Hashable, Sendable {
  public enum Unit: String, Sendable { case day, month }

  public var period: StatsPeriod
  public var start: Double
  /// Bars are days (week, month) or months (year, all).
  public var unit: Unit
  public var tokens: Double
  /// The same length right before; nil when that stretch is not fully on record (or for year / all).
  public var previousTokens: Double?
  public var cost: Double
  public var previousCost: Double?
  /// Share of the period's tokens with no known price (0–1).
  public var unpricedShare: Double
  public var sessions: Int
  public var maxConcurrent: Int
  /// Days with use, of the days on record in the period.
  public var activeDays: Int
  public var recordedDays: Int
  /// Consecutive days with use up to today (or yesterday when today has none yet).
  public var currentStreak: Int
  public var longestStreak: Int
  /// Oldest log over all agents, nil with no record at all.
  public var firstAt: Double?
  /// Agents whose oldest log falls inside the period, oldest first.
  public var startsInPeriod: [AgentStart]
  public var bars: [UsageBar]
  public var byAgent: [AgentShareRow]
  public var byModel: [ShareRow]
  public var byProject: [ShareRow]
  /// Tokens per hour of day, 0–23.
  public var hours: [Double]
}

public struct AgentStart: Hashable, Sendable {
  public var agent: StatsAgent
  public var at: Double
}

public struct HeatDay: Hashable, Sendable {
  public var day: Double
  public var tokens: Double
  /// 0 none … 4 most; nil: before any log.
  public var level: Int?
}

public struct Heatmap: Hashable, Sendable {
  /// 53 columns × 7 rows (Monday first), oldest first; the last column ends on today's week (later days omitted).
  public var days: [HeatDay]
  public var longestStreak: Int
  public var busiest: HeatDay?
}

public enum UsageStats {
  static let dayMs = JSLocalDate.dayMs
  /// `WAVI_WORKTREES_DIR` (src/shared/git-worktrees.ts): Wavi's worktrees under the home folder.
  static let waviWorktreesDir = ".tr/worktrees"

  public static func startOfDay(_ t: Double, zone: TimeZone = .current) -> Double {
    JSLocalDate(zone).startOfDay(t)
  }

  /// The project a working directory belongs to: Wavi's and Claude's worktrees count as their repository.
  public static func projectOf(_ cwd: String, home: String) -> String {
    let parts = trimTrailingSlashes(cwd).jsSplit("/")
    if let claudeAt = parts.lastIndex(of: "worktrees"), claudeAt > 1, parts[claudeAt - 1] == ".claude" {
      return parts[claudeAt - 2]
    }
    let tr = "\(trimTrailingSlashes(home))/\(waviWorktreesDir)/"
    if cwd.jsStarts(with: tr) {
      let first = cwd.jsDropFirst(tr.utf16.count).jsSplit("/")[0]
      return first.isEmpty ? cwd : first
    }
    let last = parts[parts.count - 1]
    return last.isEmpty ? cwd : last
  }

  /// `text.replace(/\/+$/, '')`.
  static func trimTrailingSlashes(_ text: String) -> String {
    var units = Array(text.utf16)
    while units.last == 0x2F { units.removeLast() }
    return JSText.string(units)
  }

  static func range(_ period: StatsPeriod, now: Double, firstAt: Double?, _ date: JSLocalDate)
    -> (start: Double, unit: UsageView.Unit, count: Int)
  {
    let today = date.startOfDay(now)
    switch period {
    case .week: return (date.addDays(today, -6), .day, 7)
    case .month: return (date.addDays(today, -29), .day, 30)
    case .year: return (date.monthStart(now, -11), .month, 12)
    case .all:
      let first = date.monthStart(firstAt ?? now)
      let d0 = date.parts(first)
      let d1 = date.parts(now)
      return (first, .month, (d1.year - d0.year) * 12 + d1.month - d0.month + 1)
    }
  }

  static func oldest(_ firstAt: [StatsAgent: Double]) -> Double? { firstAt.values.min() }

  static func dailyTotals(_ buckets: [UsageBucket], _ date: JSLocalDate) -> [Double: Double] {
    var days: [Double: Double] = [:]
    for b in buckets { days[date.startOfDay(b.hour), default: 0] += b.split.tokens }
    return days
  }

  /// Longest run of consecutive used days from `from` to `to` (both day starts).
  static func longestRun(_ days: [Double: Double], from: Double, to: Double, _ date: JSLocalDate) -> Int {
    var best = 0
    var run = 0
    var d = from
    while d <= to {
      run = (days[d] ?? 0) > 0 ? run + 1 : 0
      best = max(best, run)
      d = date.addDays(d, 1)
    }
    return best
  }

  /// JavaScript's `localeCompare` (ICU's default collation), which Foundation's comparison with a locale matches.
  static func localeCompare(_ a: String, _ b: String) -> Int {
    switch a.compare(b, locale: Locale(identifier: "en_US")) {
    case .orderedAscending: -1
    case .orderedDescending: 1
    case .orderedSame: 0
    }
  }

  /// `Array.prototype.sort`: stable, `areInIncreasingOrder` from a comparator's sign.
  static func stableSorted<T>(_ items: [T], _ compare: (T, T) -> Double) -> [T] {
    items.enumerated().sorted { a, b in
      let c = compare(a.element, b.element)
      return c != 0 ? c < 0 : a.offset < b.offset
    }.map(\.element)
  }

  /// A `Map<string, number>`'s entries in insertion order.
  struct Tally {
    var keys: [String] = []
    var values: [String: Double] = [:]

    mutating func add(_ key: String, _ amount: Double) {
      if values[key] == nil { keys.append(key) }
      values[key, default: 0] += amount
    }
  }

  static func shareRows(_ tally: Tally, total: Double) -> [ShareRow] {
    let entries = tally.keys.map { ($0, tally.values[$0]!) }.filter { $0.1 > 0 }
    return stableSorted(entries) { a, b in
      let byTokens = b.1 - a.1
      return byTokens != 0 ? byTokens : Double(localeCompare(a.0, b.0))
    }.map { ShareRow(key: $0.0, tokens: $0.1, share: total > 0 ? $0.1 / total : 0) }
  }

  /// The top `keep` rows, the rest folded into one row keyed `other:N` (N = how many were folded).
  public static func foldRows(_ rows: [ShareRow], keep: Int = 4) -> [ShareRow] {
    if rows.count <= keep + 1 { return rows }
    let rest = rows[keep...]
    return Array(rows[..<keep]) + [
      ShareRow(
        key: "other:\(rest.count)", tokens: rest.reduce(0) { $0 + $1.tokens },
        share: rest.reduce(0) { $0 + $1.share })
    ]
  }

  static func maxOverlap(_ sessions: [SessionSpan], start: Double, end: Double) -> Int {
    var events: [(Double, Int)] = []
    for s in sessions {
      if s.end < start || s.start >= end { continue }
      events.append((max(s.start, start), 1))
      events.append((min(s.end, end), -1))
    }
    // Starts before ends at the same instant: two sessions touching at one moment overlap.
    let sorted = stableSorted(events) { a, b in a.0 != b.0 ? a.0 - b.0 : Double(b.1 - a.1) }
    var now = 0
    var best = 0
    for (_, delta) in sorted {
      now += delta
      best = max(best, now)
    }
    return best
  }

  public static func usageView(_ data: UsageDataset, period: StatsPeriod, now: Double, zone: TimeZone = .current)
    -> UsageView
  {
    let date = JSLocalDate(zone)
    let firstAt = oldest(data.firstAt)
    let (start, unit, count) = range(period, now: now, firstAt: firstAt, date)
    let end = now
    func barStart(_ i: Int) -> Double { unit == .day ? date.addDays(start, i) : date.monthStart(start, i) }
    var bars = (0..<count).map { i in
      let s = barStart(i)
      let e = barStart(i + 1)
      return UsageBar(start: s, end: e, tokens: 0, perAgent: [:], noRecord: firstAt.map { e <= $0 } ?? true)
    }
    var barAt: [Double: Int] = [:]
    for (i, bar) in bars.enumerated() { barAt[bar.start] = i }
    var split = TokenSplit()
    var cost = 0.0
    var unpriced = 0.0
    var agents = Tally()
    var models = Tally()
    var projects = Tally()
    var hours = [Double](repeating: 0, count: 24)
    let span = start == end ? 1 : end - start
    let prevStart = start - span
    var previousTokens = 0.0
    var previousCost = 0.0
    for b in data.buckets {
      let tokens = b.split.tokens
      if b.hour >= prevStart && b.hour < start {
        previousTokens += tokens
        previousCost += b.cost
      }
      if b.hour < start || b.hour > end { continue }
      split.input += b.split.input
      split.output += b.split.output
      split.cacheRead += b.split.cacheRead
      split.cacheWrite += b.split.cacheWrite
      cost += b.cost
      unpriced += b.unpriced
      agents.add(b.agent.rawValue, tokens)
      models.add(b.model.isEmpty ? "?" : b.model, tokens)
      projects.add(b.project, tokens)
      hours[date.parts(b.hour).hours] += tokens
      if let i = barAt[unit == .day ? date.startOfDay(b.hour) : date.monthStart(b.hour)] {
        bars[i].tokens += tokens
        bars[i].perAgent[b.agent, default: 0] += tokens
      }
    }
    let tokens = split.tokens
    let comparable = (period == .week || period == .month) && firstAt.map { $0 <= prevStart } == true
    let days = dailyTotals(data.buckets, date)
    let today = date.startOfDay(now)
    let recordFrom = max(date.startOfDay(start), firstAt.map(date.startOfDay) ?? today + dayMs)
    var activeDays = 0
    var recordedDays = 0
    var d = recordFrom
    while d <= today {
      recordedDays += 1
      if (days[d] ?? 0) > 0 { activeDays += 1 }
      d = date.addDays(d, 1)
    }
    var currentStreak = 0
    d = (days[today] ?? 0) > 0 ? today : date.addDays(today, -1)
    while (days[d] ?? 0) > 0 {
      currentStreak += 1
      d = date.addDays(d, -1)
    }
    let starts = StatsAgent.allCases.compactMap { agent -> AgentStart? in
      guard let at = data.firstAt[agent], at >= start, at <= end else { return nil }
      return AgentStart(agent: agent, at: at)
    }
    let byAgent = shareRows(agents, total: tokens).map { row in
      let agent = StatsAgent(rawValue: row.key)!
      return AgentShareRow(row: row, agent: agent, firstAt: data.firstAt[agent] ?? start)
    }
    var sessionKeys = Set<String>()
    for s in data.sessions where s.end >= start && s.start <= end { sessionKeys.insert("\(s.agent.rawValue)\0\(s.id)") }
    return UsageView(
      period: period, start: start, unit: unit, tokens: tokens, previousTokens: comparable ? previousTokens : nil,
      cost: cost, previousCost: comparable ? previousCost : nil, unpricedShare: tokens > 0 ? unpriced / tokens : 0,
      sessions: sessionKeys.count, maxConcurrent: maxOverlap(data.sessions, start: start, end: end),
      activeDays: activeDays, recordedDays: recordedDays, currentStreak: currentStreak,
      longestStreak: longestRun(days, from: recordFrom, to: today, date), firstAt: firstAt,
      startsInPeriod: stableSorted(starts) { $0.at - $1.at }, bars: bars, byAgent: byAgent,
      byModel: foldRows(shareRows(models, total: tokens)), byProject: foldRows(shareRows(projects, total: tokens)),
      hours: hours)
  }

  /// The past year by day, GitHub-style: 53 Monday-first weeks ending with today's.
  public static func heatmap(_ data: UsageDataset, now: Double, zone: TimeZone = .current) -> Heatmap {
    let date = JSLocalDate(zone)
    let today = date.startOfDay(now)
    let weekday = (date.parts(today).weekday + 6) % 7
    let first = date.addDays(today, -(52 * 7 + weekday))
    let recordFrom = oldest(data.firstAt).map(date.startOfDay) ?? .infinity
    let totals = dailyTotals(data.buckets, date)
    var used: [Double] = []
    var days: [HeatDay] = []
    var d = first
    while d <= today {
      let tokens = totals[d] ?? 0
      if tokens > 0 && d >= recordFrom { used.append(tokens) }
      days.append(HeatDay(day: d, tokens: tokens, level: d < recordFrom ? nil : 0))
      d = date.addDays(d, 1)
    }
    // Levels by rank among the used days (quartiles), so one huge day does not wash out the rest; the busiest is 4.
    let sorted = used.sorted()
    func atOrBelow(_ v: Double) -> Int {
      var lo = 0
      var hi = sorted.count
      while lo < hi {
        let mid = (lo + hi) >> 1
        if sorted[mid] <= v { lo = mid + 1 } else { hi = mid }
      }
      return lo
    }
    var busiest: HeatDay?
    for i in days.indices {
      let h = days[i]
      guard h.level != nil, h.tokens > 0 else { continue }
      days[i].level = max(1, Int((Double(atOrBelow(h.tokens)) / Double(sorted.count) * 4).rounded(.up)))
      if busiest == nil || h.tokens > busiest!.tokens { busiest = days[i] }
    }
    let streakFrom = max(first, recordFrom == .infinity ? today + dayMs : recordFrom)
    return Heatmap(
      days: days, longestStreak: longestRun(totals, from: streakFrom, to: today, date), busiest: busiest)
  }

  /// `4.82 亿` / `3,650 万` / `8,200` (Chinese) or `4.82 B` / `36.5 M` / `8,200` (English), split so the number and
  /// the unit can be set apart. The two languages group by different powers, so each has its own branch; the units are
  /// part of the number format, not catalog strings.
  public static func tokenParts(_ n: Double, lang: Lang) -> (num: String, unit: String) {
    switch lang {
    case .zh:
      if n >= 1e8 { return (toFixed(n / 1e8, n >= 1e10 ? 0 : n >= 1e9 ? 1 : 2), "亿") }
      if n >= 1e4 { return (grouped(JSCheck.round(n / 1e4)), "万") }
      return (grouped(JSCheck.round(n)), "")
    case .en:
      if n >= 1e9 { return (toFixed(n / 1e9, n >= 1e11 ? 0 : n >= 1e10 ? 1 : 2), "B") }
      if n >= 1e6 { return (toFixed(n / 1e6, n >= 1e8 ? 0 : n >= 1e7 ? 1 : 2), "M") }
      if n >= 1e4 { return (grouped(JSCheck.round(n / 1e3)), "K") }
      return (grouped(JSCheck.round(n)), "")
    }
  }

  public static func formatTokens(_ n: Double, lang: Lang) -> String {
    let (num, unit) = tokenParts(n, lang: lang)
    return unit.isEmpty ? num : "\(num) \(unit)"
  }

  public static func formatUsd(_ n: Double) -> String { "$" + grouped(JSCheck.round(n)) }

  /// `+23%` / `-8%`, or nil when there is nothing to compare with.
  public static func changeText(_ now: Double, before: Double?) -> String? {
    guard let before, before > 0 else { return nil }
    let pct = JSCheck.round((now - before) / before * 100)
    return "\(pct >= 0 ? "+" : "")\(JSNumber.string(pct))%"
  }

  /// `n.toLocaleString('en-US')` for a whole number: thousands separated by commas.
  static func grouped(_ n: Double) -> String {
    guard n.isFinite else { return n.isNaN ? "NaN" : n > 0 ? "∞" : "-∞" }
    if n < 0 { return "-" + grouped(-n) }
    let digits = Array(toFixed(n, 0))
    var out = ""
    for (i, c) in digits.enumerated() {
      if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
      out.append(c)
    }
    return out
  }

  /// `x.toFixed(digits)` for 0 ≤ x < 1e21: the exact binary value rounded half up, as ECMAScript specifies (printf
  /// would round a tie to even).
  static func toFixed(_ x: Double, _ digits: Int) -> String {
    guard x.isFinite, x >= 0, x < 1e21 else { return JSNumber.string(x) }
    // A double's exact decimal expansion has at most 1074 fraction digits, so this text is not rounded at all.
    let exact = String(format: "%.1100f", x)
    let parts = exact.split(separator: ".", maxSplits: 1)
    var whole = Array(parts[0]).map { Int($0.asciiValue! - 48) }
    let fraction = Array(parts.count > 1 ? parts[1] : "").map { Int($0.asciiValue! - 48) }
    var kept = Array(fraction.prefix(digits))
    kept += [Int](repeating: 0, count: max(0, digits - kept.count))
    let roundUp = fraction.count > digits && fraction[digits] >= 5
    if roundUp {
      var all = whole + kept
      var i = all.count - 1
      while i >= 0 {
        if all[i] == 9 {
          all[i] = 0
          i -= 1
        } else {
          all[i] += 1
          break
        }
      }
      if i < 0 { all.insert(1, at: 0) }
      whole = Array(all.prefix(all.count - digits))
      kept = Array(all.suffix(digits))
    }
    let text = whole.map(String.init).joined()
    return digits > 0 ? text + "." + kept.map(String.init).joined() : text
  }
}
