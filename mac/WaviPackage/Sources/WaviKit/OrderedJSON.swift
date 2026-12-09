// JSON with JavaScript's semantics, for the files the TS app reads and writes (PRD §6.21 「不变」: same format):
// `JSON.parse` (the last of repeated keys wins, at the first one's place) and `JSON.stringify` byte for byte (property
// order, escaping, `Number.prototype.toString`). Objects keep JavaScript's property order: array-index keys ascending
// first, then the rest in insertion order. Strings are Swift strings, so a lone surrogate (`"\ud800"`) reads as U+FFFD.
import Foundation

public enum OrderedJSON: Hashable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([OrderedJSON])
  case object(JSONObject)

  public subscript(key: String) -> OrderedJSON? {
    if case .object(let o) = self { return o[key] }
    return nil
  }

  public var string: String? {
    if case .string(let s) = self { return s }
    return nil
  }

  public var number: Double? {
    if case .number(let n) = self { return n }
    return nil
  }

  public var bool: Bool? {
    if case .bool(let b) = self { return b }
    return nil
  }

  public var array: [OrderedJSON]? {
    if case .array(let a) = self { return a }
    return nil
  }

  /// A non-array object (`typeof v === 'object' && v !== null && !Array.isArray(v)`).
  public var object: JSONObject? {
    if case .object(let o) = self { return o }
    return nil
  }
}

/// A JavaScript object's own properties, in JavaScript's order.
public struct JSONObject: Hashable, Sendable {
  public private(set) var keys: [String] = []
  /// Keyed by UTF-16 units: Swift's String equality would merge keys that differ only in Unicode normalization.
  private var values: [Key: OrderedJSON] = [:]

  private struct Key: Hashable, Sendable {
    let units: [UInt16]
    init(_ key: String) { units = Array(key.utf16) }
  }

  public init() {}

  public init(_ entries: [(String, OrderedJSON)]) {
    for (key, value) in entries { self[key] = value }
  }

  public subscript(key: String) -> OrderedJSON? {
    get { values[Key(key)] }
    set {
      guard let newValue else {
        if values.removeValue(forKey: Key(key)) != nil { keys.removeAll { Key($0) == Key(key) } }
        return
      }
      if values.updateValue(newValue, forKey: Key(key)) == nil { insertKey(key) }
    }
  }

  public var entries: [(key: String, value: OrderedJSON)] { keys.map { ($0, values[Key($0)]!) } }
  public var isEmpty: Bool { keys.isEmpty }
  public var count: Int { keys.count }

  private mutating func insertKey(_ key: String) {
    guard let index = Self.arrayIndex(key) else {
      keys.append(key)
      return
    }
    let at = keys.firstIndex { other in Self.arrayIndex(other).map { $0 > index } ?? true } ?? keys.count
    keys.insert(key, at: at)
  }

  /// A canonical array index ("0" … "4294967294"), which JavaScript lists before every other key.
  static func arrayIndex(_ key: String) -> UInt32? {
    guard let value = UInt32(key), value != UInt32.max, String(value) == key else { return nil }
    return value
  }
}

// MARK: - Building

extension OrderedJSON {
  /// An object from fields, leaving out the ones that are nil (an optional spread `...(x ? { k: x } : {})`).
  static func fields(_ entries: [(String, OrderedJSON?)]) -> OrderedJSON {
    var object = JSONObject()
    for (key, value) in entries { if let value { object[key] = value } }
    return .object(object)
  }

  static func strings(_ values: [String]) -> OrderedJSON { .array(values.map { .string($0) }) }
}

// MARK: - JSON.parse

extension OrderedJSON {
  /// `JSON.parse(text)`, or nil where it throws.
  public static func parse(_ text: String) -> OrderedJSON? {
    var parser = Parser(bytes: Array(text.utf8))
    return parser.document()
  }
}

private struct Parser {
  let bytes: [UInt8]
  var at = 0
  var depth = 0
  /// Deeper nesting is refused rather than run out of stack: parsing and writing recurse per level, and a 512 KB thread
  /// stack (Swift concurrency's) overflowed near 450 levels in a debug build. Wavi's files nest about 10 levels. Known
  /// difference: JSON.parse reads deeper nesting (vector "nesting past the Swift limit (129 levels)").
  static let maxDepth = 128

  init(bytes: [UInt8]) { self.bytes = bytes }

  mutating func document() -> OrderedJSON? {
    skipSpace()
    guard let value = value() else { return nil }
    skipSpace()
    return at == bytes.count ? value : nil
  }

  mutating func skipSpace() {
    while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
  }

  mutating func value() -> OrderedJSON? {
    guard at < bytes.count else { return nil }
    switch bytes[at] {
    case UInt8(ascii: "{"): return object()
    case UInt8(ascii: "["): return array()
    case UInt8(ascii: "\""): return string().map { .string($0) }
    case UInt8(ascii: "t"): return literal("true", .bool(true))
    case UInt8(ascii: "f"): return literal("false", .bool(false))
    case UInt8(ascii: "n"): return literal("null", .null)
    default: return number()
    }
  }

  mutating func literal(_ word: String, _ value: OrderedJSON) -> OrderedJSON? {
    let w = Array(word.utf8)
    guard at + w.count <= bytes.count, Array(bytes[at..<at + w.count]) == w else { return nil }
    at += w.count
    return value
  }

  mutating func object() -> OrderedJSON? {
    depth += 1
    defer { depth -= 1 }
    guard depth <= Self.maxDepth else { return nil }
    at += 1
    var object = JSONObject()
    skipSpace()
    if at < bytes.count, bytes[at] == UInt8(ascii: "}") {
      at += 1
      return .object(object)
    }
    while true {
      skipSpace()
      guard at < bytes.count, bytes[at] == UInt8(ascii: "\""), let key = string() else { return nil }
      skipSpace()
      guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { return nil }
      at += 1
      skipSpace()
      guard let value = value() else { return nil }
      object[key] = value
      skipSpace()
      guard at < bytes.count else { return nil }
      if bytes[at] == UInt8(ascii: ",") {
        at += 1
        continue
      }
      guard bytes[at] == UInt8(ascii: "}") else { return nil }
      at += 1
      return .object(object)
    }
  }

  mutating func array() -> OrderedJSON? {
    depth += 1
    defer { depth -= 1 }
    guard depth <= Self.maxDepth else { return nil }
    at += 1
    var items: [OrderedJSON] = []
    skipSpace()
    if at < bytes.count, bytes[at] == UInt8(ascii: "]") {
      at += 1
      return .array(items)
    }
    while true {
      skipSpace()
      guard let value = value() else { return nil }
      items.append(value)
      skipSpace()
      guard at < bytes.count else { return nil }
      if bytes[at] == UInt8(ascii: ",") {
        at += 1
        continue
      }
      guard bytes[at] == UInt8(ascii: "]") else { return nil }
      at += 1
      return .array(items)
    }
  }

  mutating func hex4() -> UInt16? {
    guard at + 4 <= bytes.count else { return nil }
    var value: UInt16 = 0
    for byte in bytes[at..<at + 4] {
      let digit: UInt8
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
      case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
      default: return nil
      }
      value = value << 4 | UInt16(digit)
    }
    at += 4
    return value
  }

  mutating func string() -> String? {
    at += 1
    var units: [UInt16] = []
    var runStart = at
    func flush(_ end: Int) {
      if end > runStart { units.append(contentsOf: String(decoding: bytes[runStart..<end], as: UTF8.self).utf16) }
    }
    while at < bytes.count {
      let byte = bytes[at]
      if byte == UInt8(ascii: "\"") {
        flush(at)
        at += 1
        return JSText.string(units)
      }
      if byte < 0x20 { return nil }
      if byte != UInt8(ascii: "\\") {
        at += 1
        continue
      }
      flush(at)
      at += 1
      guard at < bytes.count else { return nil }
      let escape = bytes[at]
      at += 1
      switch escape {
      case UInt8(ascii: "\""): units.append(0x22)
      case UInt8(ascii: "\\"): units.append(0x5C)
      case UInt8(ascii: "/"): units.append(0x2F)
      case UInt8(ascii: "b"): units.append(0x08)
      case UInt8(ascii: "f"): units.append(0x0C)
      case UInt8(ascii: "n"): units.append(0x0A)
      case UInt8(ascii: "r"): units.append(0x0D)
      case UInt8(ascii: "t"): units.append(0x09)
      case UInt8(ascii: "u"):
        guard let unit = hex4() else { return nil }
        units.append(unit)
      default: return nil
      }
      runStart = at
    }
    return nil
  }

  mutating func number() -> OrderedJSON? {
    let start = at
    func digits() -> Int {
      let from = at
      while at < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[at]) { at += 1 }
      return at - from
    }
    if at < bytes.count, bytes[at] == UInt8(ascii: "-") { at += 1 }
    guard at < bytes.count else { return nil }
    if bytes[at] == UInt8(ascii: "0") {
      at += 1
    } else if digits() == 0 {
      return nil
    }
    if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
      at += 1
      guard digits() > 0 else { return nil }
    }
    if at < bytes.count, bytes[at] == UInt8(ascii: "e") || bytes[at] == UInt8(ascii: "E") {
      at += 1
      if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
      guard digits() > 0 else { return nil }
    }
    let text = String(decoding: bytes[start..<at], as: UTF8.self)
    guard let value = Double(text) else { return nil }
    return .number(value)
  }
}

// MARK: - JSON.stringify

extension OrderedJSON {
  /// `JSON.stringify(value)`, or `JSON.stringify(value, null, indent)` with an indent of spaces.
  public func stringify(indent: Int = 0) -> String {
    var out = ""
    write(to: &out, indent: String(repeating: " ", count: indent), current: "")
    return out
  }

  private func write(to out: inout String, indent: String, current: String) {
    switch self {
    case .null: out += "null"
    case .bool(let b): out += b ? "true" : "false"
    case .number(let n): out += n.isFinite ? JSNumber.string(n) : "null"
    case .string(let s): Self.quote(s, into: &out)
    case .array(let items):
      if items.isEmpty {
        out += "[]"
        return
      }
      let inner = current + indent
      out += "["
      for (i, item) in items.enumerated() {
        if i > 0 { out += "," }
        if !indent.isEmpty { out += "\n" + inner }
        item.write(to: &out, indent: indent, current: inner)
      }
      if !indent.isEmpty { out += "\n" + current }
      out += "]"
    case .object(let object):
      if object.isEmpty {
        out += "{}"
        return
      }
      let inner = current + indent
      out += "{"
      for (i, entry) in object.entries.enumerated() {
        if i > 0 { out += "," }
        if !indent.isEmpty { out += "\n" + inner }
        Self.quote(entry.key, into: &out)
        out += indent.isEmpty ? ":" : ": "
        entry.value.write(to: &out, indent: indent, current: inner)
      }
      if !indent.isEmpty { out += "\n" + current }
      out += "}"
    }
  }

  private static func quote(_ text: String, into out: inout String) {
    out += "\""
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22: out += "\\\""
      case 0x5C: out += "\\\\"
      case 0x08: out += "\\b"
      case 0x0C: out += "\\f"
      case 0x0A: out += "\\n"
      case 0x0D: out += "\\r"
      case 0x09: out += "\\t"
      case 0..<0x20: out += "\\u00" + (scalar.value < 0x10 ? "0" : "") + String(scalar.value, radix: 16)
      default: out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
  }
}

/// JavaScript's `Number.prototype.toString()` for finite numbers: the shortest round-tripping digits (Swift's
/// `description` finds the same ones), laid out by ECMAScript's Number::toString.
enum JSNumber {
  static func string(_ value: Double) -> String {
    if value == 0 { return "0" }
    if value < 0 { return "-" + string(-value) }
    // Swift prints the shortest digits as `d.ddd`, `ddd.0` or `d.ddde±x`.
    let description = value.description
    let parts = description.split(separator: "e", maxSplits: 1)
    var exponent = parts.count == 2 ? Int(parts[1])! : 0
    let mantissa = parts[0]
    let dot = mantissa.firstIndex(of: ".")
    let whole = dot.map { mantissa[..<$0] } ?? mantissa[...]
    let fraction = dot.map { mantissa[mantissa.index(after: $0)...] } ?? ""
    var digits = Array(whole + fraction)
    exponent += whole.count
    while digits.first == "0" {
      digits.removeFirst()
      exponent -= 1
    }
    while digits.last == "0" { digits.removeLast() }
    let k = digits.count
    let n = exponent
    let d = String(digits)
    if k <= n && n <= 21 { return d + String(repeating: "0", count: n - k) }
    if 0 < n && n <= 21 { return String(digits[..<n]) + "." + String(digits[n...]) }
    if -6 < n && n <= 0 { return "0." + String(repeating: "0", count: -n) + d }
    let e = n - 1
    let sign = e < 0 ? "-" : "+"
    let head = k == 1 ? d : String(digits[0]) + "." + String(digits[1...])
    return head + "e" + sign + String(abs(e))
  }
}
