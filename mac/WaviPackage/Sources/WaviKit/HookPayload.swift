// Agent hook payloads cut down to what Wavi reads (PRD §6.8). Port of src/shared/hook-payload.ts (and
// todo-progress.ts's isTodoTool); Tests/WaviKitTests/Vectors/hook-payload.json holds its outputs. Only `tool_input` /
// `tool_response` (and Gemini's `details` input) are touched: every other field is small and read by name.

public enum HookPayload {
  /// Long enough for a plan (20 000 characters) and every one-line summary.
  public static let inputHeadChars = 20_000
  /// A Bash call's checks read the last 16 000 chars of its output.
  public static let responseTailChars = 16_000
  /// Codex puts `Exit code: N` first in a shell result.
  public static let responseHeadChars = 2_000
  /// Nothing reads a non-todo response's lists; a few items keep their shape.
  public static let responseArrayItems = 100

  static let tailOfInputChars = 2_000
  /// The marker is at most this long, so a clipped string is never clipped again.
  static let markerSlack = 32

  /// `head` + a marker carrying the original length + `tail` of a long string (lengths in UTF-16 units).
  public static func clipText(_ text: String, head: Int, tail: Int) -> String {
    let count = text.utf16.count
    if count <= head + tail + markerSlack { return text }
    return "\(text.jsSlice(0, head))…[\(count) chars]…\(text.jsSlice(count - tail))"
  }

  static func clipDeep(_ value: JSONValue, head: Int, tail: Int, maxItems: Int) -> JSONValue {
    switch value {
    case .string(let s): .string(clipText(s, head: head, tail: tail))
    case .array(let items):
      .array(items.prefix(maxItems).map { clipDeep($0, head: head, tail: tail, maxItems: maxItems) })
    case .object(let o): .object(o.mapValues { clipDeep($0, head: head, tail: tail, maxItems: maxItems) })
    default: value
    }
  }

  /// The `*** … File:` lines of an apply_patch body: all Codex's mapping reads.
  static func patchHeaders(_ patch: String) -> String {
    patch.jsSplit("\n").filter { $0.jsStarts(with: "*** ") }.joined(separator: "\n")
  }

  static func trimInput(_ tool: String, _ input: JSONValue) -> JSONValue {
    if isTodoTool(tool) { return input }
    if tool == "apply_patch" {
      if case .string(let s) = input { return .string(patchHeaders(s)) }
      if var o = input.object, case .string(let command)? = o["command"] {
        o["command"] = .string(patchHeaders(command))
        return .object(o)
      }
    }
    return clipDeep(input, head: inputHeadChars, tail: tailOfInputChars, maxItems: .max)
  }

  static func trimResponse(_ tool: String, _ response: JSONValue) -> JSONValue {
    if isTodoTool(tool) { return response }
    return clipDeep(response, head: responseHeadChars, tail: responseTailChars, maxItems: responseArrayItems)
  }

  /// The payload with its tool input and response clipped. Pure and idempotent; todo tools are kept whole.
  public static func trimHookPayload(_ payload: JSONValue) -> JSONValue {
    guard var out = payload.object else { return payload }
    let tool = out["tool_name"]?.string ?? ""
    if let input = out["tool_input"] { out["tool_input"] = trimInput(tool, input) }
    if let response = out["tool_response"] { out["tool_response"] = trimResponse(tool, response) }
    // Gemini's permission Notification names the call under `details` (tool_input, or args).
    if var details = out["details"]?.object, details["tool_input"] != nil || details["args"] != nil {
      let name = details["tool_name"]?.string ?? details["name"]?.string ?? ""
      if let input = details["tool_input"] { details["tool_input"] = trimInput(name, input) }
      if let args = details["args"] { details["args"] = trimInput(name, args) }
      out["details"] = .object(details)
    }
    return .object(out)
  }

  /// todo-progress.ts: the tools whose input and response are the session's todo list.
  public static func isTodoTool(_ tool: String) -> Bool {
    tool == "TaskCreate" || tool == "TaskUpdate" || tool == "TodoWrite"
  }
}
