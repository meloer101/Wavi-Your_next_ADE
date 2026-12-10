// 定时任务's text (PRD F24, Figma 67′): the port of src/shared/schedule.ts's ── labels ── part and of the run reasons
// that src/main/schedules (scheduler.ts, index.ts) write into schedules.json. Local time in a given zone, as
// ScheduleTime.swift. Strings are in Localizable.xcstrings with the Chinese text as keys; a text whose Chinese is
// already a key with another English text (`每天 %@` is AgentEvents' `daily at %@`, the weekday names) has a
// `schedule.` key of its own. Replayed against Vectors/schedule.json.
import Foundation

public enum ScheduleLabels {
  /// `String(n).padStart(2, '0')`, with JavaScript's `NaN` for an Invalid Date's field.
  static func pad(_ n: Int?) -> String {
    guard let n else { return "NaN" }
    return n < 10 && n >= 0 ? "0\(n)" : String(n)
  }

  /// `HH:mm` of `t` in `zone`.
  public static func clock(_ t: Double, zone: TimeZone) -> String {
    let f = LocalClock(zone: zone).fields(t)
    return "\(pad(f?.hours)):\(pad(f?.minutes))"
  }

  /// `MM-DD` of `t` in `zone`.
  public static func monthDay(_ t: Double, zone: TimeZone) -> String {
    let f = LocalClock(zone: zone).fields(t)
    return "\(pad(f.map { $0.month + 1 }))-\(pad(f?.day))"
  }

  /// `每天 09:00` · `工作日 08:30` · `每周五 17:00` · `每周一、三 10:00` · `每隔 30 分钟` · `每隔 2 小时` · `11-12 09:00 一次`.
  public static func timing(_ timing: ScheduleTiming, lang: Lang, zone: TimeZone) -> String {
    switch timing {
    case .interval(let minutes):
      if minutes % 60 == 0 {
        let hours = minutes / 60
        return localized("每隔 \(hours) 小时", lang)
      }
      return localized("每隔 \(minutes) 分钟", lang)
    case .daily(let time):
      return keyed("schedule.daily", "每天 \(time)", lang)
    case .weekdays(let time):
      return localized("工作日 \(time)", lang)
    case .weekly(let days, let time):
      // Monday first.
      let names = days.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { weekday($0, full: false, lang) }
      let list = names.joined(separator: keyed("schedule.daySeparator", "、", lang))
      return localized("每周\(list) \(time)", lang)
    case .once(let at):
      let when = "\(monthDay(at, zone: zone)) \(clock(at, zone: zone))"
      return localized("\(when) 一次", lang)
    }
  }

  /// `14:30` (today) · `明天 09:00` · `本周五 17:00` · `下周一 10:00` · `11-28 09:00`.
  public static func when(_ t: Double, now: Double, lang: Lang, zone: TimeZone) -> String {
    let c = LocalClock(zone: zone)
    let days = JSCheck.round((c.startOfDay(t) - c.startOfDay(now)) / LocalClock.dayMs)
    let time = clock(t, zone: zone)
    if days == 0 { return time }
    if days == 1 { return localized("明天 \(time)", lang) }
    func weekStart(_ x: Double) -> Double {
      guard let weekday = c.weekday(x) else { return .nan }
      return c.addDays(c.startOfDay(x), -((weekday + 6) % 7))
    }
    let weeks = JSCheck.round((weekStart(t) - weekStart(now)) / (7 * LocalClock.dayMs))
    let day = c.weekday(t).map { weekday($0, full: true, lang) } ?? ""
    if weeks == 0 && days > 0 { return localized("本周\(day) \(time)", lang) }
    if weeks == 1 { return localized("下周\(day) \(time)", lang) }
    return "\(monthDay(t, zone: zone)) \(time)"
  }

  /// A run as the list's second line and the history show it: `没有改动，已归档`, `跳过：前置检查没过`, `补跑 · 已发送`.
  public static func run(_ run: ScheduleRun, lang: Lang) -> String {
    let unknown = localized("未知原因", lang)
    let base =
      switch run.outcome {
      case .running: localized("运行中", lang)
      case .opened: run.reason ?? localized("已开出会话", lang)
      case .sent: localized("已发送", lang)
      case .archived: localized("没有改动，已归档", lang)
      case .skipped:
        localized("跳过：\(run.reason ?? unknown)", lang)
      case .failed:
        localized("失败：\(run.reason ?? unknown)", lang)
      }
    if run.manual { return localized("立即运行 · \(base)", lang) }
    return run.caughtUp ? localized("补跑 · \(base)", lang) : base
  }

  /// The session a run opens: `每日依赖检查 · 11-09 09:00`.
  public static func runSessionTitle(name: String, planned: Double, zone: TimeZone) -> String {
    "\(name) · \(monthDay(planned, zone: zone)) \(clock(planned, zone: zone))"
  }

  /// Its branch: the user's prefix, then the name's ASCII words (else `schedule`), then `MMDD-HHmm`.
  public static func runBranch(prefix: String, name: String, planned: Double, zone: TimeZone) -> String {
    // `toLowerCase()` maps a few non-ASCII letters into ASCII (`İ` → `i̇`, the Kelvin sign → `k`), as Swift's does.
    var words: [UInt16] = []
    for unit in name.lowercased().utf16 {
      if JSCheck.isLowerOrDigit(unit) {
        words.append(unit)
      } else if words.last != 0x2D {
        words.append(0x2D)
      }
    }
    // The runs are one `-` each by now: trim both ends, cut to 24, trim the end again.
    if words.first == 0x2D { words.removeFirst() }
    if words.last == 0x2D { words.removeLast() }
    var cut = Array(words.prefix(24))
    if cut.last == 0x2D { cut.removeLast() }
    let slug = cut.isEmpty ? "schedule" : JSText.string(cut)
    let f = LocalClock(zone: zone).fields(planned)
    let date = "\(pad(f.map { $0.month + 1 }))\(pad(f?.day))-\(pad(f?.hours))\(pad(f?.minutes))"
    return "\(prefix)\(slug)-\(date)"
  }

  /// A weekday's name, Sunday = 0: short for 每周一、三, full for 本周五 (the same in Chinese, not in English).
  static func weekday(_ day: Int, full: Bool, _ lang: Lang) -> String {
    switch (day, full) {
    case (0, false): keyed("schedule.weekday.0", "日", lang)
    case (1, false): keyed("schedule.weekday.1", "一", lang)
    case (2, false): keyed("schedule.weekday.2", "二", lang)
    case (3, false): keyed("schedule.weekday.3", "三", lang)
    case (4, false): keyed("schedule.weekday.4", "四", lang)
    case (5, false): keyed("schedule.weekday.5", "五", lang)
    case (6, false): keyed("schedule.weekday.6", "六", lang)
    case (0, true): keyed("schedule.weekdayFull.0", "日", lang)
    case (1, true): keyed("schedule.weekdayFull.1", "一", lang)
    case (2, true): keyed("schedule.weekdayFull.2", "二", lang)
    case (3, true): keyed("schedule.weekdayFull.3", "三", lang)
    case (4, true): keyed("schedule.weekdayFull.4", "四", lang)
    case (5, true): keyed("schedule.weekdayFull.5", "五", lang)
    case (6, true): keyed("schedule.weekdayFull.6", "六", lang)
    default: ""
    }
  }

  /// A catalog text under a key of its own, for a Chinese text that is already a key with another English text.
  static func keyed(_ key: StaticString, _ value: String.LocalizationValue, _ lang: Lang) -> String {
    String(
      localized: LocalizedStringResource(
        key, defaultValue: value, locale: lang.locale, bundle: .atURL(Bundle.module.bundleURL)))
  }
}

/// Why a run was skipped or failed, as main writes it into schedules.json (display text, never parsed back): the
/// reasons of src/main/schedules/scheduler.ts and index.ts.
public enum ScheduleReason: Hashable, Sendable {
  /// A send that waited in the window when it reloaded.
  case reopened
  /// A send still `running` after RUNNING_TIMEOUT_MS.
  case neverEnded
  /// The window did not answer a fire within FIRE_TIMEOUT_MS.
  case noAnswer
  /// A late time under 跳过.
  case missed
  /// The precheck threw; the message is cut with the text to 200 UTF-16 units.
  case precheckCouldNotRun(String)
  case precheckFailed
  /// The task's project is no longer in the workspace.
  case projectGone
  case precheckTimedOut

  public func text(_ lang: Lang) -> String {
    switch self {
    case .reopened: localized("窗口重新打开，没发出", lang)
    case .neverEnded: localized("这一轮一直没结束", lang)
    case .noAnswer: localized("窗口没有响应", lang)
    case .missed: localized("错过了", lang)
    case .precheckCouldNotRun(let why): localized("前置检查没能运行：\(why)", lang).jsSlice(0, 200)
    case .precheckFailed: localized("前置检查没过", lang)
    case .projectGone: localized("项目不在了", lang)
    case .precheckTimedOut: localized("前置检查 60 秒没跑完", lang)
    }
  }
}
