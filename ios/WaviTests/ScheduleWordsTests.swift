// 看板 · 任务's words and the sheet's timing (ios/Wavi/Model/Schedules.swift), in the simulator's Chinese.
import Foundation
import Testing
@testable import Wavi

@Suite struct ScheduleWordsTests {
  private var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
  }

  /// 2026-12-18 10:00 in Shanghai, a Friday.
  private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))! }

  @Test func weeklyDaysReadMondayFirstAndTimesLoseTheirLeadingZero() {
    #expect(ScheduleWords.clock("09:00") == "9:00" && ScheduleWords.clock("23:05") == "23:05")
    let days = ScheduleWords.week.filter { [0, 3, 1].contains($0) }
    #expect(days == [1, 3, 0])
  }

  @Test func whenSaysTodayTomorrowAndYesterday() {
    let ms = { (hours: Double) in (now.timeIntervalSince1970 + hours * 3600) * 1000 }
    let at = now.timeIntervalSince1970 * 1000
    #expect(ScheduleWords.when(ms(1), now: at, calendar: calendar).hasSuffix("11:00"))
    #expect(ScheduleWords.when(ms(1), now: at, calendar: calendar) != ScheduleWords.when(ms(24), now: at, calendar: calendar))
    #expect(ScheduleWords.when(ms(-11), now: at, calendar: calendar).hasSuffix("23:00"))
  }

  @Test func theSheetsFieldsGiveTheTimingBack() {
    for timing in [
      ScheduleTiming(kind: "daily", time: "07:30"), ScheduleTiming(kind: "weekdays", time: "09:00"),
      ScheduleTiming(kind: "weekly", days: [1, 5], time: "17:00"), ScheduleTiming(kind: "interval", minutes: 45),
    ] {
      #expect(ScheduleWhen(timing, now: now, calendar: calendar).timing(calendar: calendar) == timing)
    }
    var when = ScheduleWhen(ScheduleTiming(kind: "weekly", days: [2], time: "08:00"), now: now, calendar: calendar)
    when.days = []
    #expect(when.timing(calendar: calendar) == nil)
    let once = ScheduleTiming(kind: "once", at: (now.timeIntervalSince1970 + 3600) * 1000)
    #expect(ScheduleWhen(once, now: now, calendar: calendar).timing(calendar: calendar) == once)
  }

  @Test func recentRunsAreEveryTasksNewestFirst() {
    let run = { (at: Double) in RemoteScheduleRun(planned: at, at: at, outcome: "opened", text: "") }
    let task = { (id: String, runs: [RemoteScheduleRun]) in
      RemoteSchedule(id: id, name: id, enabled: true, action: ScheduleAction(kind: "send", sessionId: "s"), prompt: "p",
        timing: ScheduleTiming(kind: "daily", time: "09:00"), missed: "skip", runs: runs)
    }
    let recent = ScheduleWords.recentRuns([task("a", [run(3), run(1)]), task("b", [run(2)])], limit: 2)
    #expect(recent.map(\.schedule.id) == ["a", "b"] && recent.map(\.run.at) == [3, 2])
  }
}
