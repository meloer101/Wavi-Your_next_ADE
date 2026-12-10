// Replays Vectors/task-parse.json, written by src/main/tasks/parse.vectors.test.ts from src/main/tasks/parse.ts (the
// validation of 任务看板's payloads, PRD F9 v1.249; PRD §6.21 行为标准). Each result is written as the TS object
// `JSON.stringify` gives, keys in the TS order.
import Testing

@testable import WaviKit

private struct TaskParseVectors: Decodable, Sendable {
  struct TaskId: Decodable, Sendable {
    let input: String
    let out: String?
  }
  struct Case: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let input: String
    let out: String?
    var testDescription: String { name }
  }
  struct Size: Decodable, Sendable {
    let card: String
    let count: Int
    let ok: Bool
  }
  let taskId: [TaskId]
  let draft: [Case]
  let patch: [Case]
  let snapshot: [Case]
  let snapshotSize: [Size]
}

private let vectors = Vectors.load("task-parse", as: TaskParseVectors.self)

private func parse(_ text: String) -> OrderedJSON? { OrderedJSON.parse(JSONValue.expand(text)) }

extension TaskDraft {
  /// The TS `parseTaskDraft` result's key order.
  fileprivate var json: OrderedJSON {
    .fields([
      ("pos", pos?.json), ("sessionId", sessionId.map(OrderedJSON.string)),
      ("followsSession", followsSession ? .bool(true) : nil), ("attachments", attachments.map(OrderedJSON.strings)),
      ("projectId", .string(projectId)), ("title", .string(title)), ("body", body.map(OrderedJSON.string)),
      ("parentId", parentId.map(OrderedJSON.string)), ("createdBy", createdBy.map(OrderedJSON.string)),
    ])
  }
}

extension TaskPatch {
  fileprivate var json: OrderedJSON {
    func change<V>(_ c: Change<V>?, _ json: (V) -> OrderedJSON) -> OrderedJSON? {
      switch c {
      case .set(let v)?: json(v)
      case .clear?: .null
      case nil: nil
      }
    }
    return .fields([
      ("title", title.map(OrderedJSON.string)), ("body", body.map(OrderedJSON.string)),
      ("note", change(note, OrderedJSON.string)), ("manual", manual.map { .string($0.rawValue) }),
      ("sessionId", change(sessionId, OrderedJSON.string)), ("parentId", change(parentId, OrderedJSON.string)),
      ("pos", change(pos, \.json)),
    ])
  }
}

@Suite struct TaskPayloadVectorTests {
  @Test(arguments: vectors.taskId.map { ($0.input, $0.out) })
  func taskId(input: String, out: String?) {
    #expect(TaskPayload.taskId(parse(input)) == out)
  }

  @Test(arguments: vectors.draft)
  fileprivate func draft(_ vector: TaskParseVectors.Case) {
    #expect(TaskPayload.draft(parse(vector.input))?.json.stringify() == vector.out.map(JSONValue.expand))
  }

  @Test(arguments: vectors.patch)
  fileprivate func patch(_ vector: TaskParseVectors.Case) {
    #expect(TaskPayload.patch(parse(vector.input))?.json.stringify() == vector.out.map(JSONValue.expand))
  }

  @Test(arguments: vectors.snapshot)
  fileprivate func snapshot(_ vector: TaskParseVectors.Case) {
    let cards = TaskPayload.snapshot(parse(vector.input))
    #expect(cards.map { OrderedJSON.array($0.map(\.json)).stringify() } == vector.out.map(JSONValue.expand))
  }

  @Test(arguments: vectors.snapshotSize.map { ($0.card, $0.count, $0.ok) })
  func snapshotSize(card: String, count: Int, ok: Bool) throws {
    let card = try #require(OrderedJSON.parse(card)?.object)
    let cards = (0..<count).map { i in
      var c = card
      c["id"] = .string("c\(i)")
      c["seq"] = .number(Double(i + 1))
      return OrderedJSON.object(c)
    }
    #expect((TaskPayload.snapshot(.array(cards)) != nil) == ok)
  }
}
