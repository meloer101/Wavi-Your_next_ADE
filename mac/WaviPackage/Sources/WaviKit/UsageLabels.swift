// Words and numbers on 设置 · 额度's statistics (PRD F11, Figma 69″ / 142J): KPI lines, axis and bar labels, start dates
// and the heatmap's facts. Port of src/renderer/settings/usage/labels.ts (and UsageStats.tsx's heatmap words); days and
// months are local in `zone`. Tests/WaviKitTests/Vectors/usage-labels.json holds its outputs
// (src/renderer/settings/usage/labels.vectors.test.ts).
import Foundation

/// One KPI (Figma 142J): label, the number and its unit, the line under it.
public struct UsageKpi: Hashable, Sendable {
  public var label: String
  public var num: String
  public var unit: String
  public var sub: String
  /// The sub line is a rise or fall.
  public var change: Bool
}

public enum UsageLabels {
  private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

  /// `11/13`.
  public static func monthDay(_ t: Double, zone: TimeZone = .current) -> String {
    let d = JSLocalDate(zone).parts(t)
    return "\(d.month + 1)/\(d.day)"
  }

  /// `11 月 13 日` / `Nov 13`.
  public static func monthDayLong(_ t: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let d = JSLocalDate(zone).parts(t)
    return UsageDisplay.date(month: d.month + 1, day: d.day, lang: lang)
  }

  /// `11 月` / `Nov`: the heatmap's month labels and a month bar's.
  public static func month(_ t: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let m = JSLocalDate(zone).parts(t).month
    return lang == .zh ? "\(m + 1) 月" : months[m]
  }

  /// `9/13 起`: where an agent's logs start.
  public static func startLabel(_ t: Double, zone: TimeZone = .current, lang: Lang) -> String {
    let d = JSLocalDate(zone).parts(t)
    return localized("\(d.month + 1)/\(d.day) 起", lang)
  }

  /// Under each bar: every day in a week, every 7th day in 30 days, every month (or every Nth when there are many).
  public static func barLabel(_ view: UsageView, _ i: Int, zone: TimeZone = .current, lang: Lang) -> String {
    let bar = view.bars[i]
    let last = i == view.bars.count - 1
    if view.unit == .month {
      let every = Int((Double(view.bars.count) / 12).rounded(.up))
      return last || i % every == 0 ? month(bar.start, zone: zone, lang: lang) : ""
    }
    if last { return localized("今天", lang) }
    if view.bars.count <= 7 {
      let weekday = JSLocalDate(zone).parts(bar.start).weekday
      let names =
        lang == .zh ? ["日", "一", "二", "三", "四", "五", "六"] : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
      return "\(monthDay(bar.start, zone: zone)) \(names[weekday])"
    }
    // Every 7th day, but none right before 今天 (they would run into each other).
    return i % 7 == 0 && i < view.bars.count - 3 ? monthDay(bar.start, zone: zone) : ""
  }

  /// The top of the chart: 1, 2, 2.5, 4 or 5 × 10ⁿ at or above the largest bar.
  public static func niceMax(_ n: Double) -> Double {
    if n <= 0 { return 1 }
    let p = pow(10, log10(n).rounded(.down))
    return [1, 2, 2.5, 4, 5, 10].map { $0 * p }.first { $0 >= n } ?? 10 * p
  }

  private static func trim(_ n: Double) -> String { JSNumber.string(JSCheck.round(n * 100) / 100) }

  /// An axis tick in the unit of the axis's top (`max`), so one axis never mixes 亿 and M (English counts in B).
  public static func axisLabel(_ n: Double, max: Double? = nil, lang: Lang) -> String {
    let max = max ?? n
    if n == 0 { return "0" }
    if lang == .zh && max >= 1e8 { return "\(trim(n / 1e8)) 亿" }
    if max >= 1e9 { return "\(trim(n / 1e9))B" }
    if max >= 1e6 { return "\(trim(n / 1e6))M" }
    if max >= 1e3 { return "\(trim(n / 1e3))K" }
    return JSNumber.string(JSCheck.round(n))
  }

  public static func shareText(_ share: Double) -> String {
    if share > 0 && share < 0.01 { return "<1%" }
    return "\(JSNumber.string(JSCheck.round(share * 100)))%"
  }

  /// Token, API 等价, 会话 and 连续使用 (最长连续 for a year or all), each with its line under it.
  public static func kpis(_ view: UsageView, zone: TimeZone = .current, lang: Lang) -> [UsageKpi] {
    let long = view.period == .year || view.period == .all
    let tokens = UsageStats.tokenParts(view.tokens, lang: lang)
    let tokenChange = UsageStats.changeText(view.tokens, before: view.previousTokens)
    let costChange = UsageStats.changeText(view.cost, before: view.previousCost)
    let startsInside = view.firstAt.map { $0 > view.start } ?? false
    let months = Swift.max(1, view.bars.filter { !$0.noRecord }.count)
    // Only a week or a month has a stretch before it to compare with.
    let previous = view.period == .week ? localized("比上周", lang) : localized("比上月", lang)
    let tokenSub: String =
      if let tokenChange {
        "\(previous) \(tokenChange)"
      } else if startsInside, let first = view.firstAt {
        localized("\(monthDayLong(first, zone: zone, lang: lang))起", lang)
      } else {
        ""
      }
    let costSub: String =
      if view.unpricedShare >= 0.01 {
        localized("未定价 \(shareText(view.unpricedShare))", lang)
      } else if let costChange {
        "\(previous) \(costChange)"
      } else if long && view.cost > 0 {
        localized("月均 \(UsageStats.formatUsd(view.cost / Double(months)))", lang)
      } else {
        ""
      }
    // The unit after the streak's number: `天`, `day` or `days` (the catalog's plural, number dropped).
    let streak =
      long
      ? UsageKpi(
        label: localized("最长连续", lang), num: String(view.longestStreak),
        unit: localized("\(view.longestStreak) 天", lang).split(separator: " ").last.map(String.init) ?? "",
        sub: view.recordedDays > 0
          ? localized("有记录的 \(view.recordedDays) 天里用了 \(view.activeDays) 天", lang) : "", change: false)
      : UsageKpi(
        label: localized("连续使用", lang), num: String(view.currentStreak),
        unit: localized("\(view.currentStreak) 天", lang).split(separator: " ").last.map(String.init) ?? "",
        sub: view.recordedDays > 0 ? localized("\(view.recordedDays) 天里用了 \(view.activeDays) 天", lang) : "",
        change: false)
    return [
      UsageKpi(label: "Token", num: tokens.num, unit: tokens.unit, sub: tokenSub, change: tokenChange != nil),
      UsageKpi(
        label: localized("API 等价", lang), num: UsageStats.formatUsd(view.cost), unit: "", sub: costSub, change: false),
      UsageKpi(
        label: localized("会话", lang), num: UsageStats.grouped(Double(view.sessions)), unit: "",
        sub: view.maxConcurrent > 1 ? localized("最多同时 \(view.maxConcurrent) 个", lang) : "", change: false),
      streak,
    ]
  }

  /// The heatmap's facts (UsageStats.tsx): `最长连续 41 天`, `最忙 10 月 21 日 · 3.1M`.
  public static func heatFacts(_ heat: Heatmap, zone: TimeZone = .current, lang: Lang) -> [String] {
    var out: [String] = []
    if heat.longestStreak > 0 { out.append(localized("最长连续 \(heat.longestStreak) 天", lang)) }
    if let busiest = heat.busiest {
      let day = monthDayLong(busiest.day, zone: zone, lang: lang)
      out.append(localized("最忙 \(day) · \(UsageStats.formatTokens(busiest.tokens, lang: lang))", lang))
    }
    return out
  }
}
