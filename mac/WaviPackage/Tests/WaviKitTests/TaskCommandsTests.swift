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
  case "task-ls": .taskLs(all: v?["all"] == .bool(true))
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
