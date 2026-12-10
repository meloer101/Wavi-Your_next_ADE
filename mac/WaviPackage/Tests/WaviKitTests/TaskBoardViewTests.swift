// Replays Vectors/task-board-view.json, written by src/renderer/tasks/board.vectors.test.ts from
// src/renderer/tasks/layout.ts and model.ts (任务看板, PRD F9; PRD §6.21 行为标准): TaskBoardLayout.swift and
// TaskBoardCards.swift.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("task-board-view", as: JSONValue.self).expandingRuns

private struct Case: Sendable, CustomTestStringConvertible {
  let value: JSONValue
  let index: Int
  var testDescription: String { value["name"]?.string ?? "#\(index)" }
  subscript(_ key: String) -> JSONValue? { value[key] }
}

private func cases(_ section: String) -> [Case] {
  (vectors[section]?.array ?? []).enumerated().map { Case(value: $1, index: $0) }
}

private func rect(_ v: JSONValue?) -> TaskRect {
  TaskRect(x: v?["x"]?.number ?? 0, y: v?["y"]?.number ?? 0, w: v?["w"]?.number ?? 0, h: v?["h"]?.number ?? 0)
}

private func view(_ v: JSONValue?) -> TaskView {
  TaskView(x: v?["x"]?.number ?? 0, y: v?["y"]?.number ?? 0, zoom: v?["zoom"]?.number ?? 0)
}

private func bounds(_ v: JSONValue?) -> [TaskLayoutMode: TaskRect] {
  [.note: rect(v?["note"]), .chip: rect(v?["chip"])]
}

private func same(_ a: Double, _ b: Double?) -> Bool { abs(a - (b ?? .nan)) < 1e-9 }

private func layoutJSON(_ layout: TaskBoardLayout) -> JSONValue {
  .object([
    "cards": .array(
      layout.cards.map {
        .object([
          "id": .string($0.id), "parentId": $0.parentId.map(JSONValue.string) ?? .null, "parent": .bool($0.parent),
          "x": .number($0.rect.x), "y": .number($0.rect.y), "w": .number($0.rect.w), "h": .number($0.rect.h),
        ])
      }),
    "links": .array(
      layout.links.map {
        .object([
          "fromId": .string($0.fromId), "toId": .string($0.toId), "x1": .number($0.x1), "y1": .number($0.y1),
          "x2": .number($0.x2), "y2": .number($0.y2),
        ])
      }),
    "bounds": .object([
      "x": .number(layout.bounds.x), "y": .number(layout.bounds.y), "w": .number(layout.bounds.w),
      "h": .number(layout.bounds.h),
    ]),
  ])
}

private func status(_ v: JSONValue?) -> SessionStatus? { v?.string.flatMap(SessionStatus.init(rawValue:)) }

private func actionJSON(_ line: TaskActionLine) -> JSONValue {
  switch line {
  case .waiting(let count): .object(["kind": .string("waiting"), "count": .number(Double(count))])
  case .text(let text): .object(["kind": .string("text"), "text": .string(text)])
  case .failed(let text): .object(["kind": .string("failed"), "text": .string(text)])
  case .key(let key): .object(["kind": .string("key"), "key": .string(key.rawValue)])
  }
}

private func snapshot(_ v: JSONValue?) -> TaskActivity.Snapshot {
  (v?.array ?? []).map { pair in
    let s = pair.array?[1]
    return (
      pair.array?[0].string ?? "",
      TaskActivity.Seen(
        seq: s?["seq"]?.number ?? 0, title: s?["title"]?.string ?? "", parentId: s?["parentId"]?.string,
        state: s?["state"]?.string.flatMap(TaskState.init(rawValue:)) ?? .idle, sessionId: s?["sessionId"]?.string)
    )
  }
}

private func eventJSON(_ e: TaskActivity.Event, id: Bool) -> JSONValue {
  var o: [String: JSONValue] = [
    "at": .number(e.at), "kind": .string(e.kind.rawValue), "seq": .number(e.seq), "title": .string(e.title),
  ]
  if id { o["id"] = .number(Double(e.id)) }
  if let p = e.parentSeq { o["parentSeq"] = .number(p) }
  if let t = e.toSeq { o["toSeq"] = .number(t) }
  return .object(o)
}

@Suite struct TaskBoardViewVectorTests {
  @Test(arguments: cases("layout"))
  fileprivate func layout(_ c: Case) {
    let tasks = (c["tasks"]?.array ?? []).map(vectorCard)
    let order = (c["order"]?.array ?? []).compactMap(\.string)
    let tall = Set((c["tall"]?.array ?? []).compactMap(\.string))
    var overrides: [String: TaskPos] = [:]
    for (k, v) in c["overrides"]?.object ?? [:] {
      overrides[k] = TaskPos(x: v["x"]?.number ?? 0, y: v["y"]?.number ?? 0)
    }
    let projects = TaskLayout.groupByProject(tasks, order: order)
    #expect(layoutJSON(TaskLayout.board(projects, mode: .note, overrides: overrides, tall: tall)) == c["note"])
    #expect(layoutJSON(TaskLayout.board(projects, mode: .chip, overrides: overrides, tall: tall)) == c["chip"])
  }

  @Test(arguments: cases("drawing"))
  fileprivate func drawing(_ c: Case) {
    let zoom = c["zoom"]?.number ?? 0
    #expect(TaskLayout.drawing(zoom).rawValue == c["drawing"]?.string)
    #expect(same(TaskLayout.scale(zoom), c["scale"]?.number))
  }

  @Test(arguments: cases("zoom"))
  fileprivate func zoom(_ c: Case) {
    let out = TaskLayout.zoomAround(
      view(c["view"]), c["zoom"]?.number ?? 0,
      anchor: (c["anchor"]?["x"]?.number ?? 0, c["anchor"]?["y"]?.number ?? 0), bounds: bounds(c["bounds"]))
    let want = view(c["out"])
    #expect(same(out.x, want.x) && same(out.y, want.y) && same(out.zoom, want.zoom))
  }

  @Test(arguments: cases("fit"))
  fileprivate func fit(_ c: Case) {
    let out = TaskLayout.fit(
      bounds: bounds(c["bounds"]), size: (c["size"]?["w"]?.number ?? 0, c["size"]?["h"]?.number ?? 0))
    let want = view(c["out"])
    #expect(same(out.x, want.x) && same(out.y, want.y) && same(out.zoom, want.zoom))
  }

  @Test(arguments: cases("visible"))
  fileprivate func visible(_ c: Case) {
    let out = TaskLayout.visibleWorld(
      view(c["view"]), size: (c["size"]?["w"]?.number ?? 0, c["size"]?["h"]?.number ?? 0))
    let want = rect(c["out"])
    #expect(same(out.x, want.x) && same(out.y, want.y) && same(out.w, want.w) && same(out.h, want.h))
  }

  @Test(arguments: cases("filter"))
  fileprivate func filter(_ c: Case) {
    let task = vectorCard(c["task"] ?? .null)
    #expect(
      TaskFilter.matches(task, projectName: c["project"]?.string ?? "", filter: c["filter"]?.string ?? "")
        == c["out"]?.bool)
  }

  @Test(arguments: cases("split"))
  fileprivate func split(_ c: Case) {
    let out = TaskCardText.split(c["text"]?.string ?? "")
    if c["out"] == .null {
      #expect(out == nil)
    } else {
      #expect(out?.title == c["out"]?["title"]?.string)
      #expect(out?.body == c["out"]?["body"]?.string)
    }
  }

  @Test(arguments: cases("action"))
  fileprivate func action(_ c: Case) {
    let line = TaskActionLine.of(
      vectorCard(c["task"] ?? .null), state: c["state"]?.string.flatMap(TaskState.init(rawValue:)) ?? .idle,
      session: status(c["status"]), currentAction: c["currentAction"]?.string, lastReply: c["lastReply"]?.string,
      waitingBelow: Int(c["waitingBelow"]?.number ?? 0))
    #expect(actionJSON(line) == c["out"])
  }

  @Test(arguments: cases("notes"))
  fileprivate func notes(_ c: Case) throws {
    let reason = try #require(c["reason"]?.string.flatMap(LeaderFailure.init(rawValue:)))
    #expect(reason.note(.zh) == c["zh"]?.string)
    #expect(reason.note(.en) == c["en"]?.string)
    #expect(LeaderFailure.isNote(c["zh"]?.string) && LeaderFailure.isNote(c["en"]?.string))
  }

  @Test(arguments: cases("message"))
  fileprivate func message(_ c: Case) {
    let out = TaskCardText.leaderMessage(
      seq: c["seq"]?.number ?? 0, title: c["title"]?.string ?? "", body: c["body"]?.string ?? "",
      attachments: c["attachments"]?.array?.compactMap(\.string))
    #expect(out == c["out"]?.string)
  }

  @Test(arguments: cases("diff"))
  fileprivate func diff(_ c: Case) {
    let prev = c["prev"] == .null ? nil : snapshot(c["prev"])
    let drafts = TaskActivity.diff(prev, snapshot(c["next"]), at: 1000)
    #expect(JSONValue.array(drafts.map { eventJSON($0, id: false) }) == c["out"])
    let list = [TaskActivity.Event(id: 5, at: 1, kind: .added, seq: 9, title: "old")]
    #expect(JSONValue.array(TaskActivity.append(list, drafts).map { eventJSON($0, id: true) }) == c["appended"])
  }
}
