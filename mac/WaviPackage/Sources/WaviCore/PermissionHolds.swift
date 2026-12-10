// Pending PermissionRequest holds (PRD §4 F3, F22). Port of src/main/hooks/permission-registry.ts. A PermissionRequest
// hook is a request the agent waits on; the holds own the reply body and decide when it is released:
//   answered in the app  -> a decision JSON         (resolution gui)
//   nobody answers       -> empty body after 120 s  (resolution timeout; the TUI prompt takes over)
//   answered in the TUI  -> empty body              (resolution terminal, see `resolveSession`)
//   newer request        -> the old one is stale    (resolution terminal)
//   session went away    -> empty body              (resolution session-ended)
// An empty body is always safe: Claude keeps its own dialog open while a hook is pending and falls back to it when the
// hook says nothing (PRD §6.6).
import Foundation
import WaviKit

/// Something that fires once after a delay unless cancelled; injectable so tests do not sleep.
@MainActor
public protocol HookScheduler: AnyObject {
  func schedule(afterMs ms: Int, _ fire: @escaping @MainActor () -> Void) -> HookTimer
}

@MainActor
public final class HookTimer {
  private var onCancel: (() -> Void)?

  public init(cancel: @escaping () -> Void) { onCancel = cancel }

  public func cancel() {
    onCancel?()
    onCancel = nil
  }
}

/// Real time, on the main actor.
@MainActor
public final class TaskHookScheduler: HookScheduler {
  public init() {}

  public func schedule(afterMs ms: Int, _ fire: @escaping @MainActor () -> Void) -> HookTimer {
    let task = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(ms))
      if !Task.isCancelled { fire() }
    }
    return HookTimer { task.cancel() }
  }
}

public enum PermissionDecision: String, Sendable {
  case allowOnce = "allow-once"
  case allowAlways = "allow-always"
  case deny
}

enum PermissionBody {
  static let denyMessage = "The user denied this request in Wavi."

  /// The hook's stdout for a decision (`decisionBody`). Codex accepts only `behavior` (+ `message` on deny):
  /// `interrupt` and `updatedPermissions` fail closed there, and "allow always" is never offered for it (PRD §6.7).
  static func decision(_ decision: PermissionDecision, suggestions: [JSONValue], agent: HookAgent) -> String {
    var behavior: [(String, OrderedJSON)]
    switch (decision, agent) {
    case (.deny, .codex):
      behavior = [("behavior", .string("deny")), ("message", .string(denyMessage))]
    case (.deny, _):
      behavior = [("behavior", .string("deny")), ("message", .string(denyMessage)), ("interrupt", .bool(false))]
    case (.allowAlways, let agent) where agent != .codex && !suggestions.isEmpty:
      behavior = [("behavior", .string("allow")), ("updatedPermissions", .array(suggestions.map(ordered)))]
    default:
      behavior = [("behavior", .string("allow"))]
    }
    return wrap(.object(JSONObject(behavior)))
  }

  /// An AskUserQuestion answered outside the TUI (bridge.ts `answerQuestion`): allowed with the call's input plus
  /// `answers`, which maps each question's text to the chosen label (or what the user wrote).
  static func answers(input: [String: JSONValue], answers: [(String, String)]) -> String {
    guard case .object(var updated) = ordered(.object(input)) else { return "" }
    updated["answers"] = .object(JSONObject(answers.map { ($0.0, .string($0.1)) }))
    return wrap(.object(JSONObject([("behavior", .string("allow")), ("updatedInput", .object(updated))])))
  }

  static func wrap(_ decision: OrderedJSON) -> String {
    let output = JSONObject([("hookEventName", .string("PermissionRequest")), ("decision", decision)])
    return OrderedJSON.object(JSONObject([("hookSpecificOutput", .object(output))])).stringify()
  }

  /// A payload value back to JSON text. The pty daemon relays payloads as unordered JSON, so object keys come out in
  /// UTF-16 order: the same JSON as Electron's, byte for byte only where the agent's own keys were in that order.
  static func ordered(_ value: JSONValue) -> OrderedJSON {
    switch value {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let items): .array(items.map(ordered))
    case .object(let object):
      .object(
        JSONObject(
          object.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.map { ($0, ordered(object[$0]!)) }))
    }
  }
}

/// The holds of every session (`PermissionRegistry`).
@MainActor
final class PermissionHolds {
  struct Hold {
    var prompt: PermissionPrompt
    /// `permission_suggestions` from the request, returned as `updatedPermissions` on "allow always".
    var suggestions: [JSONValue]
    /// Whose hook this is; decides the shape of the decision JSON.
    var agent: HookAgent
    /// Completes the held reply with this body ("" = no opinion).
    var release: (String) -> Void
  }

  private struct Entry {
    var hold: Hold
    var timer: HookTimer
    /// Identifies the tool call, to match its PostToolUse.
    var toolKey: String
  }

  private var entries: [String: Entry] = [:]
  /// Insertion order, so a session's holds resolve in the order they came (a JS Map's iteration order).
  private var order: [String] = []
  private let scheduler: any HookScheduler
  private let timeoutMs: Int
  private let resolved: (PromptResolution) -> Void

  init(scheduler: any HookScheduler, timeoutMs: Int, resolved: @escaping (PromptResolution) -> Void) {
    self.scheduler = scheduler
    self.timeoutMs = timeoutMs
    self.resolved = resolved
  }

  /// Registers a hold. A still-pending older request of the same session is superseded.
  func add(_ hold: Hold) {
    resolveSession(hold.prompt.sessionId, by: .terminal)
    let id = hold.prompt.id
    let timer = scheduler.schedule(afterMs: timeoutMs) { [weak self] in self?.finish(id, body: "", by: .timeout) }
    entries[id] = Entry(hold: hold, timer: timer, toolKey: ToolCall.toolCallKey(hold.prompt.tool, hold.prompt.input))
    order.append(id)
  }

  func has(_ id: String) -> Bool { entries[id] != nil }

  var count: Int { entries.count }

  func sessionOf(_ id: String) -> String? { entries[id]?.hold.prompt.sessionId }

  /// Answers from the app. Unknown / already-resolved ids are ignored.
  func respond(_ id: String, _ decision: PermissionDecision) -> Bool {
    guard let entry = entries[id] else { return false }
    let body = PermissionBody.decision(decision, suggestions: entry.hold.suggestions, agent: entry.hold.agent)
    finish(id, body: body, by: .gui)
    return true
  }

  /// The agent's own UI answered or moved on. With `tool`, only the hold for that exact tool call is resolved
  /// (parallel tool calls must not release each other); otherwise every hold of the session.
  func resolveSession(
    _ sessionId: String, by: PromptResolution.By, tool: (name: String, input: [String: JSONValue])? = nil
  ) {
    let key = tool.map { ToolCall.toolCallKey($0.name, $0.input) }
    for id in order {
      guard let entry = entries[id], entry.hold.prompt.sessionId == sessionId else { continue }
      if let key, entry.toolKey != key { continue }
      finish(id, body: "", by: by)
    }
  }

  private func finish(_ id: String, body: String, by: PromptResolution.By) {
    guard let entry = entries.removeValue(forKey: id) else { return }
    order.removeAll { $0 == id }
    entry.timer.cancel()
    entry.hold.release(body)
    resolved(PromptResolution(id: id, sessionId: entry.hold.prompt.sessionId, by: by))
  }
}
