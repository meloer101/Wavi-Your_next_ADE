// JavaScript's string rules where the TS reference depends on them: `\s` / `trim()` whitespace and lengths counted in
// UTF-16 code units. Every JavaScript whitespace character is in the BMP, so working on UTF-16 units is exact.

enum JSText {
  /// JavaScript's WhiteSpace and LineTerminator (`\s`, `String.prototype.trim`).
  static func isWhitespace(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
      0xFEFF:
      true
    default:
      false
    }
  }

  static func trim(_ units: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    guard let first = units.firstIndex(where: { !isWhitespace($0) }),
      let last = units.lastIndex(where: { !isWhitespace($0) })
    else { return [] }
    return units[first...last]
  }

  static func trim(_ text: String) -> String {
    string(trim(ArraySlice(text.utf16)))
  }

  /// `text.replace(/\s+/g, ' ').trim()`.
  static func collapseWhitespace(_ units: some Sequence<UInt16>) -> [UInt16] {
    var out: [UInt16] = []
    var inRun = false
    for unit in units {
      if isWhitespace(unit) {
        if !inRun { out.append(0x20) }
        inRun = true
      } else {
        out.append(unit)
        inRun = false
      }
    }
    return Array(trim(ArraySlice(out)))
  }

  /// A lone surrogate (a cut inside a pair) becomes U+FFFD, where JavaScript would keep it.
  static func string(_ units: some Collection<UInt16>) -> String {
    String(decoding: units, as: UTF16.self)
  }
}

extension String {
  /// `String.prototype.trim()`: JavaScript's whitespace and line terminators off both ends.
  public var jsTrimmed: String { JSText.trim(self) }
}
