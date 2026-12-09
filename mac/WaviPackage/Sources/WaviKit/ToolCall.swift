// Which tool call a hook is about. Port of src/shared/tool-call.ts; Tests/WaviKitTests/Vectors/session-state-machine.json
// holds its outputs. A PermissionRequest has no `tool_use_id` (PRD §6.6), so a call is known by its tool name and input.

public enum ToolCall {
  /// Same tool + same input = same call: `<tool>:<cyrb53 of the input's sorted-key JSON, base 36>`.
  public static func toolCallKey(_ tool: String, _ input: [String: JSONValue]) -> String {
    "\(tool):\(hash53(stableStringify(.object(input))))"
  }

  /// JSON with object keys sorted by UTF-16 units, so the same input always gives the same text.
  static func stableStringify(_ value: JSONValue) -> String {
    switch value {
    case .array(let items): return "[\(items.map(stableStringify).joined(separator: ","))]"
    case .object(let o):
      let keys = o.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
      return
        "{\(keys.map { "\(OrderedJSON.string($0).stringify()):\(stableStringify(o[$0]!))" }.joined(separator: ","))}"
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let n): return OrderedJSON.number(n).stringify()
    case .string(let s): return OrderedJSON.string(s).stringify()
    }
  }

  /// cyrb53 over UTF-16 units, as `Math.imul` / `>>>` compute it.
  static func hash53(_ text: String) -> String {
    var h1: UInt32 = 0xdead_beef
    var h2: UInt32 = 0x41c6_ce57
    for unit in text.utf16 {
      h1 = (h1 ^ UInt32(unit)) &* 2_654_435_761
      h2 = (h2 ^ UInt32(unit)) &* 1_597_334_677
    }
    h1 = ((h1 ^ (h1 >> 16)) &* 2_246_822_507) ^ ((h2 ^ (h2 >> 13)) &* 3_266_489_909)
    h2 = ((h2 ^ (h2 >> 16)) &* 2_246_822_507) ^ ((h1 ^ (h1 >> 13)) &* 3_266_489_909)
    return String(UInt64(h2 & 2_097_151) * 4_294_967_296 + UInt64(h1), radix: 36)
  }
}
