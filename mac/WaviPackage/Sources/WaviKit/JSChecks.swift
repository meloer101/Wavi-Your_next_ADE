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
  func jsStarts(with prefix: String) -> Bool { utf16.starts(with: prefix.utf16) }

  func jsEnds(with suffix: String) -> Bool { utf16.reversed().starts(with: suffix.utf16.reversed()) }

  func jsIncludes(_ part: String) -> Bool {
    let units = Array(utf16)
    let needle = Array(part.utf16)
    guard !needle.isEmpty else { return true }
    guard units.count >= needle.count else { return false }
    return (0...(units.count - needle.count)).contains { units[$0..<$0 + needle.count].elementsEqual(needle) }
  }

  /// `split(separator)` for a one-unit separator, empty pieces kept.
  func jsSplit(_ separator: Character) -> [String] {
    let unit = separator.utf16.first!
    return utf16.split(separator: unit, omittingEmptySubsequences: false).map { JSText.string($0) }
  }

  /// The UTF-16 units after the first `count`.
  func jsDropFirst(_ count: Int) -> String { JSText.string(utf16.dropFirst(count)) }
}
