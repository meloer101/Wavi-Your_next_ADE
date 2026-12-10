// How full a Codex GUI session's context window is, from `codex app-server`'s own figures (PRD F11 / F23, §6.6–§6.7).
// Port of `parseCodexThreadTokenUsage` and the Codex window arithmetic it uses (`codexCompactAt`,
// `codexContextPercent`) from src/shared/session-meta.ts. Replayed against Vectors/codex-app-server.json.

public enum CodexMeta {
  /// Tokens Codex keeps out of its "% context left" (its TUI's BASELINE_TOKENS: system prompt and tools), so our number
  /// matches the one the user sees in Codex.
  static let baselineTokens = 12_000.0
  /// Codex's default `effective_context_window_percent`: `model_context_window` is already this share of the model's.
  static let effectivePercent = 95.0
  /// Codex compacts by itself at this share of the model's raw window (unless `model_auto_compact_token_limit` is
  /// lower).
  static let autoCompactPercent = 90.0

  /// A finite non-negative JSON number, rounded as `Math.round` does.
  static func tokens(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite, n >= 0 else { return nil }
    return JSCheck.round(n)
  }

  /// Where Codex compacts by itself for a `model_context_window` of `size` (272k model: 258.4k usable, compacts at
  /// 244.8k).
  public static func compactAt(_ size: Double) -> Double {
    (((size * 100) / effectivePercent) * (autoCompactPercent / 100)).rounded(.down)
  }

  /// Codex's own "context used" figure for `used` tokens in a `size` window (100 − its "% left").
  public static func contextPercent(_ used: Double, _ size: Double) -> Double {
    if size <= baselineTokens { return 100 }
    let effective = size - baselineTokens
    let inWindow = Swift.max(0, used - baselineTokens)
    let left = Swift.min(100, Swift.max(0, ((effective - inWindow) / effective) * 100))
    return JSCheck.round(100 - left)
  }

  /// `codex app-server`'s `thread/tokenUsage/updated` params (0.167: `tokenUsage: { total, last, modelContextWindow }`,
  /// camelCase): the rollout's `token_count` in another spelling, read the same way. Nil when it does not say.
  public static func parseCodexThreadTokenUsage(_ params: OrderedJSON?) -> ContextUsage? {
    guard let usage = params?.object?["tokenUsage"]?.object, let size = tokens(usage["modelContextWindow"]), size > 0,
      let used = tokens(usage["last"]?.object?["totalTokens"])
    else { return nil }
    let compactsAt = compactAt(size)
    return ContextUsage(
      percent: contextPercent(used, size), usedTokens: used, windowTokens: size, compactAt: compactsAt,
      compactPercent: contextPercent(compactsAt, size))
  }
}
