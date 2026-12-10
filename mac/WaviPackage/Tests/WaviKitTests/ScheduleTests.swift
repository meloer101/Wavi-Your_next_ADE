// Replays Vectors/schedule.json (src/shared/schedule.vectors.test.ts): the TS results of schedule.ts in the zone each
// case names. Schedules are compared as the text `JSON.stringify` writes, property order included.
import Foundation
import Testing

@testable import WaviKit

private struct ScheduleVectors: Decodable, Sendable {
  struct Occurrence: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let zone: String
    let timing: JSONValue
    let anchor: Double
    let t: Double
    let until: String?
    let next: Double?
    let last: Double?
    var testDescription: String { "\(zone): \(name)" }
  }
  struct Due: Decodable, Sendable, CustomTestStringConvertible {
    struct Out: Decodable, Sendable {
      let type: String
      let planned: Double
      let caughtUp: Bool?
    }
    let name: String
    let zone: String
    let schedule: String
    let now: Double
    let due: Out?
    let nextRun: Double?
    let expired: Bool
    var testDescription: String { "\(zone): \(name)" }
  }
  struct Wake: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let zone: String
    let schedules: String
    let now: Double
    let wake: Double?
    var testDescription: String { "\(zone): \(name)" }
  }
  struct Record: Decodable, Sendable, CustomTestStringConvertible {
    struct Create: Decodable, Sendable {
      let draft: JSONValue
      let id: String
      let now: Double
      let createdBy: String?
    }
    struct Start: Decodable, Sendable {
      let create: Create?
      let parse: JSONValue?
    }
    struct Step: Decodable, Sendable {
      let op: String
      let run: JSONValue?
      let enabled: Bool?
      let now: Double?
      let draft: JSONValue?
      let out: String
    }
    let name: String
    let start: Start
    let first: String
    let steps: [Step]
    var testDescription: String { name }
  }
  struct TimingLabel: Decodable, Sendable {
    let zone: String
    let timing: JSONValue
    let zh: String
    let en: String
  }
  struct WhenLabel: Decodable, Sendable {
    let zone: String
    let t: Double
    let now: Double
    let zh: String
    let en: String
  }
  struct RunLabel: Decodable, Sendable {
    let run: JSONValue
    let zh: String
    let en: String
  }
  struct Title: Decodable, Sendable {
    let zone: String
    let name: String
    let planned: Double
    let prefix: String
    let title: String
    let branch: String
  }
  struct Clock: Decodable, Sendable {
    let zone: String
    let t: Double
    let clock: String
    let monthDay: String
  }
  struct Parse: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let kind: String
    let input: String
    let out: String?
    var testDescription: String { "\(kind): \(name)" }
  }
  struct Ids: Decodable, Sendable {
    let value: JSONValue
    let id: Bool
    let clock: Bool
  }
  struct File: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let input: String
    let out: String
    var testDescription: String { name }
  }
  let occurrences: [Occurrence]
  let due: [Due]
  let nextWake: [Wake]
  let records: [Record]
  let timingLabel: [TimingLabel]
  let whenLabel: [WhenLabel]
  let runLabel: [RunLabel]
  let titles: [Title]
  let clocks: [Clock]
  let parse: [Parse]
  let ids: [Ids]
  let files: [File]
}

private let vectors = Vectors.load("schedule", as: ScheduleVectors.self)

private func zone(_ name: String) -> TimeZone {
  guard let zone = TimeZone(identifier: name) else { fatalError("no time zone \(name)") }
  return zone
}

/// A vector's JSON as the parsers take it (their output order does not depend on the input's).
private func ordered(_ value: JSONValue) -> OrderedJSON {
  switch value {
  case .null: .null
  case .bool(let b): .bool(b)
  case .number(let n): .number(n)
  case .string(let s): .string(s)
  case .array(let a): .array(a.map(ordered))
  case .object(let o): .object(JSONObject(o.sorted { $0.key < $1.key }.map { ($0.key, ordered($0.value)) }))
  }
}

private func timing(_ value: JSONValue) throws -> ScheduleTiming {
  try #require(ScheduleTiming.parse(ordered(value)))
}

private func schedule(_ text: String) throws -> Schedule {
  try #require(Schedule.parse(OrderedJSON.parse(text)))
}

@Test(arguments: vectors.occurrences)
private func occurrences(_ v: ScheduleVectors.Occurrence) throws {
  let timing = try timing(v.timing)
  let zone = zone(v.zone)
  #expect(ScheduleTime.nextOccurrence(timing, anchor: v.anchor, after: v.t, until: v.until, zone: zone) == v.next)
  #expect(ScheduleTime.lastOccurrence(timing, anchor: v.anchor, at: v.t, until: v.until, zone: zone) == v.last)
}

@Test(arguments: vectors.due)
private func due(_ v: ScheduleVectors.Due) throws {
  let s = try schedule(v.schedule)
  let zone = zone(v.zone)
  let expected: ScheduleDue? = v.due.map {
    $0.type == "run" ? .run(planned: $0.planned, caughtUp: $0.caughtUp ?? false) : .missed(planned: $0.planned)
  }
  #expect(ScheduleTime.dueNow(s, now: v.now, zone: zone) == expected)
  #expect(ScheduleTime.nextRun(s, now: v.now, zone: zone) == v.nextRun)
  #expect(ScheduleTime.expired(s, now: v.now) == v.expired)
}

@Test(arguments: vectors.nextWake)
private func nextWake(_ v: ScheduleVectors.Wake) throws {
  let list = try #require(OrderedJSON.parse(v.schedules)?.array).map { try #require(Schedule.parse($0)) }
  #expect(ScheduleTime.nextWake(list, now: v.now, zone: zone(v.zone)) == v.wake)
}

@Test(arguments: vectors.records)
private func records(_ v: ScheduleVectors.Record) throws {
  var s: Schedule
  if let create = v.start.create {
    let draft = try #require(ScheduleDraft.parse(ordered(create.draft)))
    s = Schedule.create(draft, id: create.id, now: create.now, createdBy: create.createdBy)
  } else {
    let raw = try #require(v.start.parse)
    s = try #require(Schedule.parse(ordered(raw)))
  }
  #expect(s.json.stringify() == v.first)
  for (i, step) in v.steps.enumerated() {
    switch step.op {
    case "record":
      let raw = try #require(step.run)
      s = s.recording(try #require(ScheduleRun.parse(ordered(raw))))
    case "enable":
      s = s.settingEnabled(try #require(step.enabled), now: try #require(step.now))
    case "update":
      let raw = try #require(step.draft)
      let draft = try #require(ScheduleDraft.parse(ordered(raw)))
      s = s.updating(draft, now: try #require(step.now))
    case "keep":
      s = s.kept()
    default:
      Issue.record("unknown op \(step.op)")
    }
    #expect(s.json.stringify() == step.out, "step \(i): \(step.op)")
  }
}

@Test func labels() throws {
  for v in vectors.timingLabel {
    let t = try timing(v.timing)
    #expect(ScheduleLabels.timing(t, lang: .zh, zone: zone(v.zone)) == v.zh)
    #expect(ScheduleLabels.timing(t, lang: .en, zone: zone(v.zone)) == v.en)
  }
  for v in vectors.whenLabel {
    #expect(ScheduleLabels.when(v.t, now: v.now, lang: .zh, zone: zone(v.zone)) == v.zh, "\(v.zone) \(v.t) \(v.now)")
    #expect(ScheduleLabels.when(v.t, now: v.now, lang: .en, zone: zone(v.zone)) == v.en, "\(v.zone) \(v.t) \(v.now)")
  }
  for v in vectors.runLabel {
    let run = try #require(ScheduleRun.parse(ordered(v.run)))
    #expect(ScheduleLabels.run(run, lang: .zh) == v.zh)
    #expect(ScheduleLabels.run(run, lang: .en) == v.en)
  }
  for v in vectors.titles {
    let zone = zone(v.zone)
    #expect(ScheduleLabels.runSessionTitle(name: v.name, planned: v.planned, zone: zone) == v.title)
    #expect(ScheduleLabels.runBranch(prefix: v.prefix, name: v.name, planned: v.planned, zone: zone) == v.branch)
  }
  for v in vectors.clocks {
    #expect(ScheduleLabels.clock(v.t, zone: zone(v.zone)) == v.clock, "\(v.zone) \(v.t)")
    #expect(ScheduleLabels.monthDay(v.t, zone: zone(v.zone)) == v.monthDay, "\(v.zone) \(v.t)")
  }
}

@Test(arguments: vectors.parse)
private func parse(_ v: ScheduleVectors.Parse) throws {
  let raw = try #require(OrderedJSON.parse(JSONValue.expand(v.input)))
  let out: OrderedJSON? =
    switch v.kind {
    case "timing": ScheduleTiming.parse(raw)?.json
    case "action": ScheduleAction.parse(raw)?.json
    case "draft": ScheduleDraft.parse(raw)?.json
    case "run": ScheduleRun.parse(raw)?.json
    case "schedule": Schedule.parse(raw)?.json
    case "schedules": .array(Schedule.parseList(raw).map(\.json))
    default: nil
    }
  #expect(out?.stringify() == v.out.map(JSONValue.expand))
}

@Test func ids() {
  for v in vectors.ids {
    #expect((v.value.string.map(Schedule.isId) ?? false) == v.id, "\(v.value)")
    #expect((v.value.string.map(Schedule.isClockTime) ?? false) == v.clock, "\(v.value)")
  }
}

@Test(arguments: vectors.files)
private func files(_ v: ScheduleVectors.File) {
  #expect(Schedule.fileText(Schedule.parseList(OrderedJSON.parse(v.input))) == v.out)
}

@Test func reasons() {
  #expect(ScheduleReason.noAnswer.text(.zh) == "窗口没有响应")
  #expect(ScheduleReason.noAnswer.text(.en) == "The window didn't respond")
  #expect(ScheduleReason.precheckTimedOut.text(.en) == "The pre-check didn't finish in 60 seconds")
  // The text and the message together are cut to 200 UTF-16 units, as the TS `.slice(0, 200)`.
  let long = ScheduleReason.precheckCouldNotRun(String(repeating: "x", count: 300)).text(.zh)
  #expect(long.utf16.count == 200)
  #expect(long.hasPrefix("前置检查没能运行：xx"))
  #expect(ScheduleReason.precheckCouldNotRun("spawn ENOENT").text(.en) == "The pre-check couldn't run: spawn ENOENT")
}
