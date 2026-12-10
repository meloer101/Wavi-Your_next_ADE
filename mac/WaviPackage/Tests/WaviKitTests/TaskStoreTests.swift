// Replays Vectors/task-store.json, written by src/main/tasks/store.vectors.test.ts: runs of 任务看板's store (PRD F9
// v1.249) through the payload checks and the board changes, the way WaviCore's TaskBoard makes them (parse, then
// change, then save), compared with every handler result and the tasks.json bytes the TS store leaves.
import Testing

@testable import WaviKit

private struct TaskStoreVectors: Decodable, Sendable {
  struct Op: Decodable, Sendable {
    let op: String
    let id: String?
    let input: String
    /// Nil: the handler threw (a bad id).
    let out: String?
  }
  struct Scenario: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let file: String?
    let ops: [Op]
    /// Absent: not recorded (a large file); present and nil: never written.
    let written: String??
    var testDescription: String { name }

    enum CodingKeys: String, CodingKey { case name, file, ops, written }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try c.decode(String.self, forKey: .name)
      file = try c.decodeIfPresent(String.self, forKey: .file)
      ops = try c.decode([Op].self, forKey: .ops)
      written = c.contains(.written) ? .some(try c.decodeIfPresent(String.self, forKey: .written)) : nil
    }
  }
  let root: String
  let scenarios: [Scenario]
}

private let vectors = Vectors.load("task-store", as: TaskStoreVectors.self)

private func parse(_ text: String) -> OrderedJSON? { OrderedJSON.parse(JSONValue.expand(text)) }

@Suite struct TaskStoreVectorTests {
  @Test(arguments: vectors.scenarios)
  fileprivate func scenario(_ scenario: TaskStoreVectors.Scenario) throws {
    let file = scenario.file.map(JSONValue.expand)
    var data = file.map { TasksFileData.parse(OrderedJSON.parse($0)) } ?? TasksFileData()
    var ids = 0
    var clock = 1000.0
    var wrote = false
    for (at, op) in scenario.ops.enumerated() {
      var out: String?
      switch op.op {
      case "create":
        out = "null"
        if let draft = TaskPayload.draft(parse(op.input)), data.admits(draft) {
          #expect(draft.attachments == nil, "the vectors copy no files")
          ids += 1
          clock += 1
          let (next, card) = data.adding(draft, id: "t\(ids)", now: clock)
          data = next
          wrote = true
          out = card.json.stringify()
        }
      case "update":
        out = "null"
        if let patch = TaskPayload.patch(parse(op.input)) {
          if let id = TaskPayload.taskId(parse(try #require(op.id))) {
            if let change = data.updating(
              id, with: patch,
              now: {
                clock += 1
                return clock
              })
            {
              data = change.data
              wrote = true
              out = change.card.json.stringify()
            }
          } else {
            out = nil
          }
        }
      case "remove":
        if let id = TaskPayload.taskId(parse(try #require(op.id))) {
          out = "[]"
          if let change = data.removing(id) {
            data = change.data
            wrote = true
            out = OrderedJSON.array(change.removed.map(\.json)).stringify()
          }
        }
      case "restore":
        out = "false"
        if let cards = TaskPayload.snapshot(parse(op.input)),
          let next = data.restoring(
            cards, owns: { TaskAttachmentPaths.owns(root: vectors.root, taskId: $0, path: $1) })
        {
          data = next
          wrote = true
          out = "true"
        }
      default:
        Issue.record("unknown op \(op.op)")
      }
      #expect(out == op.out.map(JSONValue.expand), "op \(at + 1): \(op.op) \(op.id ?? "") \(op.input.prefix(80))")
    }
    if let written = scenario.written {
      #expect((wrote ? data.fileText : file) == written.map(JSONValue.expand))
    }
  }
}
