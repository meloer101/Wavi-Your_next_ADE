// 定时任务's time math (PRD F24), the port of src/shared/schedule.ts's ── time ── part: when a task is due next and
// last, what is due now, when the app must be up. Local time as JavaScript's Date computes it in a given zone
// (LocalClock), so daylight saving moves with the clock exactly as in the TS app. Replayed against
// Vectors/schedule.json in Asia/Shanghai and America/New_York.
import Foundation

/// What is due now (`Due`).
public enum ScheduleDue: Hashable, Sendable {
  /// Run it; `caughtUp` when it is late (the Mac slept, Wavi was not running).
  case run(planned: Double, caughtUp: Bool)
  /// Its time passed while nothing could run it and the task says 跳过: record it, do not run.
  case missed(planned: Double)

  public var planned: Double {
    switch self {
    case .run(let planned, _), .missed(let planned): planned
    }
  }
}

/// JavaScript's local-time Date operations in `zone`: `new Date(y, m, d, h, min)` (month overflow, years 0…99 as
/// 1900…1999, a time skipped by a switch read with the offset before it, a repeated one as its first pass) and the
/// `get…()` fields. NaN stands for an Invalid Date, as in JavaScript, and runs through every operation.
struct LocalClock {
  let zone: TimeZone

  static let dayMs: Double = 86_400_000
  /// `TimeClip`: a Date holds at most ±8.64e15 ms.
  static let limit: Double = 8.64e15

  struct Fields {
    /// Month 0…11, as `getMonth()`.
    let year, month, day, hours, minutes, weekday: Int
  }

  private func offset(_ t: Double) -> Double {
    Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: t / 1000))) * 1000
  }

  /// `new Date(t)`'s local fields; nil for an Invalid Date.
  func fields(_ t: Double) -> Fields? {
    guard t.isFinite, abs(t) <= Self.limit else { return nil }
    // TimeClip drops the fraction.
    let t = t.rounded(.towardZero)
    let local = t + offset(t)
    let days = (local / Self.dayMs).rounded(.down)
    let ms = local - days * Self.dayMs
    let (year, month, day) = Self.civil(Int(days))
    let weekday = ((Int(days) + 4) % 7 + 7) % 7
    return Fields(
      year: year, month: month - 1, day: day, hours: Int(ms / 3_600_000),
      minutes: Int(ms.truncatingRemainder(dividingBy: 3_600_000) / 60_000), weekday: weekday)
  }

  /// `new Date(year, month, day, hours, minutes).getTime()`; NaN outside the Date range.
  func time(_ year: Int, _ month: Int, _ day: Int, _ hours: Int = 0, _ minutes: Int = 0) -> Double {
    let fullYear = (0...99).contains(year) ? 1900 + year : year
    let monthYear = fullYear + Int((Double(month) / 12).rounded(.down))
    let monthIndex = ((month % 12) + 12) % 12
    let days = JSDate.daysFromCivil(monthYear, monthIndex + 1, 1) + day - 1
    let local = Double(days) * Self.dayMs + Double(hours) * 3_600_000 + Double(minutes) * 60_000
    guard abs(local) <= Self.limit + Self.dayMs else { return .nan }
    let utc = utc(fromLocal: local)
    return abs(utc) <= Self.limit ? utc : .nan
  }

  /// The instant a local time names: the first of two when a switch repeats it; inside a skipped hour, the offset from
  /// before the switch (ECMAScript's `UTC(t)`).
  private func utc(fromLocal local: Double) -> Double {
    let before = offset(local - Self.dayMs)
    let after = offset(local + Self.dayMs)
    let fits = [before, after].map { local - $0 }.filter { offset($0) == local - $0 }
    return fits.min() ?? local - before
  }

  /// `new Date(t).getDay()`, nil for an Invalid Date.
  func weekday(_ t: Double) -> Int? { fields(t)?.weekday }

  /// Local midnight of `t`'s day.
  func startOfDay(_ t: Double) -> Double {
    guard let f = fields(t) else { return .nan }
    return time(f.year, f.month, f.day)
  }

  /// `new Date(d.getFullYear(), d.getMonth(), d.getDate() + n)`.
  func addDays(_ t: Double, _ n: Int) -> Double {
    guard let f = fields(t) else { return .nan }
    return time(f.year, f.month, f.day + n)
  }

  /// `t`'s day at the clock time `HH:mm`.
  func atClock(_ t: Double, _ clock: String) -> Double {
    guard let f = fields(t) else { return .nan }
    let u = Array(clock.utf16)
    let valid = Schedule.isClockTime(clock)
    let hours = valid ? Int(u[0] - 0x30) * 10 + Int(u[1] - 0x30) : 0
    let minutes = valid ? Int(u[3] - 0x30) * 10 + Int(u[4] - 0x30) : 0
    return time(f.year, f.month, f.day, hours, minutes)
  }

  /// Year, month 1…12 and day of days since 1970-01-01 (Howard Hinnant's algorithm, the inverse of daysFromCivil).
  static func civil(_ days: Int) -> (Int, Int, Int) {
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let day = doy - (153 * mp + 2) / 5 + 1
    let month = mp < 10 ? mp + 3 : mp - 9
    return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
  }
}

public enum ScheduleTime {
  static let minute: Double = 60_000

  /// End of the `until` day (local), or +∞.
  static func untilEnd(_ until: String?, _ clock: LocalClock) -> Double {
    guard let until, Schedule.isDay(until) else { return .infinity }
    let u = Array(until.utf16)
    func number(_ range: Range<Int>) -> Int { u[range].reduce(0) { $0 * 10 + Int($1 - 0x30) } }
    return clock.time(number(0..<4), number(5..<7) - 1, number(8..<10) + 1) - 1
  }

  static func days(_ timing: ScheduleTiming) -> [Int] {
    switch timing {
    case .daily: [0, 1, 2, 3, 4, 5, 6]
    case .weekdays: [1, 2, 3, 4, 5]
    case .weekly(let days, _): days
    case .interval, .once: []
    }
  }

  static func clockTime(_ timing: ScheduleTiming) -> String {
    switch timing {
    case .daily(let time), .weekdays(let time), .weekly(_, let time): time
    case .interval, .once: ""
    }
  }

  /// The first time the task is due strictly after `after`, or nil when it never is again.
  public static func nextOccurrence(
    _ timing: ScheduleTiming, anchor: Double, after: Double, until: String? = nil, zone: TimeZone
  ) -> Double? {
    let clock = LocalClock(zone: zone)
    let end = untilEnd(until, clock)
    var next: Double?
    switch timing {
    case .once(let at): next = at > after ? at : nil
    case .interval(let minutes):
      let step = Double(minutes) * minute
      next = after < anchor ? anchor : anchor + (((after - anchor) / step).rounded(.down) + 1) * step
    default:
      let days = days(timing)
      for i in 0..<8 where next == nil {
        let day = clock.addDays(clock.startOfDay(after), i)
        guard let weekday = clock.weekday(day), days.contains(weekday) else { continue }
        let t = clock.atClock(day, clockTime(timing))
        if t > after { next = t }
      }
    }
    guard let next, next <= end else { return nil }
    return next
  }

  /// The latest time the task was due at or before `at`, or nil when it never was.
  public static func lastOccurrence(
    _ timing: ScheduleTiming, anchor: Double, at: Double, until: String? = nil, zone: TimeZone
  ) -> Double? {
    let clock = LocalClock(zone: zone)
    let capped = Swift.min(at, untilEnd(until, clock))
    switch timing {
    case .once(let at): return at <= capped ? at : nil
    case .interval(let minutes):
      if capped < anchor { return nil }
      let step = Double(minutes) * minute
      return anchor + ((capped - anchor) / step).rounded(.down) * step
    default:
      let days = days(timing)
      for i in 0..<8 {
        let day = clock.addDays(clock.startOfDay(capped), -i)
        guard let weekday = clock.weekday(day), days.contains(weekday) else { continue }
        let t = clock.atClock(day, clockTime(timing))
        if t <= capped { return t }
      }
      return nil
    }
  }

  public static func expired(_ schedule: Schedule, now: Double) -> Bool {
    schedule.expiresAt.map { $0 <= now } ?? false
  }

  /// When the task runs next, as the list shows it; nil when it is off or done.
  public static func nextRun(_ schedule: Schedule, now: Double, zone: TimeZone) -> Double? {
    guard schedule.enabled, !expired(schedule, now: now) else { return nil }
    return nextOccurrence(
      schedule.timing, anchor: schedule.anchor, after: Swift.max(now, schedule.handledThrough),
      until: schedule.until, zone: zone)
  }

  /// What is due now. Only the latest time not yet handled counts: earlier ones that were missed are dropped, never run
  /// in a row (Codex #24327). A late one runs only under 补跑一次.
  public static func dueNow(_ schedule: Schedule, now: Double, zone: TimeZone) -> ScheduleDue? {
    guard schedule.enabled, !expired(schedule, now: now),
      let planned = lastOccurrence(
        schedule.timing, anchor: schedule.anchor, at: now, until: schedule.until, zone: zone),
      planned > schedule.handledThrough, planned >= schedule.createdAt
    else { return nil }
    let late = now - planned > ScheduleLimits.onTime
    if late && schedule.missed == .skip { return .missed(planned: planned) }
    return .run(planned: planned, caughtUp: late)
  }

  /// The earliest moment any of these tasks needs a look (due or expiring): the pty daemon wakes the app then.
  public static func nextWake(_ schedules: [Schedule], now: Double, zone: TimeZone) -> Double? {
    var wake: Double?
    for s in schedules {
      let expiry = s.enabled ? s.expiresAt.flatMap { $0 > now ? $0 : nil } : nil
      for t in [nextRun(s, now: now, zone: zone), expiry] {
        if let t, wake.map({ t < $0 }) ?? true { wake = t }
      }
    }
    return wake
  }
}
