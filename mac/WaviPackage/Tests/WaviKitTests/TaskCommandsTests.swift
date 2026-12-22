// Replays Vectors/task-commands.json, written by src/renderer/dispatch/task-commands.vectors.test.ts from
// src/renderer/dispatch/task-commands.ts (`wavi task …`, `wavi run --task`; PRD F21 v1.249): TaskCommands.swift.
import Foundation
import Testing

@testable import WaviKit

private let vectors = Vectors.load("task-commands", as: JSONValue.self)

private struct Case: Sendable, CustomTestStringConvertible {
  let value: JSONValue
  let index: Int
  var testDescription: String { value["name"]?.string ?? "\(value["caller"]?.string ?? "") #\(index)" }
  subscript(_ key: String) -> JSONValue? { value[key] }
}

private func cases(_ section: String) -> [Case] {
  (vectors[section]?.array ?? []).enumerated().map { Case(value: $1, index: $0) }
}

private func card(_ v: JSONValue) -> TaskCard {
  TaskCard(
    id: v["id"]?.string ?? "", seq: v["seq"]?.number ?? 0, projectId: v["projectId"]?.string ?? "",
    parentId: v["parentId"]?.string, title: v["title"]?.string ?? "", body: v["body"]?.string ?? "",
    createdBy: v["createdBy"]?.string ?? "user", sessionId: v["sessionId"]?.string,
    manual: v["manual"]?.string.flatMap(TaskManual.init(rawValue:)) ?? .todo, note: v["note"]?.string,
    createdAt: v["createdAt"]?.number ?? 0, updatedAt: v["updatedAt"]?.number ?? 0)
}

private let tasks = (vectors["tasks"]?.array ?? []).map(card)

private let sessions = (vectors["sessions"]?.array ?? []).map {
  TaskSessionFacts(
    id: $0["id"]?.string ?? "", title: $0["title"]?.string ?? "",
    status: $0["status"]?.string.flatMap(SessionStatus.init(rawValue:)) ?? .idle)
}

private func caller(_ name: String?) -> TaskCaller {
  let v = vectors["callers"]?[name ?? ""]
  return TaskCaller(
    sessionId: v?["sessionId"]?.string ?? "", projectId: v?["projectId"]?.string ?? "",
    leader: v?["leader"] == .bool(true), depth: Int(v?["depth"]?.number ?? 0))
}

private func result(_ v: JSONValue?) -> WaviResult {
  let text = v?["text"]?.string ?? ""
  return v?["ok"] == .bool(true)
    ? .ok(text) : .fail(v?["failure"]?.string.flatMap(WaviFailure.init(rawValue:)) ?? .failed, text)
}

private func draftJSON(_ d: TaskDraft) -> JSONValue {
  .object([
    "projectId": .string(d.projectId), "title": .string(d.title), "body": d.body.map(JSONValue.string) ?? .null,
    "parentId": d.parentId.map(JSONValue.string) ?? .null, "createdBy": d.createdBy.map(JSONValue.string) ?? .null,
  ])
}

private func patchJSON(_ p: TaskPatch) -> JSONValue {
  let note: JSONValue =
    switch p.note {
    case nil: .string("unchanged")
    case .clear: .null
    case .set(let text): .string(text)
    }
  return .object([
    "title": p.title.map(JSONValue.string) ?? .null, "note": note,
    "manual": p.manual.map { .string($0.rawValue) } ?? .null,
  ])
}

private func intOrNil(_ v: JSONValue?) -> Int? { v?.number.map { Int($0) } }

private func command(_ v: JSONValue?) -> WaviCommand {
  switch v?["name"]?.string {
  case "task-ls": .taskLs(all: v?["all"] == .bool(true), todo: v?["todo"] == .bool(true))
  case "task-show": .taskShow(seq: intOrNil(v?["seq"]) ?? 0)
  case "task-add": .taskAdd(title: v?["title"]?.string ?? "", parent: intOrNil(v?["parent"]), body: v?["body"]?.string)
  default:
    .taskUpdate(
      seq: intOrNil(v?["seq"]) ?? 0, title: v?["title"]?.string, note: v?["note"]?.string,
      done: v?["done"] == .bool(true), cancel: v?["cancel"] == .bool(true))
  }
}

/// The vectors' fake board (see the TS file's header).
private actor FakeBoard {
  var cards = tasks
  var created: TaskDraft?
  var patched: TaskPatch?

  func create(_ draft: TaskDraft) -> TaskCard? {
    created = draft
    if draft.title.contains("REFUSE") { return nil }
    let made = TaskCard(
      id: "new", seq: (cards.map(\.seq).max() ?? 0) + 1, projectId: draft.projectId, parentId: draft.parentId,
      title: draft.title, body: draft.body ?? "", createdBy: draft.createdBy ?? "user", createdAt: 0, updatedAt: 0)
    cards.append(made)
    return made
  }

  func update(_ id: String, _ patch: TaskPatch) -> TaskCard? {
    patched = patch
    if patch.title == "REFUSE" { return nil }
    guard let at = cards.firstIndex(where: { $0.id == id }) else { return nil }
    if let title = patch.title { cards[at].title = title }
    if let note = patch.note { cards[at].note = note.value }
    if let manual = patch.manual { cards[at].manual = manual }
    return cards[at]
  }
}

@Suite struct TaskCommandsTests {
  @Test func mayTouch() {
    for entry in vectors["touch"]?.array ?? [] {
      let who = caller(entry["caller"]?.string)
      let seqs = tasks.filter { TaskCommands.mayTouch(tasks, who, $0) }.map(\.seq)
      #expect(seqs == (entry["seqs"]?.array ?? []).compactMap(\.number), "\(entry["caller"]?.string ?? "")")
    }
  }

  @Test(arguments: cases("adds"))
  private func planAdd(_ c: Case) {
    let all = tasks + (c["extra"]?.array ?? []).map(card)
    let out = TaskCommands.planAdd(
      all, caller(c["caller"]?.string), title: c["title"]?.string ?? "", parent: intOrNil(c["parent"]),
      body: c["body"]?.string)
    switch out {
    case .value(let draft): #expect(draftJSON(draft) == c["out"]?["draft"])
    case .refused(let refused): #expect(refused == result(c["out"]?["result"]))
    }
  }

  @Test(arguments: cases("runs"))
  private func planRunCard(_ c: Case) {
    let exist = Set((c["exist"]?.array ?? []).compactMap(\.string))
    let out = TaskCommands.planRunCard(
      tasks, caller(c["caller"]?.string), seq: intOrNil(c["seq"]) ?? 0, sessionExists: { exist.contains($0) })
    // Native only (PRD v1.371 ④): #4 is a root the user wrote whose session is gone, a 待办 root any session of the
    // project may start; the frozen TS refuses it.
    if c["name"]?.string == "a card outside the caller’s" {
      if case .value(let task) = out { #expect(task.id == "t4") } else { Issue.record("refused: \(out)") }
      return
    }
    switch out {
    case .value(let task): #expect(c["out"]?["id"]?.string == task.id)
    case .refused(let refused): #expect(refused == result(c["out"]?["result"]))
    }
  }

  @Test(arguments: cases("lists"))
  private func listText(_ c: Case) {
    let out = TaskCommands.listText(
      tasks, caller(c["caller"]?.string), all: c["all"] == .bool(true), sessions: sessions)
    #expect(out == result(c["out"]))
  }

  @Test(arguments: cases("shows"))
  private func showText(_ c: Case) {
    let out = TaskCommands.showText(
      tasks, caller(c["caller"]?.string), seq: intOrNil(c["seq"]) ?? 0, sessions: sessions)
    #expect(out == result(c["out"]))
  }

  @Test(arguments: cases("handles"))
  private func handle(_ c: Case) async {
    let fake = FakeBoard()
    let board = TaskCommandBoard(
      list: { await fake.cards }, create: { await fake.create($0) }, update: { await fake.update($0, $1) })
    let out = await TaskCommands.handle(
      command(c["command"]), caller: caller(c["caller"]?.string), sessions: sessions, board: board)
    #expect(out == result(c["out"]?["result"]))
    #expect((await fake.created).map(draftJSON) ?? .null == c["out"]?["created"])
    #expect((await fake.patched).map(patchJSON) ?? .null == c["out"]?["patched"])
  }
}

/// `wavi task ls --todo` and `wavi run --task` on a 待办 root card from any session of the project (PRD v1.371 ④).
@Suite struct TaskTodoTests {
  private static func make(
    _ id: String, _ seq: Double, project: String = "p1", parent: String? = nil, createdBy: String = "user",
    session: String? = nil, manual: TaskManual = .todo, follows: Bool = false, kind: TaskKind? = nil,
    priority: TaskPriority? = nil, at: Double
  ) -> TaskCard {
    TaskCard(
      id: id, seq: seq, projectId: project, parentId: parent, title: "Card \(Int(seq))", createdBy: createdBy,
      sessionId: session, manual: manual, followsSession: follows, kind: kind, priority: priority, createdAt: at,
      updatedAt: at)
  }

  /// The board: #1 the worker's own card; #2–#4 待办 roots (none, urgent, low); #5 a sub-card; #6 a root with a live
  /// session; #7 done; #8 canceled; #9 a sidebar session's card; #10 an agent's root; #11 another project's 待办;
  /// #12 a root whose session is gone (待办 again).
  static let cards = [
    make("c1", 1, session: "worker", at: 1),
    make("c2", 2, at: 2),
    make("c3", 3, kind: .bug, priority: .urgent, at: 3),
    make("c4", 4, priority: .low, at: 4),
    make("c5", 5, parent: "c2", at: 5),
    make("c6", 6, session: "busy", at: 6),
    make("c7", 7, manual: .done, at: 7),
    make("c8", 8, manual: .canceled, at: 8),
    make("c9", 9, session: "side", follows: true, at: 9),
    make("c10", 10, createdBy: "lead", at: 10),
    make("c11", 11, project: "p2", at: 11),
    make("c12", 12, session: "gone", priority: .low, at: 12),
  ]
  static let sessions = [
    TaskSessionFacts(id: "worker", title: "worker", status: .running),
    TaskSessionFacts(id: "busy", title: "busy", status: .running),
    TaskSessionFacts(id: "side", title: "side", status: .idle),
    TaskSessionFacts(id: "sched", title: "处理任务列表", status: .running),
  ]
  static let live = Set(sessions.map(\.id))
  /// A scheduled run's session: not a leader, no card of its own.
  static let scheduled = TaskCaller(sessionId: "sched", projectId: "p1", leader: false, depth: 0)
  /// A dispatched worker bound to #1.
  static let worker = TaskCaller(sessionId: "worker", projectId: "p1", leader: false, depth: 1)

  @Test func lsTodoListsTheRootsToDoInTheListsOrder() {
    for caller in [Self.scheduled, Self.worker] {
      let out = TaskCommands.todoText(Self.cards, caller, sessions: Self.sessions)
      #expect(
        out
          == .ok(
            """
            #3 · "Card 3" · bug · urgent
            #4 · "Card 4" · feature · low
            #12 · "Card 12" · feature · low
            #2 · "Card 2" · feature · no priority

            Take them in this order, from the top. wavi task show <n> prints card #n in full; wavi run <agent> "<task>" --task <n> starts card #n.
            """))
    }
    let other = TaskCaller(sessionId: "x", projectId: "p3", leader: false, depth: 0)
    #expect(TaskCommands.todoText(Self.cards, other, sessions: Self.sessions) == .ok("No cards to do in this project."))
  }

  @Test func lsTodoGoesThroughHandleAndPlainLsKeepsItsMeaning() async {
    let board = TaskCommandBoard(list: { Self.cards }, create: { _ in nil }, update: { _, _ in nil })
    let todo = await TaskCommands.handle(
      .taskLs(all: false, todo: true), caller: Self.scheduled, sessions: Self.sessions, board: board)
    #expect(todo == TaskCommands.todoText(Self.cards, Self.scheduled, sessions: Self.sessions))
    let plain = await TaskCommands.handle(
      .taskLs(all: false), caller: Self.scheduled, sessions: Self.sessions, board: board)
    #expect(plain == .ok("No cards for you: your session has no card of its own."))
  }

  private func run(_ caller: TaskCaller, _ seq: Int) -> TaskPlan<TaskCard> {
    TaskCommands.planRunCard(Self.cards, caller, seq: seq, sessionExists: { Self.live.contains($0) })
  }

  @Test func anySessionMayStartATodoRoot() {
    for caller in [Self.scheduled, Self.worker] {
      for (seq, id) in [(2, "c2"), (3, "c3"), (12, "c12")] {
        if case .value(let task) = run(caller, seq) {
          #expect(task.id == id)
        } else {
          Issue.record("#\(seq) refused for \(caller.sessionId): \(run(caller, seq))")
        }
      }
    }
  }

  @Test func otherCardsAreStillRefused() {
    func refused(_ out: TaskPlan<TaskCard>) -> WaviResult? {
      if case .refused(let result) = out { return result }
      return nil
    }
    let s = Self.scheduled
    #expect(
      refused(run(s, 6))
        == .fail(.duplicate, "Card #6 already has a session (busy). Use wavi send to that session instead."))
    #expect(refused(run(s, 7)) == .fail(.notAllowed, "Card #7 is marked done: there is nothing to start."))
    #expect(refused(run(s, 8)) == .fail(.notAllowed, "Card #8 is canceled: there is nothing to start."))
    #expect(refused(run(s, 11)) == .fail(.notFound, "No card #11 in this project. wavi task ls shows them."))
    let notBelow = { (seq: Int) in
      WaviResult.fail(
        .notAllowed,
        "Card #\(seq) is not below your own card: you may only start sessions for the cards under the one your session is bound to."
      )
    }
    // A sub-card, a sidebar session's card and an agent's root are not on the list; the worker's own card is itself.
    #expect(refused(run(s, 5)) == notBelow(5))
    #expect(refused(run(s, 9)) == notBelow(9))
    #expect(refused(run(s, 10)) == notBelow(10))
    #expect(refused(run(Self.worker, 1)) == notBelow(1))
  }

  @Test func showReadsATodoRootButUpdateDoesNotChange() async {
    let shown = TaskCommands.showText(Self.cards, Self.scheduled, seq: 2, sessions: Self.sessions)
    #expect(shown == .ok("#2 · \"Card 2\" · not started\n\nSub-cards:\n- #5 · \"Card 5\" · not started · under #2"))
    let busy = TaskCommands.showText(Self.cards, Self.scheduled, seq: 6, sessions: Self.sessions)
    if case .fail(let failure, _) = busy { #expect(failure == .notAllowed) } else { Issue.record("\(busy)") }
    let board = TaskCommandBoard(list: { Self.cards }, create: { _ in nil }, update: { _, _ in nil })
    let updated = await TaskCommands.handle(
      .taskUpdate(seq: 2, title: nil, note: "x", done: false, cancel: false), caller: Self.scheduled,
      sessions: Self.sessions, board: board)
    if case .fail(let failure, _) = updated { #expect(failure == .notAllowed) } else { Issue.record("\(updated)") }
  }

  @Test func theFlagParsesAndTravels() {
    let parsed = WaviArgv.parse(["task", "ls", "--todo"])
    guard case .command(let command, _) = parsed else {
      Issue.record("\(parsed)")
      return
    }
    #expect(command.stringify() == #"{"name":"task-ls","todo":true}"#)
    #expect(WaviCommand.taskLs(all: false, todo: true).json.stringify() == #"{"name":"task-ls","todo":true}"#)
    #expect(WaviCommand.taskLs(all: true).json.stringify() == #"{"name":"task-ls","all":true}"#)
    #expect(
      Dispatch.parseWaviCommand(OrderedJSON.parse(#"{"name":"task-ls","todo":true}"#))
        == .ok(.taskLs(all: false, todo: true)))
    #expect(
      Dispatch.parseWaviCommand(OrderedJSON.parse(#"{"name":"task-ls","all":true,"todo":true}"#))
        == .error("Pass --all or --todo, not both."))
  }
}
