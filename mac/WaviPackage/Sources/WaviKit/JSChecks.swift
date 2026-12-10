// The value checks the TS sanitizers repeat (`isText`, `isTime`, `Number.isInteger`, `Math.round`, the ASCII-class
// regular expressions), with JavaScript's semantics: lengths in UTF-16 units, `$` only at the very end.

enum JSCheck {
  /// `typeof v === 'string' && v.length <= max && !v.includes('\0')`.
  static func text(_ value: OrderedJSON?, max: Int = 4096) -> String? {
    guard let s = value?.string, s.utf16.count <= max, !s.utf16.contains(0) else { return nil }
    return s
  }

  /// `typeof v === 'number' && Number.isFinite(v) && v >= 0`.
  static func time(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite, n >= 0 else { return nil }
    return n
  }

  /// `typeof v === 'number' && Number.isFinite(v)`.
  static func finite(_ value: OrderedJSON?) -> Double? {
    guard let n = value?.number, n.isFinite else { return nil }
    return n
  }

  /// `Number.isInteger(v)`.
  static func isInteger(_ value: Double) -> Bool { value.isFinite && value.rounded(.towardZero) == value }

  /// `Math.round`: halves go up, towards +∞.
  static func round(_ value: Double) -> Double {
    let down = value.rounded(.down)
    return value - down >= 0.5 ? down + 1 : down
  }

  /// `x === true`.
  static func isTrue(_ value: OrderedJSON?) -> Bool { value == .bool(true) }

  /// A string matching `^[first][rest]{0,maxRest}$` where both classes are ASCII.
  static func matches(
    _ s: String, first: (UInt16) -> Bool, rest: (UInt16) -> Bool, maxRest: Int
  ) -> Bool {
    let units = Array(s.utf16)
    guard let head = units.first, first(head), units.count - 1 <= maxRest else { return false }
    return units.dropFirst().allSatisfy(rest)
  }

  /// A string matching `^[chars]{min,max}$` for an ASCII class.
  static func matches(_ s: String, all: (UInt16) -> Bool, min: Int, max: Int) -> Bool {
    let units = s.utf16
    return units.count >= min && units.count <= max && units.allSatisfy(all)
  }

  static func isAlnum(_ u: UInt16) -> Bool {
    (0x30...0x39).contains(u) || (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u)
  }

  static func isLowerOrDigit(_ u: UInt16) -> Bool { (0x30...0x39).contains(u) || (0x61...0x7A).contains(u) }

  static func isDigit(_ u: UInt16) -> Bool { (0x30...0x39).contains(u) }

  /// `[A-Za-z0-9]` plus the ASCII characters in `extra`.
  static func alnum(or extra: String) -> (UInt16) -> Bool {
    let set = Set(extra.utf16)
    return { isAlnum($0) || set.contains($0) }
  }

  /// The model / effort ids a command line and the workspace file take: `^[A-Za-z0-9][A-Za-z0-9._:@/[\]-]{0,79}$`.
  static func isModelName(_ s: String) -> Bool {
    matches(s, first: isAlnum, rest: alnum(or: "._:@/[]-"), maxRest: 79)
  }
}

// JavaScript's `startsWith` / `endsWith` / `includes` / `split` compare UTF-16 units; Swift's String methods compare
// grapheme clusters (a combining mark joins the character before it), so the checks go through these.
extension String {
  public func jsStarts(with prefix: String) -> Bool { utf16.starts(with: prefix.utf16) }

  public func jsEnds(with suffix: String) -> Bool { utf16.reversed().starts(with: suffix.utf16.reversed()) }

  public func jsIncludes(_ part: String) -> Bool {
    let units = Array(utf16)
    let needle = Array(part.utf16)
    guard !needle.isEmpty else { return true }
    guard units.count >= needle.count else { return false }
    return (0...(units.count - needle.count)).contains { units[$0..<$0 + needle.count].elementsEqual(needle) }
  }

  /// `split(separator)` for a one-unit separator, empty pieces kept.
  public func jsSplit(_ separator: Character) -> [String] {
    let unit = separator.utf16.first!
    return utf16.split(separator: unit, omittingEmptySubsequences: false).map { JSText.string($0) }
  }

  /// The UTF-16 units after the first `count`.
  public func jsDropFirst(_ count: Int) -> String { JSText.string(utf16.dropFirst(count)) }
}

// The git parsers' string reads (GitLog, WorktreeFiles, GitMerge, GitWorktrees), in UTF-16 units like JavaScript's.
extension String {
  /// `a === b`: the same UTF-16 units. Swift's `==` is canonical equivalence (an NFC and an NFD spelling are equal).
  public func jsEquals(_ other: String) -> Bool { utf16.elementsEqual(other.utf16) }

  /// A dictionary or set key that compares like `jsEquals` (a JavaScript Map / Set / object key).
  public var jsKey: [UInt16] { Array(utf16) }

  /// `s[0]`: the first UTF-16 unit.
  var jsFirstUnit: UInt16? { utf16.first }

  /// `indexOf(part, from)`; nil for -1.
  func jsIndex(of part: String, from start: Int = 0) -> Int? {
    let units = Array(utf16)
    let needle = Array(part.utf16)
    let from = Swift.max(0, start)
    guard units.count >= needle.count, from <= units.count - needle.count else { return nil }
    return (from...(units.count - needle.count)).first { units[$0..<$0 + needle.count].elementsEqual(needle) }
  }

  /// `lastIndexOf(unit)` for a one-unit string; nil for -1.
  func jsLastIndex(of unit: UInt16) -> Int? {
    let units = Array(utf16)
    return units.lastIndex(of: unit)
  }

  /// `trimEnd()` (also `replace(/\s+$/, '')`).
  var jsTrimmedEnd: String {
    let units = Array(utf16)
    guard let last = units.lastIndex(where: { !JSText.isWhitespace($0) }) else { return "" }
    return last == units.count - 1 ? self : JSText.string(units[...last])
  }

  /// `a < b` on strings: UTF-16 units compared in order. Swift's `<` compares normalized scalars instead.
  public func jsPrecedes(_ other: String) -> Bool { utf16.lexicographicallyPrecedes(other.utf16) }

  /// `replace(/^prefix/, '')`.
  public func jsDroppingPrefix(_ prefix: String) -> String {
    jsStarts(with: prefix) ? jsDropFirst(prefix.utf16.count) : self
  }
}

/// JavaScript's number parsing where a port reads numbers out of text (JSNumber is in OrderedJSON.swift).
extension JSNumber {
  /// `Number(text)`: whitespace trimmed, '' is 0, decimal with an exponent, `Infinity`, `0x` / `0o` / `0b`; NaN for
  /// anything else.
  static func parse(_ text: String) -> Double {
    let units = Array(JSText.trim(ArraySlice(text.utf16)))
    if units.isEmpty { return 0 }
    guard units.allSatisfy({ $0 < 0x80 }) else { return .nan }
    if units.count > 2, units[0] == 0x30 {
      let radix: Double? =
        switch units[1] {
        case 0x78, 0x58: 16
        case 0x6F, 0x4F: 8
        case 0x62, 0x42: 2
        default: nil
        }
      if let radix {
        var value = 0.0
        for unit in units[2...] {
          guard let digit = hexDigit(unit), Double(digit) < radix else { return .nan }
          value = value * radix + Double(digit)
        }
        return value
      }
    }
    var i = 0
    var sign = 1.0
    if units[0] == 0x2B || units[0] == 0x2D {
      sign = units[0] == 0x2D ? -1 : 1
      i = 1
    }
    if units[i...].elementsEqual("Infinity".utf16) { return sign * .infinity }
    let start = i
    while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
    var digits = i - start
    if i < units.count, units[i] == 0x2E {
      i += 1
      let fraction = i
      while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
      digits += i - fraction
    }
    guard digits > 0 else { return .nan }
    if i < units.count, units[i] == 0x65 || units[i] == 0x45 {
      i += 1
      if i < units.count, units[i] == 0x2B || units[i] == 0x2D { i += 1 }
      let exponent = i
      while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
      guard i > exponent else { return .nan }
    }
    guard i == units.count else { return .nan }
    // `1.` and `1.e5` are numbers in JavaScript: leave a dot without digits after it out of the text Swift parses.
    var literal = units
    if let dot = literal.firstIndex(of: 0x2E), dot + 1 == literal.count || !JSCheck.isDigit(literal[dot + 1]) {
      literal.remove(at: dot)
    }
    return Double(String(decoding: literal, as: UTF16.self)) ?? .nan
  }

  /// `parseInt(text, 10)`: leading whitespace skipped, a sign, then the digits up to the first other character; NaN
  /// without digits.
  static func parseInt(_ text: String) -> Double {
    let units = Array(text.utf16)
    var i = units.firstIndex { !JSText.isWhitespace($0) } ?? units.count
    var sign = 1.0
    if i < units.count, units[i] == 0x2B || units[i] == 0x2D {
      sign = units[i] == 0x2D ? -1 : 1
      i += 1
    }
    let start = i
    while i < units.count, JSCheck.isDigit(units[i]) { i += 1 }
    guard i > start else { return .nan }
    return sign * (Double(String(decoding: units[start..<i], as: UTF16.self)) ?? .nan)
  }

  /// `x || 0` on a number, as an Int: NaN and -0 are 0; fractions are cut toward zero and the rest clamped to Int's
  /// range (the TS keeps them; git prints whole numbers).
  static func intOrZero(_ value: Double) -> Int {
    guard value.isFinite else { return value.isNaN ? 0 : value > 0 ? .max : .min }
    if value >= 9.2e18 { return .max }
    if value <= -9.2e18 { return .min }
    return Int(value)
  }

  /// `Number(digits)` for a run of ASCII digits the caller matched, as an Int (clamped like `intOrZero`).
  static func digits(_ text: some StringProtocol) -> Int { intOrZero(Double(String(text)) ?? 0) }

  static func hexDigit(_ unit: UInt16) -> Int? {
    switch unit {
    case 0x30...0x39: Int(unit - 0x30)
    case 0x61...0x66: Int(unit - 0x61 + 10)
    case 0x41...0x46: Int(unit - 0x41 + 10)
    default: nil
    }
  }
}
