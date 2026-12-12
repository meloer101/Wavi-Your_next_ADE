// Replays Vectors/schedule-requests.json, written by src/renderer/schedules/agent-requests.vectors.test.ts from
// agent-requests.ts (`wavi schedule` / `schedules` / `unschedule`, PRD F24): ScheduleRequests.swift. The TS ran in
// Asia/Shanghai; the fake window's schedules.create refused a draft named REFUSE and numbered the rest sch1, sch2, ….
import Foundation
import Testing

@testable import WaviKit

private let file = OrderedVectors.load("schedule-requests")
private let zone = TimeZone(identifier: "Asia/Shanghai")!
private let now = file.object?["now"]?.number ?? 0

private func section(_ name: String) -> [OrderedJSON] { file.object?[name]?.array ?? [] }
private let langs: [(String, Lang)] = [("zh", .zh), ("en", .en)]

private func when(_ w: OrderedJSON?) -> WaviWhen {
  let o = w?.object
  if let every = o?["every"]?.number { return .every(minutes: Int(every)) }
  if let daily = o?["daily"]?.string { return .daily(daily) }
  if let weekdays = o?["weekdays"]?.string { return .weekdays(weekdays) }
  return .at(o?["at"]?.string ?? "")
}

@Suite struct ScheduleRequestsTests {
  @Test func requests() {
    for c in section("requests") {
      let o = c.object!
      let command = o["command"]!.object!
      let root = o["root"]?.string ?? ""
      let repo: ScheduleRequests.RepoInfo =
        root == "/repo"
        ? .init(repo: true, defaultBranch: "main")
        : root == "/nobranch" ? .init(repo: true, defaultBranch: nil) : .init(repo: false, defaultBranch: nil)
      for (key, lang) in langs {
        let expected = o[key]!.object!
        let planned = ScheduleRequests.plan(
          callId: "call-\(key)", sessionId: "s-lead", sessionTitle: "规划登录改版", projectId: "p1",
          text: command["text"]?.string ?? "", when: when(command["when"]), title: command["title"]?.string,
          agent: command["agent"]?.string.flatMap(CliAgent.init(rawValue:)), agentsAllowed: o["allowed"]?.bool == true,
          repo: repo, now: now, zone: zone, lang: lang)
        let name = "\(o["name"]?.string ?? "") \(key)"
        let pending = expected["pending"]?.array ?? []
        let notified = expected["notified"]?.array ?? []
        switch planned {
        case .refused(let result):
          #expect(result.json.stringify() == OrderedJSON.text(expected["result"]), "\(name)")
          #expect(pending.isEmpty, "\(name)")
        case .waits(let request, let reply, let notice):
          #expect(reply.json.stringify() == OrderedJSON.text(expected["result"]), "\(name)")
          #expect(request.draft.json.stringify() == OrderedJSON.text(pending.first?.object?["draft"]), "\(name)")
          #expect(request.expiresAt == pending.first?.object?["expiresAt"]?.number, "\(name)")
          // The TS notifies only when the window is not focused.
          if o["focused"]?.bool != true {
            #expect(notice.title == notified.first?.object?["title"]?.string, "\(name)")
            #expect(notice.body == notified.first?.object?["body"]?.string, "\(name)")
          }
        }
      }
    }
  }

  @Test func lists() {
    for c in section("lists") {
      let o = c.object!
      let schedules = (o["schedules"]?.array ?? []).compactMap { Schedule.parse($0) }
      #expect(schedules.count == o["schedules"]?.array?.count)
      for (key, lang) in langs {
        let out = ScheduleRequests.list(schedules, sessionId: "s-lead", zone: zone, lang: lang)
        #expect(out.json.stringify() == OrderedJSON.text(o[key]), "\(o["name"]?.string ?? "") \(key)")
      }
    }
  }

  @Test func removes() {
    let mine = (section("lists").last?.object?["schedules"]?.array ?? []).compactMap { Schedule.parse($0) }
    for c in section("removes") {
      let o = c.object!
      let out: WaviResult =
        switch ScheduleRequests.removal(mine, id: o["id"]?.string ?? "", sessionId: "s-lead") {
        case .success(let task): ScheduleRequests.removed(task)
        case .failure(let refusal): refusal.result
        }
      #expect(out.json.stringify() == OrderedJSON.text(o["out"]), "\(o["id"]?.string ?? "")")
    }
  }

  @Test func decisions() {
    for c in section("decisions") {
      let o = c.object!
      let drafts = (o["drafts"]?.array ?? []).compactMap { ScheduleDraft.parse($0) }
      var made: [Schedule] = []
      var refused: [ScheduleRequests.NotKept] = []
      for draft in drafts {
        if draft.name == "REFUSE" {
          refused.append(.init(name: draft.name))
        } else {
          made.append(Schedule.create(draft, id: "sch\(made.count + 1)", now: now, createdBy: "s-lead"))
        }
      }
      let go = o["go"]?.bool == true
      for (key, lang) in langs {
        let expected = o[key]?.object?["delivered"]?.array?.first?.object
        let text = ScheduleRequests.decisionText(
          go: go, made: go ? made : [], refused: go ? refused : [], count: drafts.count, zone: zone, lang: lang)
        #expect(text == expected?["text"]?.string, "\(o["name"]?.string ?? "") \(key)")
        #expect(ScheduleRequests.taskWord(lang) == expected?["title"]?.string)
      }
    }
  }

  @Test func aRefusalWithAReasonSaysIt() {
    let text = ScheduleRequests.decisionText(
      go: true, made: [], refused: [.init(name: "A"), .init(name: "B", reason: "disk full")], count: 2, zone: zone,
      lang: .en)
    #expect(
      text
        == "[Wavi] Wavi could not keep \"A\" (Settings · Automation · Let agents create scheduled tasks may be off). Wavi could not keep \"B\": disk full. End your turn: Wavi sends the message at each time."
    )
  }

  @Test func onceAtRollsOverAndRefusesThePast() {
    // 10:00 in Shanghai: 08:00 is tomorrow's, 14:30 today's, a dated moment at or before now none.
    #expect(ScheduleRequests.onceAt("08:00", now: now, zone: zone) == now + 22 * 3_600_000)
    #expect(ScheduleRequests.onceAt("14:30", now: now, zone: zone) == now + 4.5 * 3_600_000)
    #expect(ScheduleRequests.onceAt("2026-11-09T10:00", now: now, zone: zone) == nil)
  }
}
