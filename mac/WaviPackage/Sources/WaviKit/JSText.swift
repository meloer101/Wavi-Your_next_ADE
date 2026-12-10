// JavaScript's string rules where the TS reference depends on them: `\s` / `trim()` whitespace and lengths counted in
// UTF-16 code units. Every JavaScript whitespace character is in the BMP, so working on UTF-16 units is exact.
import Foundation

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

  /// `encodeURIComponent`: UTF-8 bytes percent-encoded (upper-case hex), except ASCII letters, digits and
  /// `-_.!~*'()`. A Swift String holds no lone surrogate (on which JavaScript throws).
  public var jsEncodedURIComponent: String {
    var out = ""
    for byte in utf8 {
      let keep =
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
        || "-_.!~*'()".utf8.contains(byte)
      if keep {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else {
        let hex = Array("0123456789ABCDEF".unicodeScalars)
        out.unicodeScalars.append("%")
        out.unicodeScalars.append(hex[Int(byte >> 4)])
        out.unicodeScalars.append(hex[Int(byte & 0x0F)])
      }
    }
    return out
  }
}

/// A JavaScript regular expression (no `u` flag) run by ICU: `\s`, `\S`, `\d`, `.`, `^` and `$` are rewritten to their
/// JavaScript meaning, and `ignoreCase` matches ASCII letters only (JavaScript's non-Unicode case folding never maps a
/// non-ASCII character onto an ASCII one), by matching the pattern lower-cased against the text with its ASCII letters
/// lower-cased (the same length, so match ranges fall on the original text). Not supported: `\b`, `\w`, `\S` inside a
/// class, and `[` inside a class.
struct JSRegex: Sendable {
  /// JavaScript's `\s` as the inside of an ICU class.
  static let space =
    "\\t\\n\\x{0B}\\f\\r \\x{A0}\\x{1680}\\x{2000}-\\x{200A}\\x{2028}\\x{2029}\\x{202F}\\x{205F}\\x{3000}\\x{FEFF}"
  static let lineTerminators = "\\n\\r\\x{2028}\\x{2029}"

  let regex: NSRegularExpression
  let ignoreCase: Bool

  init(_ pattern: String, ignoreCase: Bool = false, multiline: Bool = false) {
    self.ignoreCase = ignoreCase
    let chars = Array(pattern)
    var out = ""
    var inClass = false
    var i = 0
    while i < chars.count {
      let c = chars[i]
      if c == "\\" {
        let n = chars[i + 1]
        switch n {
        case "s": out += inClass ? Self.space : "[\(Self.space)]"
        case "S":
          precondition(!inClass, "\\S inside a class")
          out += "[^\(Self.space)]"
        case "d": out += inClass ? "0-9" : "[0-9]"
        case "b", "B", "w", "W": preconditionFailure("\\\(n) is not supported")
        default: out += "\\\(n)"
        }
        i += 2
        continue
      }
      let lowered = ignoreCase ? Character(c.lowercased()) : c
      if inClass {
        precondition(c != "[", "[ inside a class")
        if c == "]" { inClass = false }
        out.append(lowered)
      } else {
        switch c {
        case "[":
          inClass = true
          out += "["
          if i + 1 < chars.count, chars[i + 1] == "^" {
            out += "^"
            i += 1
          }
        case ".": out += "[^\(Self.lineTerminators)]"
        case "^": out += multiline ? "(?:^|(?<=[\(Self.lineTerminators)]))" : "^"
        case "$": out += multiline ? "(?=[\(Self.lineTerminators)]|\\z)" : "\\z"
        default: out.append(lowered)
        }
      }
      i += 1
    }
    regex = try! NSRegularExpression(pattern: out)
  }

  private func subject(_ text: String) -> String { ignoreCase ? text.asciiLowercased : text }

  /// `regex.test(text)`.
  func test(_ text: String) -> Bool {
    let s = subject(text)
    return regex.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
  }

  /// `regex.exec(text)`: the whole match and its groups (nil for a group that took no part), read from `text`.
  func exec(_ text: String) -> [String?]? {
    let s = subject(text)
    guard let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) else { return nil }
    let original = text as NSString
    return (0..<match.numberOfRanges).map { i in
      let range = match.range(at: i)
      return range.location == NSNotFound ? nil : original.substring(with: range)
    }
  }

  /// The range of the first match, in UTF-16 units.
  func firstRange(_ text: String) -> NSRange? {
    let s = subject(text)
    return regex.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count))?.range
  }
}
