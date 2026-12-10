// Replays Vectors/todo-progress.json (src/shared/todo-progress.vectors.test.ts): the todo list after each todo-tool
// call, its progress and row states, and list equality; and Vectors/permission-scope.json
// (src/shared/permission-scope.vectors.test.ts): what "allow always" would allow.
import Testing

@testable import WaviKit

private func items(_ value: JSONValue?) -> [TodoItem] {
  (value?.array ?? []).map { item in
    TodoItem(
      id: item["id"]?.string ?? "", text: item["text"]?.string ?? "", activeText: item["activeText"]?.string,
      status: TodoStatus(rawValue: item["status"]?.string ?? "") ?? .pending)
  }
}

private func json(_ item: TodoItem) -> JSONValue {
  var out: [String: JSONValue] = [
    "id": .string(item.id), "text": .string(item.text), "status": .string(item.status.rawValue),
  ]
  if let activeText = item.activeText { out["activeText"] = .string(activeText) }
  return .object(out)
}

private let todos = Vectors.load("todo-progress", as: JSONValue.self)

@Test func todoToolCallsMatchTheTS() {
  for item in todos["apply"]?.array ?? [] {
    let out = Todos.apply(
      items(item["items"]), tool: item["tool"]?.string ?? "", input: item["input"], response: item["response"])
    let expected: JSONValue = item["out"] ?? .null
    #expect(
      (out.map { .array($0.map(json)) } ?? .null) == expected, "\(item["tool"] ?? .null) \(item["input"] ?? .null)")
  }
}

@Test func todoProgressAndRowsMatchTheTS() {
  for item in todos["lists"]?.array ?? [] {
    let list = items(item["items"])
    let progress = Todos.progress(list).map { p -> JSONValue in
      .object(["done": .number(Double(p.done)), "total": .number(Double(p.total)), "current": .string(p.current)])
    }
    #expect((progress ?? .null) == (item["progress"] ?? .null))
    let rows = ([-1] + Array(list.indices) + [list.count]).map { JSONValue.string(Todos.rowState(list, $0).rawValue) }
    #expect(JSONValue.array(rows) == item["rows"])
  }
  for item in todos["same"]?.array ?? [] {
    #expect(Todos.same(items(item["a"]), items(item["b"])) == (item["out"] == .bool(true)))
  }
}

@Test func allowAlwaysScopesMatchTheTS() {
  for item in Vectors.load("permission-scope", as: JSONValue.self).array ?? [] {
    let out = AllowAlwaysScope.describe(item["suggestions"]?.array ?? [])
    let actual = out.flatMap { JSONValue.parse($0.json.stringify()) } ?? .null
    #expect(actual == (item["out"] ?? .null), "\(item["suggestions"] ?? .null)")
  }
}
