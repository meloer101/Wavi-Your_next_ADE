// 看板 · 任务's words (PRD F24, Figma E6 / E7): how a task's timing reads (`每个工作日 9:00`), when its next or past run is
// (`今天 9:00`, `明天 9:00`, `周五 17:00`), the runs of every task newest first, and the timing the sheet's fields make.
// The Mac sends times as ms and timings as data; the phone words them in its own language and time zone.
import Foundation

enum ScheduleWords {
  /// `09:00` → `9:00`.
  static func clock(_ time: String) -> String {
    time.hasPrefix("0") && time.count == 5 ? String(time.dropFirst()) : time
  }

  /// A weekday's short name, 0 = Sunday.
  static func weekday(_ day: Int) -> String {
    switch day {
    case 0: String(localized: "schedule.day.0", defaultValue: "日")
    case 1: String(localized: "schedule.day.1", defaultValue: "一")
    case 2: String(localized: "schedule.day.2", defaultValue: "二")
    case 3: String(localized: "schedule.day.3", defaultValue: "三")
    case 4: String(localized: "schedule.day.4", defaultValue: "四")
    case 5: String(localized: "schedule.day.5", defaultValue: "五")
    default: String(localized: "schedule.day.6", defaultValue: "六")
    }
  }

  /// Monday first, as a week reads.
  static let week = [1, 2, 3, 4, 5, 6, 0]

  /// `每天 9:00` · `每个工作日 9:00` · `每周一、三 10:00` · `每 30 分钟` · `每 2 小时` · `一次 · 明天 9:00`.
  static func timing(_ timing: ScheduleTiming, now: Double, calendar: Calendar = .current) -> String {
    let time = clock(timing.time ?? "")
    switch timing.kind {
    case "interval":
      let minutes = timing.minutes ?? 0
      return minutes % 60 == 0 ? String(localized: "每 \(minutes / 60) 小时") : String(localized: "每 \(minutes) 分钟")
    case "daily": return String(localized: "每天 \(time)")
    case "weekdays": return String(localized: "每个工作日 \(time)")
    case "weekly":
      let days = week.filter { (timing.days ?? []).contains($0) }.map(weekday)
      return String(localized: "每周\(days.joined(separator: String(localized: "schedule.daySeparator", defaultValue: "、"))) \(time)")
    case "once": return String(localized: "一次 · \(when(timing.at ?? 0, now: now, calendar: calendar))")
    default: return time
    }
  }

  /// `今天 9:00` · `明天 9:00` · `昨天 23:00` · `周五 17:00` within the coming week · else `12月24日 9:00`.
  static func when(_ ms: Double, now: Double, calendar: Calendar = .current) -> String {
    let date = Date(timeIntervalSince1970: ms / 1000)
    let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now / 1000))
    let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let time = "\(parts.hour ?? 0):" + String(format: "%02d", parts.minute ?? 0)
    switch days {
    case 0: return String(localized: "今天 \(time)")
    case 1: return String(localized: "明天 \(time)")
    case -1: return String(localized: "昨天 \(time)")
    case 2...6: return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    default: return "\(date.formatted(.dateTime.month(.abbreviated).day())) \(time)"
    }
  }

  /// 最近运行: every task's runs, newest first.
  static func recentRuns(_ schedules: [RemoteSchedule], limit: Int = 10) -> [(schedule: RemoteSchedule, run: RemoteScheduleRun)] {
    schedules.flatMap { s in s.runs.map { (schedule: s, run: $0) } }.sorted { $0.run.at > $1.run.at }.prefix(limit).map { $0 }
  }
}

/// 重复 in the sheet.
enum ScheduleRepeat: String, CaseIterable, Hashable {
  case daily, weekdays, weekly, interval, once
}

/// The sheet's 什么时候 fields as a timing; nil while they make none (no weekday picked).
struct ScheduleWhen: Hashable {
  var repeats: ScheduleRepeat = .weekdays
  /// Hour and minute for daily / weekdays / weekly; day and time for once.
  var date: Date
  var days: Set<Int>
  var minutes = 60

  /// 每 … of the interval picker; a task's own value is kept when it is none of them.
  static let intervals = [10, 15, 30, 60, 120, 180, 360, 720, 1440]

  init(_ timing: ScheduleTiming?, now: Date = Date(), calendar: Calendar = .current) {
    let nine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now) ?? now
    date = nine
    days = [calendar.component(.weekday, from: now) - 1]
    guard let timing else { return }
    repeats = ScheduleRepeat(rawValue: timing.kind) ?? .weekdays
    if let time = timing.time {
      let hm = time.split(separator: ":").compactMap { Int($0) }
      date = calendar.date(bySettingHour: hm.first ?? 9, minute: hm.count > 1 ? hm[1] : 0, second: 0, of: now) ?? nine
    }
    if let list = timing.days, !list.isEmpty { days = Set(list) }
    if let m = timing.minutes { minutes = m }
    if let at = timing.at { date = Date(timeIntervalSince1970: at / 1000) }
  }

  func timing(calendar: Calendar = .current) -> ScheduleTiming? {
    let hm = calendar.dateComponents([.hour, .minute], from: date)
    let time = String(format: "%02d:%02d", hm.hour ?? 0, hm.minute ?? 0)
    switch repeats {
    case .daily: return ScheduleTiming(kind: "daily", time: time)
    case .weekdays: return ScheduleTiming(kind: "weekdays", time: time)
    case .weekly: return days.isEmpty ? nil : ScheduleTiming(kind: "weekly", days: days.sorted(), time: time)
    case .interval: return ScheduleTiming(kind: "interval", minutes: minutes)
    case .once:
      // On the minute, as the Mac's sheet sets it.
      let start = calendar.dateInterval(of: .minute, for: date)?.start ?? date
      return ScheduleTiming(kind: "once", at: (start.timeIntervalSince1970 * 1000).rounded())
    }
  }
}
