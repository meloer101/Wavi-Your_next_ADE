// Pi's context figures (PRD F23, Figma 52G): `parsePiContextUsage` of src/shared/session-meta.ts, on the protocol's
// JSON. Replayed against Vectors/pi-rpc.json.

extension SessionMeta {
  /// `get_session_stats`'s `contextUsage` (Pi 0.84 docs/rpc.md): `{ tokens, contextWindow, percent }`, `tokens` null
  /// right after a compaction (nothing known: `.some(nil)`). Nil when there is no reading.
  public static func parsePiContextUsage(_ data: OrderedJSON?) -> ContextUsage?? {
    guard let usage = data?.object?["contextUsage"]?.object else { return nil }
    guard let size = piTokens(usage["contextWindow"]), size > 0 else { return nil }
    if usage["tokens"] == .null { return .some(nil) }
    // A session with no reply yet counts 0: nothing measured, as Claude and Codex say nothing before their first reply.
    guard let used = piTokens(usage["tokens"]), used != 0 else { return nil }
    let percent = piPercent(usage["percent"]) ?? Swift.min(100, JSCheck.round(used / size * 100))
    return .some(ContextUsage(percent: percent, usedTokens: used, windowTokens: size))
  }

  private static func piPercent(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite else { return nil }
    return Swift.min(100, Swift.max(0, JSCheck.round(n)))
  }

  private static func piTokens(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite, n >= 0 else { return nil }
    return JSCheck.round(n)
  }
}
