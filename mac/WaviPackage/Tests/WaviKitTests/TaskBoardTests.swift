// Replays Vectors/task-board.json, written by src/shared/task-board.vectors.test.ts from src/shared/task-board.ts
// (任务看板, PRD F9 v1.249; PRD §6.21 行为标准). File outputs are compared byte for byte with what the TS writes.
import Testing

@testable import WaviKit

private struct TaskBoardVectors: Decodable, Sendable {
  struct Limits: Decodable, Sendable {
    let title: Int
    let body: Int
    let note: Int
    let attachments: Int
    let attachmentBytes: Int
    let maxDepth: Int
    let perProject: Int
    let pos: Double
  }
  struct Text: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let text: String
    let out: String?
    var testDescription: String { name }
  }
  struct Depth: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let tasks: [JSONValue]
    let id: String
    let out: Int?
    var testDescription: String { name }
  }
  struct Tree: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let tasks: [JSONValue]
    let out: JSONValue
    var testDescription: String { name }
  }
  struct State: Decodable, Sendable, CustomTestStringConvertible {
    let manual: String
    let status: String?
    let out: String
    var testDescription: String { "\(manual) · \(status ?? "no session")" }
  }
  struct Progress: Decodable, Sendable, CustomTestStringConvertible {
    struct Node: Decodable, Sendable {
      struct Count: Decodable, Sendable {
        let done: Int
        let total: Int
      }
      let id: String
      let segments: [String]
      let progress: Count
      let waiting: Int
    }
    let name: String
    let tasks: [JSONValue]
    let states: [String: String]
    let out: [Node]
    var testDescription: String { name }
  }
  struct Draft: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let fill: Int
    let tasks: [JSONValue]
    let draft: JSONValue
    let out: String?
    var testDescription: String { name }
  }
  struct Descendants: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let tasks: [JSONValue]
    let id: String
    let out: [String]
    var testDescription: String { name }
  }
  struct AttachmentPath: Decodable, Sendable {
    let text: String
    let out: Bool
  }
  let limits: Limits
  let pos: [Text]
  let file: [Text]
  let depth: [Depth]
  let tree: [Tree]
  let state: [State]
  let progress: [Progress]
  let draft: [Draft]
  let descendants: [Descendants]
  let attachmentPath: [AttachmentPath]
}

private let vectors = Vectors.load("task-board", as: TaskBoardVectors.self)

/// A card from the vector file, as the TS functions got it (absent fields as the TS test's `task()` helper fills them).
func vectorCard(_ v: JSONValue) -> TaskCard {
  TaskCard(
    id: v["id"]?.string ?? "", seq: v["seq"]?.number ?? 1, projectId: v["projectId"]?.string ?? "",
    parentId: v["parentId"]?.string, title: v["title"]?.string ?? "", body: v["body"]?.string ?? "",
    createdBy: v["createdBy"]?.string ?? "user", sessionId: v["sessionId"]?.string,
    manual: v["manual"]?.string.flatMap(TaskManual.init(rawValue:)) ?? .todo, note: v["note"]?.string,
    attachments: v["attachments"]?.array?.compactMap(\.string), pos: v["pos"].flatMap(taskPos),
    followsSession: v["followsSession"] == .bool(true), createdAt: v["createdAt"]?.number ?? 1,
    updatedAt: v["updatedAt"]?.number ?? 1)
}

private func taskPos(_ v: JSONValue) -> TaskPos? {
  guard let x = v["x"]?.number, let y = v["y"]?.number else { return nil }
  return TaskPos(x: x, y: y)
}

private func treeJSON(_ nodes: [TaskNode]) -> JSONValue {
  .array(nodes.map { .object(["id": .string($0.task.id), "children": treeJSON($0.children)]) })
}

private func everyNode(_ nodes: [TaskNode]) -> [TaskNode] { nodes.flatMap { [$0] + everyNode($0.children) } }

@Suite struct TaskBoardVectorTests {
  @Test func limits() {
    let l = vectors.limits
    #expect(
      [l.title, l.body, l.note, l.attachments, l.attachmentBytes, l.maxDepth, l.perProject] == [
        TaskLimits.title, TaskLimits.body, TaskLimits.note, TaskLimits.attachments, TaskLimits.attachmentBytes,
        TaskLimits.maxDepth, TaskLimits.perProject,
      ])
    #expect(l.pos == TaskPos.limit)
  }

  @Test(arguments: vectors.pos)
  fileprivate func pos(_ vector: TaskBoardVectors.Text) {
    #expect(TaskPos.parse(OrderedJSON.parse(vector.text))?.json.stringify() == vector.out)
  }

  @Test(arguments: vectors.file)
  fileprivate func file(_ vector: TaskBoardVectors.Text) {
    let out = vector.out.map(JSONValue.expand)
    let data = TasksFileData.parse(OrderedJSON.parse(JSONValue.expand(vector.text)))
    #expect(data.fileText == out)
    // What was written reads back as itself.
    if let out { #expect(TasksFileData.parse(OrderedJSON.parse(out)).fileText == out) }
  }

  @Test(arguments: vectors.depth)
  fileprivate func depth(_ vector: TaskBoardVectors.Depth) {
    #expect(TaskCards.depth(vector.tasks.map(vectorCard), of: vector.id) == vector.out)
  }

  @Test(arguments: vectors.tree)
  fileprivate func tree(_ vector: TaskBoardVectors.Tree) {
    #expect(treeJSON(TaskNode.tree(vector.tasks.map(vectorCard))) == vector.out)
  }

  @Test(arguments: vectors.state)
  fileprivate func state(_ vector: TaskBoardVectors.State) throws {
    let manual = try #require(TaskManual(rawValue: vector.manual))
    let status = try vector.status.map { try #require(SessionStatus(rawValue: $0)) }
    #expect(TaskState.of(manual, session: status).rawValue == vector.out)
  }

  @Test(arguments: vectors.progress)
  fileprivate func progress(_ vector: TaskBoardVectors.Progress) {
    let stateOf = { (t: TaskCard) in vector.states[t.id].flatMap(TaskState.init(rawValue:)) ?? .idle }
    let nodes = everyNode(TaskNode.tree(vector.tasks.map(vectorCard)))
    #expect(nodes.map(\.task.id) == vector.out.map(\.id))
    for (node, out) in zip(nodes, vector.out) {
      #expect(node.segments(stateOf).map(\.rawValue) == out.segments)
      let progress = node.progress(stateOf)
      #expect([progress.done, progress.total] == [out.progress.done, out.progress.total])
      #expect(node.waitingBelow(stateOf) == out.waiting)
    }
  }

  @Test(arguments: vectors.draft)
  fileprivate func draft(_ vector: TaskBoardVectors.Draft) {
    let d = vector.draft.expandingRuns
    let draft = TaskDraft(
      projectId: d["projectId"]?.string ?? "", title: d["title"]?.string ?? "", parentId: d["parentId"]?.string,
      body: d["body"]?.string)
    let filled = (0..<vector.fill).map {
      TaskCard(id: "t\($0)", seq: Double($0 + 1), projectId: "p1", title: "c", createdAt: 1, updatedAt: 1)
    }
    #expect(TaskCards.check(draft, in: filled + vector.tasks.map(vectorCard))?.rawValue == vector.out)
  }

  @Test(arguments: vectors.descendants)
  fileprivate func descendants(_ vector: TaskBoardVectors.Descendants) {
    #expect(TaskCards.withDescendants(vector.tasks.map(vectorCard), of: vector.id) == vector.out)
  }

  @Test(arguments: vectors.attachmentPath.map { ($0.text, $0.out) })
  func attachmentPath(text: String, out: Bool) {
    let path = OrderedJSON.parse(JSONValue.expand(text))?.string
    #expect((path.map(TaskCards.isAttachmentPath) ?? false) == out)
  }
}

@Suite struct TaskCardOrderTests {
  /// JavaScript puts a field deleted and set again last; equality ignores the order.
  @Test func fieldsSetAgainGoLast() {
    var card = TaskCard(
      id: "a", seq: 1, projectId: "p", parentId: "r", title: "t", note: "n", pos: TaskPos(x: 1, y: 2), createdAt: 1,
      updatedAt: 1)
    let before = card
    card.note = nil
    card.note = "n"
    #expect(card == before)
    #expect(
      card.json.stringify()
        == #"{"id":"a","seq":1,"projectId":"p","title":"t","body":"","createdBy":"user","manual":"todo","createdAt":1,"updatedAt":1,"parentId":"r","pos":{"x":1,"y":2},"note":"n"}"#
    )
    card.note = "changed in place"
    #expect(card.json.stringify().hasSuffix(#""pos":{"x":1,"y":2},"note":"changed in place"}"#))
  }
}
