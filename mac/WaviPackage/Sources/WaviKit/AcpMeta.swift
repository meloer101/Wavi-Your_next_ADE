// How full an ACP agent's context window is: the port of `parseAcpUsageUpdate` in src/shared/session-meta.ts (the rest
// of that module is SessionMeta.swift). Replayed against Vectors/acp.json `usageUpdate`.

extension SessionMeta {
  /// An ACP `session/update` `usage_update` (stable in ACP v1 since 2026-06-05): `used` tokens of a `size` window.
  public static func parseAcpUsageUpdate(_ update: OrderedJSON?) -> ContextUsage? {
    guard let u = update?.object, u["sessionUpdate"]?.string == "usage_update" else { return nil }
    func tokens(_ value: OrderedJSON?) -> Double? {
      guard let n = value?.number, n.isFinite, n >= 0 else { return nil }
      return JSCheck.round(n)
    }
    guard let used = tokens(u["used"]), let size = tokens(u["size"]), size > 0 else { return nil }
    return ContextUsage(
      percent: Swift.min(100, JSCheck.round((used / size) * 100)), usedTokens: used, windowTokens: size)
  }
}
