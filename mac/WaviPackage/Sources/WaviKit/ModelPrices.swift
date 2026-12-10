// "API 等价" on 设置 · 额度 (PRD F11), the port of src/shared/model-prices.ts: what a model's tokens would cost at the
// provider's API prices, not what a plan subscriber pays. The table is ModelPricesData.swift, written from the TS
// table (LiteLLM's, through scripts/update-model-prices.mjs) by src/shared/model-prices.vectors.test.ts.

/// USD per million tokens. Cache prices are absent when the provider names none; those tokens cost as input.
public struct ModelPrice: Hashable, Sendable {
  public var input: Double
  public var output: Double
  public var cacheRead: Double?
  public var cacheWrite: Double?
}

public enum ModelPrices {
  /// The price for a model id as the agents log it: exact, then without a `[…]` option suffix or a `-YYYYMMDD` date.
  public static func priceOf(_ model: String) -> ModelPrice? {
    let bare = JSText.trim(withoutOptionSuffix(model))
    return table[bare] ?? table[withoutDate(bare)]
  }

  /// USD for these tokens at API prices, or nil when the model has no known price.
  public static func apiCost(_ model: String, _ t: TokenSplit) -> Double? {
    guard let p = priceOf(model) else { return nil }
    return
      (t.input * p.input + t.output * p.output + t.cacheRead * (p.cacheRead ?? p.input)
      + t.cacheWrite * (p.cacheWrite ?? p.input)) / 1e6
  }

  /// `model.replace(/\[.*\]$/, '')`: from the first `[` after the last line break, when the id ends in `]`.
  static func withoutOptionSuffix(_ model: String) -> String {
    let units = Array(model.utf16)
    guard units.last == 0x5D else { return model }
    let lineStart = (units.lastIndex { [0x0A, 0x0D, 0x2028, 0x2029].contains($0) } ?? -1) + 1
    guard let open = units[lineStart...].firstIndex(of: 0x5B) else { return model }
    return JSText.string(units[..<open])
  }

  /// `bare.replace(/-\d{8}$/, '')`.
  static func withoutDate(_ bare: String) -> String {
    let units = Array(bare.utf16)
    guard units.count >= 9, units[units.count - 9] == 0x2D, units.suffix(8).allSatisfy(JSCheck.isDigit) else {
      return bare
    }
    return JSText.string(units.dropLast(9))
  }
}
