// JavaScript's local-time `Date` arithmetic (`new Date(y, m, d)`, `setHours`, `getHours`, `getDay`) in an explicit time
// zone, so a port of TS code that works in the machine's zone replays vectors written in a pinned one. Follows the
// ECMAScript rules for local times a zone change makes ambiguous (the earlier instant) or skips (read with the offset
// before the change). Epoch milliseconds are JavaScript numbers.
import Foundation

struct JSLocalDate: Sendable {
  static let dayMs = 86_400_000.0

  let zone: TimeZone

  init(_ zone: TimeZone) { self.zone = zone }

  struct Parts: Equatable {
    var year: Int
    /// 0–11, as `getMonth()`.
    var month: Int
    var day: Int
    var hours: Int
    var minutes: Int
    var seconds: Int
    var ms: Double
    /// 0 Sunday … 6 Saturday, as `getDay()`.
    var weekday: Int
  }

  /// The zone's offset from UTC at an instant, in ms.
  func offset(at t: Double) -> Double {
    Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: (t / 1000).rounded(.down)))) * 1000
  }

  func parts(_ t: Double) -> Parts {
    let local = t + offset(at: t)
    let days = (local / Self.dayMs).rounded(.down)
    var rest = local - days * Self.dayMs
    let (year, month, day) = Self.civil(fromDays: Int(days))
    let hours = Int((rest / 3_600_000).rounded(.down))
    rest -= Double(hours) * 3_600_000
    let minutes = Int((rest / 60_000).rounded(.down))
    rest -= Double(minutes) * 60_000
    let seconds = Int((rest / 1000).rounded(.down))
    rest -= Double(seconds) * 1000
    let weekday = ((Int(days) % 7) + 11) % 7
    return Parts(
      year: year, month: month - 1, day: day, hours: hours, minutes: minutes, seconds: seconds, ms: rest,
      weekday: weekday)
  }

  /// `new Date(year, month, day, h, mi, s, ms).getTime()`: month is 0-based and any field may run over.
  func make(
    _ year: Int, _ month: Int, _ day: Int, _ hours: Int = 0, _ minutes: Int = 0, _ seconds: Int = 0,
    _ ms: Double = 0
  ) -> Double {
    let y = year + Int((Double(month) / 12).rounded(.down))
    let m = ((month % 12) + 12) % 12
    let days = JSDate.daysFromCivil(y, m + 1, 1) + day - 1
    let local =
      Double(days) * Self.dayMs + Double(((hours * 60) + minutes) * 60 + seconds) * 1000 + ms
    return utc(local)
  }

  /// ECMAScript `UTC(t)`: the earliest instant that shows this local time, or, in a skipped stretch, the local time
  /// read with the offset in force before the skip.
  func utc(_ local: Double) -> Double {
    let before = offset(at: local - Self.dayMs)
    let offsets = [before, offset(at: local), offset(at: local + Self.dayMs)]
    let instants = offsets.map { local - $0 }.filter { offset(at: $0) == local - $0 }
    return instants.min() ?? local - before
  }

  func startOfDay(_ t: Double) -> Double {
    let p = parts(t)
    return make(p.year, p.month, p.day)
  }

  /// `d.setDate(d.getDate() + n)`.
  func addDays(_ t: Double, _ n: Int) -> Double {
    let p = parts(t)
    return make(p.year, p.month, p.day + n, p.hours, p.minutes, p.seconds, p.ms)
  }

  /// `new Date(year, month + offset, 1)` of the month `t` falls in.
  func monthStart(_ t: Double, _ offset: Int = 0) -> Double {
    let p = parts(t)
    return make(p.year, p.month + offset, 1)
  }

  /// `d.setMinutes(0, 0, 0)`.
  func hourStart(_ t: Double) -> Double {
    let p = parts(t)
    return make(p.year, p.month, p.day, p.hours)
  }

  /// Year, month (1–12) and day of a day count since 1970-01-01 (Howard Hinnant's algorithm).
  static func civil(fromDays days: Int) -> (Int, Int, Int) {
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let day = doy - (153 * mp + 2) / 5 + 1
    let month = mp < 10 ? mp + 3 : mp - 9
    return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
  }
}
