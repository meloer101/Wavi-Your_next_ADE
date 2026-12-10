// How full a Claude GUI session's context window is (PRD F23, Figma 52G): the agent runs headless, without a statusLine,
// so its stream-json figures say it. Port of claudeStreamTokens, claudeStreamWindow and claudeStreamContext of
// src/shared/session-meta.ts; replayed against Vectors/claude-stream.json.

/// What one Claude reply put in the window.
public struct ClaudeStreamTokens: Hashable, Sendable {
  public var model: String?
  public var used: Double

  public init(model: String? = nil, used: Double) {
    self.model = model
    self.used = used
  }
}

extension SessionMeta {
  /// session-meta.ts's `tokens`: a finite, non-negative number, rounded.
  private static func streamTokens(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite, n >= 0 else { return nil }
    return JSCheck.round(n)
  }

  /// A `claude -p --output-format stream-json` `assistant` message (2.1.321): its `message.usage` is the window as that
  /// API call saw it (input + cache written + cache read, as the statusLine counts). Nil for a subagent's reply
  /// (`parent_tool_use_id`) or without usage.
  public static func claudeStreamTokens(_ message: OrderedJSON?) -> ClaudeStreamTokens? {
    guard let message = message?.object, message["type"] == .string("assistant") else { return nil }
    if let parent = message["parent_tool_use_id"], parent != .null { return nil }
    guard let body = message["message"]?.object, let usage = body["usage"]?.object else { return nil }
    let used =
      (streamTokens(usage["input_tokens"]) ?? 0) + (streamTokens(usage["cache_creation_input_tokens"]) ?? 0)
      + (streamTokens(usage["cache_read_input_tokens"]) ?? 0)
    if used == 0 { return nil }
    let model = body["model"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    return ClaudeStreamTokens(model: model, used: used)
  }

  /// The window size from a turn's `result`: `modelUsage[model].contextWindow` (2.1.321). With several models (a
  /// subagent on Haiku) only the reply's own counts; a result naming one model is the reply's, however a gateway
  /// spells it.
  public static func claudeStreamWindow(_ result: OrderedJSON?, model: String?) -> Double? {
    guard let usage = result?.object?["modelUsage"]?.object else { return nil }
    let named = model.flatMap { usage[$0] }.flatMap { $0 == .null ? nil : $0 }
    let entry = named ?? (usage.count == 1 ? usage.entries[0].value : nil)
    guard let size = streamTokens(entry?.object?["contextWindow"]), size > 0 else { return nil }
    return size
  }

  public static func claudeStreamContext(
    _ reply: ClaudeStreamTokens, windowTokens: Double, rule: AutoCompactRule = AutoCompactRule(enabled: true)
  ) -> ContextUsage {
    let compactAt = claudeCompactAt(windowTokens, rule: rule)
    return ContextUsage(
      percent: Swift.min(100, JSCheck.round((reply.used / windowTokens) * 100)), usedTokens: reply.used,
      windowTokens: windowTokens, compactAt: compactAt,
      compactPercent: compactAt.map { JSCheck.round(($0 / windowTokens) * 100) })
  }
}
