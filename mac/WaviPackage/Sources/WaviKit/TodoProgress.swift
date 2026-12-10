// The agent's todo list from its todo tools (PRD F12, §6.6; port of src/shared/todo-progress.ts) and what "allow always"
// on a permission request would allow (port of src/shared/permission-scope.ts). Pure; replayed against
// Vectors/todo-progress.json and Vectors/permission-scope.json.
//
// Claude has two todo families, both seen in PostToolUse: TaskCreate { subject, activeForm? } → response
// { task: { id } } plus TaskUpdate { taskId, status?, subject?, activeForm? }, and TodoWrite { todos: [{ content,
// status, activeForm }] } (always the whole list). Only successful calls are applied: the TaskCreate id exists only in
// the response.
import Foundation

public struct TodoProgress: Hashable, Sendable {
  public var done: Int
  public var total: Int
  /// The in-progress item, else the next pending one; the last item once all are done (Figma 17B 全部完成).
  public var current: String
}

public enum TodoRowState: String, Hashable, Sendable {
  case done, current, pending
}

public enum Todos {
  /// Keeps a runaway list from flooding the UI (`MAX_TODOS`).
  public static let maxTodos = 100
  static let maxText = 200

  /// A non-blank string, trimmed as JavaScript trims.
  static func text(_ value: JSONValue?) -> String? {
    guard case .string(let raw)? = value else { return nil }
    let trimmed = raw.jsTrimmed
    return trimmed.isEmpty ? nil : trimmed
  }

  static func clip(_ value: String) -> String {
    value.jsLength > maxText ? value.jsSlice(0, maxText - 1) + "…" : value
  }

  /// A finite number as JavaScript prints it, or a trimmed string of at most 64 UTF-16 units.
  static func id(_ value: JSONValue?) -> String? {
    if case .number(let number)? = value, number.isFinite { return JSNumber.string(number) }
    guard let text = text(value), text.jsLength <= 64 else { return nil }
    return text
  }

  static func status(_ value: JSONValue?) -> TodoStatus? {
    guard case .string(let raw)? = value else { return nil }
    return TodoStatus(rawValue: raw)
  }

  /// The list after one successful todo-tool call, or nil when the call changes nothing readable (unknown tool,
  /// malformed input, an update for an id never seen).
  public static func apply(_ items: [TodoItem], tool: String, input: JSONValue?, response: JSONValue?) -> [TodoItem]? {
    guard case .object(let input)? = input else { return nil }
    switch tool {
    case "TodoWrite":
      guard case .array(let todos)? = input["todos"] else { return nil }
      var next: [TodoItem] = []
      for (index, raw) in todos.enumerated() {
        guard case .object(let raw) = raw, let content = text(raw["content"]) else { continue }
        next.append(
          TodoItem(
            id: id(raw["id"]) ?? String(index + 1), text: clip(content), activeText: text(raw["activeForm"]).map(clip),
            status: status(raw["status"]) ?? .pending))
        if next.count >= maxTodos { break }
      }
      return next
    case "TaskCreate":
      guard let subject = text(input["subject"]) ?? text(input["description"]), items.count < maxTodos else {
        return nil
      }
      var created: String?
      if case .object(let response)? = response, case .object(let task)? = response["task"] { created = id(task["id"]) }
      // Without a response id, Claude's own numbering (1, 2, 3 … per list).
      return items + [
        TodoItem(
          id: created ?? String(items.count + 1), text: clip(subject), activeText: text(input["activeForm"]).map(clip),
          status: .pending)
      ]
    case "TaskUpdate":
      guard let taskId = id(input["taskId"]), let index = items.firstIndex(where: { $0.id == taskId }) else {
        return nil
      }
      if input["status"] == .string("deleted") {
        var next = items
        next.remove(at: index)
        return next
      }
      var updated = items[index]
      if let subject = text(input["subject"]) { updated.text = clip(subject) }
      if let activeText = text(input["activeForm"]) { updated.activeText = clip(activeText) }
      if let status = status(input["status"]) { updated.status = status }
      var next = items
      next[index] = updated
      return next
    default:
      return nil
    }
  }

  /// `sameTodos`: the same ids, texts, statuses and active texts in the same order (compared as JavaScript does).
  public static func same(_ a: [TodoItem], _ b: [TodoItem]) -> Bool {
    a.count == b.count
      && zip(a, b).allSatisfy { x, y in
        x.id.jsEquals(y.id) && x.text.jsEquals(y.text) && x.status == y.status && equal(x.activeText, y.activeText)
      }
  }

  static func equal(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): true
    case (let a?, let b?): a.jsEquals(b)
    default: false
    }
  }

  public static func progress(_ items: [TodoItem]) -> TodoProgress? {
    guard let last = items.last else { return nil }
    let done = items.count(where: { $0.status == .completed })
    let active = items.first { $0.status == .inProgress } ?? items.first { $0.status == .pending }
    return TodoProgress(done: done, total: items.count, current: (active ?? last).text)
  }

  /// How a todo row reads: done ✓, the current one highlighted, the rest pending.
  public static func rowState(_ items: [TodoItem], _ index: Int) -> TodoRowState {
    guard items.indices.contains(index), items[index].status != .completed else { return .done }
    let current = items.firstIndex { $0.status == .inProgress } ?? items.firstIndex { $0.status == .pending }
    return index == current ? .current : .pending
  }
}

/// A rule "allow always" would add: the tool, and its content when narrower than the whole tool ("pnpm prisma:*",
/// "domain:example.com", a path).
public struct PermissionRule: Hashable, Sendable {
  public var tool: String
  public var content: String?
}

/// `AllowAlwaysScope`: where the rule is kept (this agent session only, or the project's own settings), the rules and
/// the folders added to the session's working set.
public struct AllowAlwaysScope: Hashable, Sendable {
  public enum Scope: String, Hashable, Sendable {
    case session, project
  }

  public var scope: Scope
  public var rules: [PermissionRule]
  public var directories: [String]

  static let maxItems = 8
  static let maxText = 300

  /// As the phone and the TS read it.
  public var json: OrderedJSON {
    .fields([
      ("scope", .string(scope.rawValue)),
      (
        "rules",
        .array(rules.map { .fields([("tool", .string($0.tool)), ("content", $0.content.map(OrderedJSON.string))]) })
      ),
      ("directories", .array(directories.map(OrderedJSON.string))),
    ])
  }

  /// A non-blank string of at most 300 UTF-16 units, trimmed.
  static func text(_ value: JSONValue?) -> String? {
    guard case .string(let raw)? = value, raw.jsLength <= maxText else { return nil }
    let trimmed = raw.jsTrimmed
    return trimmed.isEmpty ? nil : trimmed
  }

  /// `describeAllowAlways`: the suggestions (`permission_suggestions`) "allow always" would apply. The broadest
  /// destination wins: anything saved outside the session makes it a project rule. Nil when nothing describable is
  /// offered (the UI then falls back to a generic label).
  public static func describe(_ suggestions: [JSONValue]) -> AllowAlwaysScope? {
    var rules: [PermissionRule] = []
    var directories: [String] = []
    var scope = Scope.session
    for suggestion in suggestions {
      guard case .object(let s) = suggestion else { continue }
      var used = false
      let type = s["type"]
      if type == .string("addRules") || type == .string("replaceRules"),
        s["behavior"] == nil || s["behavior"] == .string("allow")
      {
        if case .array(let items)? = s["rules"] {
          for item in items {
            guard case .object(let rule) = item, let tool = text(rule["toolName"]) else { continue }
            rules.append(PermissionRule(tool: tool, content: text(rule["ruleContent"])))
            used = true
          }
        }
      } else if type == .string("addDirectories"), case .array(let items)? = s["directories"] {
        for item in items {
          if let dir = text(item) {
            directories.append(dir)
            used = true
          }
        }
      }
      if used, let destination = s["destination"], destination != .string("session"), destination != .string("cliArg") {
        scope = .project
      }
    }
    if rules.isEmpty && directories.isEmpty { return nil }
    return AllowAlwaysScope(
      scope: scope, rules: Array(rules.prefix(maxItems)), directories: Array(directories.prefix(maxItems)))
  }
}
