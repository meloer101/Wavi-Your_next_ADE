// Agent hook payloads cut down to what Wavi reads, ported from src/shared/hook-payload.ts (PRD §6.8): a PostToolUse
// `tool_response` can be a whole file or megabytes of Bash output, and relayed whole it would hold up every terminal's
// output on the daemon socket. Only `tool_input` / `tool_response` (and Gemini's `details`) are touched. Lengths are
// UTF-16 units, as in JavaScript.
import WaviKit

/// Long enough for a plan (20 000 characters) and every one-line summary.
private let inputHeadChars = 20_000
/// A Bash call's checks read the last 16 000 chars of its output.
private let responseTailChars = 16_000
/// Codex puts `Exit code: N` first in a shell result.
private let responseHeadChars = 2_000
/// Nothing reads a non-todo response's lists; a few items keep their shape.
private let responseArrayItems = 100
private let tailOfInputChars = 2_000
/// The marker is at most this long, so a clipped string is never clipped again.
private let markerSlack = 32

private func isTodoTool(_ tool: String) -> Bool {
  tool == "TaskCreate" || tool == "TaskUpdate" || tool == "TodoWrite"
}

/// `head` + a marker carrying the original length + `tail` of a long string.
func clipText(_ text: String, head: Int, tail: Int) -> String {
  let units = text.utf16
  let count = units.count
  guard count > head + tail + markerSlack else { return text }
  let start = String(decoding: Array(units.prefix(head)), as: UTF16.self)
  let end = String(decoding: Array(units.suffix(tail)), as: UTF16.self)
  return "\(start)…[\(count) chars]…\(end)"
}

private func clipDeep(_ value: OrderedJSON, head: Int, tail: Int, maxItems: Int) -> OrderedJSON {
  switch value {
  case .string(let text): .string(clipText(text, head: head, tail: tail))
  case .array(let items):
    .array(items.prefix(maxItems).map { clipDeep($0, head: head, tail: tail, maxItems: maxItems) })
  case .object(let object):
    .object(JSONObject(object.entries.map { ($0.key, clipDeep($0.value, head: head, tail: tail, maxItems: maxItems)) }))
  default: value
  }
}

/// The `*** … File:` lines of an apply_patch body.
private func patchHeaders(_ patch: String) -> String {
  // By code unit, as JavaScript splits: "\r\n" is one Character to Swift.
  patch.components(separatedBy: "\n").filter { $0.hasPrefix("*** ") }.joined(separator: "\n")
}

private func trimInput(_ tool: String, _ input: OrderedJSON) -> OrderedJSON {
  if isTodoTool(tool) { return input }
  if tool == "apply_patch" {
    if case .string(let patch) = input { return .string(patchHeaders(patch)) }
    if var object = input.object, case .string(let command)? = object["command"] {
      object["command"] = .string(patchHeaders(command))
      return .object(object)
    }
  }
  return clipDeep(input, head: inputHeadChars, tail: tailOfInputChars, maxItems: .max)
}

private func trimResponse(_ tool: String, _ response: OrderedJSON) -> OrderedJSON {
  isTodoTool(tool)
    ? response : clipDeep(response, head: responseHeadChars, tail: responseTailChars, maxItems: responseArrayItems)
}

/// The payload with its tool input and response clipped (`trimHookPayload`). Todo tools are kept whole.
func trimHookPayload(_ payload: OrderedJSON) -> OrderedJSON {
  guard var object = payload.object else { return payload }
  let tool = object["tool_name"]?.string ?? ""
  if let input = object["tool_input"] { object["tool_input"] = trimInput(tool, input) }
  if let response = object["tool_response"] { object["tool_response"] = trimResponse(tool, response) }
  // Gemini's permission Notification names the call under `details` (tool_input, or args).
  if var details = object["details"]?.object, details["tool_input"] != nil || details["args"] != nil {
    let name = details["tool_name"]?.string ?? details["name"]?.string ?? ""
    if let input = details["tool_input"] { details["tool_input"] = trimInput(name, input) }
    if let args = details["args"] { details["args"] = trimInput(name, args) }
    object["details"] = .object(details)
  }
  return .object(object)
}

extension JSONValue {
  /// The same value for a wire message (object properties lose their order, which no reader depends on).
  init(_ value: OrderedJSON) {
    switch value {
    case .null: self = .null
    case .bool(let b): self = .bool(b)
    case .number(let n): self = .number(n)
    case .string(let s): self = .string(s)
    case .array(let items): self = .array(items.map(JSONValue.init))
    case .object(let object):
      self = .object(
        Dictionary(object.entries.map { ($0.key, JSONValue($0.value)) }, uniquingKeysWith: { _, last in last }))
    }
  }
}
