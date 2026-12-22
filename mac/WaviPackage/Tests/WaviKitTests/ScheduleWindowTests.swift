// ScheduleWindow against src/renderer/schedules/model.test.ts and issue-watch/model.test.ts's cases.
import Foundation
import Testing

@testable import WaviKit

@Suite struct ScheduleWindowTests {
  let utc = TimeZone(identifier: "UTC")!

  @Test func quotaBlocksOnlyAnAccountWideWindowThatHasNotReset() {
    let now = 1_000_000.0
    func usage(_ windows: [UsageWindow]) -> VendorUsage { VendorUsage(vendor: .codex, windows: windows, at: now) }
    #expect(ScheduleWindow.quotaBlock(label: "Codex", usage: nil, now: now, zone: utc, lang: .zh) == nil)
    // A scoped window (Opus) and one below 100 % do not block; one that has reset does not either.
    let scoped = usage([UsageWindow(minutes: 10080, scope: "Opus", percent: 100, resetsAt: now + 1)])
    #expect(ScheduleWindow.quotaBlock(label: "Codex", usage: scoped, now: now, zone: utc, lang: .zh) == nil)
    let reset = usage([UsageWindow(minutes: 300, percent: 100, resetsAt: now - 1)])
    #expect(ScheduleWindow.quotaBlock(label: "Codex", usage: reset, now: now, zone: utc, lang: .zh) == nil)
    let at = 11 * 3_600_000.0 + 20 * 60_000
    let full = usage([UsageWindow(minutes: 300, percent: 100, resetsAt: at)])
    #expect(
      ScheduleWindow.quotaBlock(label: "Codex", usage: full, now: now, zone: utc, lang: .zh) == "Codex 额度用完，11:20 恢复")
    #expect(
      ScheduleWindow.quotaBlock(label: "Codex", usage: full, now: now, zone: utc, lang: .en)
        == "Codex out of usage, resets 11:20")
    let open = usage([UsageWindow(minutes: 300, percent: 100)])
    #expect(ScheduleWindow.quotaBlock(label: "Codex", usage: open, now: now, zone: utc, lang: .zh) == "Codex 额度用完")
  }

  @Test func aPreviousRunStillWorkingOrWaitingBlocks() {
    #expect(ScheduleWindow.previousRunActive([.idle, .running]))
    #expect(ScheduleWindow.previousRunActive([.needsYou]))
    #expect(!ScheduleWindow.previousRunActive([.idle, .doneUnread, .exited, nil]))
  }

  @Test func sendStepFollowsTheSession() {
    func target(_ kind: AgentKind, gui: Bool = false, _ status: SessionStatus?, exited: Bool = false)
      -> ScheduleWindow.Target
    {
      ScheduleWindow.Target(kind: kind, gui: gui, status: status, exited: exited)
    }
    #expect(ScheduleWindow.sendStep(nil, closed: false, lang: .zh) == .fail("会话已关闭或归档"))
    #expect(ScheduleWindow.sendStep(target(.agent(.claude), .idle), closed: true, lang: .zh) == .fail("会话已关闭或归档"))
    #expect(ScheduleWindow.sendStep(target(.shell, .idle), closed: false, lang: .zh) == .fail("看不出空闲"))
    // A CLI whose status comes from its title cannot tell; its GUI session can.
    let titled = try! #require(CliAgent.allCases.first { $0.spec.status == .title })
    #expect(ScheduleWindow.sendStep(target(.agent(titled), .idle), closed: false, lang: .zh) == .fail("看不出空闲"))
    #expect(ScheduleWindow.sendStep(target(.agent(titled), gui: true, .idle), closed: false, lang: .zh) == .send)
    #expect(
      ScheduleWindow.sendStep(target(.agent(.claude), .idle, exited: true), closed: false, lang: .zh)
        == .fail("agent 已经退出"))
    #expect(
      ScheduleWindow.sendStep(target(.agent(.claude), .needsYou), closed: false, lang: .en)
        == .skip("The session needs you"))
    #expect(ScheduleWindow.sendStep(target(.agent(.claude), .running), closed: false, lang: .zh) == .wait)
    #expect(ScheduleWindow.sendStep(target(.agent(.codex), .doneUnread), closed: false, lang: .zh) == .send)
  }

  @Test func unchangedAndFreeBranch() {
    #expect(ScheduleWindow.unchanged(dirtyCount: 0, ahead: 0))
    #expect(!ScheduleWindow.unchanged(dirtyCount: 1, ahead: 0))
    #expect(!ScheduleWindow.unchanged(dirtyCount: 0, ahead: nil))
    #expect(ScheduleWindow.freeBranch("a/b", taken: []) == "a/b")
    #expect(ScheduleWindow.freeBranch("a/b", taken: ["a/b", "a/b-2"]) == "a/b-3")
  }

  @Test func reasonsInBothLanguages() {
    #expect(ScheduleWindow.text(.opened("每日 · 12-10 09:00"), lang: .zh) == "开了「每日 · 12-10 09:00」")
    #expect(ScheduleWindow.text(.notInstalled("Codex"), lang: .en) == "Codex isn’t installed")
    #expect(ScheduleWindow.text(.previousActive, lang: .en) == "The session from the last run isn’t done yet")
  }

  @Test func reconcileStepOfAClaimedIssue() {
    var record = IssueRecord(
      key: "k", projectId: "p", repo: "github.com/o/r", number: 3, title: "t", url: "", author: "a", createdAt: 1,
      claimedAt: 100, state: .working, rounds: 0)
    func step(_ status: SessionStatus?, finished: Double?, has: Bool = true, archived: Bool = false)
      -> IssueReconcileStep
    {
      IssueWatch.reconcileStep(record, hasSession: has, status: status, finishedAt: finished, archived: archived)
    }
    #expect(step(.idle, finished: 200, has: false) == .drop)
    #expect(step(.idle, finished: 200, archived: true) == .drop)
    #expect(step(.running, finished: 200) == .wait)
    #expect(step(.idle, finished: 50) == .wait)
    #expect(step(.doneUnread, finished: 200) == .run)
    record.state = .accepting
    #expect(step(.idle, finished: 200) == .ignore)
    record.state = .fixing
    record.acceptance = IssueAcceptance(passed: false, command: "npm test", at: 300, output: "x", rounds: 1)
    #expect(step(.idle, finished: 250) == .resendFix)
    record.fixSentAt = 400
    #expect(step(.idle, finished: 350) == .wait)
    #expect(step(.idle, finished: 450) == .run)
  }

  /// 自动归档 of a run that dispatched sessions (PRD v1.371 ④): it waits while one is out or its report is not in.
  @Test func autoArchiveWaitsForDispatchedSessions() {
    let started = ChildView(status: .idle, exited: false)
    let working = ChildView(status: .running, exited: false, finishedAt: 5)
    let asking = ChildView(status: .needsYou, exited: false, finishedAt: 5)
    let done = ChildView(status: .doneUnread, exited: false, finishedAt: 9)
    let read = ChildView(status: .idle, exited: false, finishedAt: 9)
    let failed = ChildView(status: .error, exited: false)
    let gone = ChildView(status: .running, exited: true)
    for child in [started, working, asking] {
      #expect(!ScheduleWindow.childFinished(child))
      #expect(ScheduleWindow.awaitsChildren([done, child], parent: "run", dispatch: nil))
    }
    for child in [done, read, failed, gone] { #expect(ScheduleWindow.childFinished(child)) }
    #expect(!ScheduleWindow.awaitsChildren([], parent: "run", dispatch: nil))
    #expect(!ScheduleWindow.awaitsChildren([done, read, failed, gone], parent: "run", dispatch: nil))

    // Every child finished, but a report still on its way (queued or held), or a start waiting for 开始.
    let report = ChildReport(childId: "kid", title: "Kid", agent: .claude, event: .done, branch: "b")
    var queues = JSRecord<ReportQueue>()
    queues["run"] = ReportQueue(pending: [report], lastAt: 1, sent: [], seen: [])
    #expect(
      ScheduleWindow.awaitsChildren(
        [done], parent: "run", dispatch: SavedDispatch(confirms: [], queues: queues, held: JSRecord())))
    #expect(
      !ScheduleWindow.awaitsChildren(
        [done], parent: "other", dispatch: SavedDispatch(confirms: [], queues: queues, held: JSRecord())))
    var held = JSRecord<[HeldItem]>()
    held["run"] = [.message(key: "send:1", title: "t", text: "x")]
    #expect(
      !ScheduleWindow.awaitsChildren(
        [done], parent: "run", dispatch: SavedDispatch(confirms: [], queues: JSRecord(), held: held)))
    held["run"] = [.report(report)]
    #expect(
      ScheduleWindow.awaitsChildren(
        [done], parent: "run", dispatch: SavedDispatch(confirms: [], queues: JSRecord(), held: held)))
    let adopt = PendingStart.adopt(
      PendingStart.Ids(callId: "c", parentId: "run", childId: "k"), agent: .claude, title: "t", branch: "b", task: "x")
    #expect(
      ScheduleWindow.awaitsChildren(
        [], parent: "run", dispatch: SavedDispatch(confirms: [adopt], queues: JSRecord(), held: JSRecord())))
  }
}
