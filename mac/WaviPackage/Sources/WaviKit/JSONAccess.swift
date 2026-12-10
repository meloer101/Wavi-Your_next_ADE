// JavaScript's reads of an untyped value, for the ports that take raw JSON (hook payloads, agent events): `typeof`
// checks, truthy strings, and string slicing in UTF-16 units.

import Foundation

extension JSONValue {
  /// `JSON.parse` of a process's output: nil when it is not JSON.
  public static func parse(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
  }

  /// A plain object (`isRec`: not null, not an array).
  var object: [String: JSONValue]? {
    if case .object(let o) = self { return o }
    return nil
  }

  var array: [JSONValue]? {
    if case .array(let a) = self { return a }
    return nil
  }

  var number: Double? {
    if case .number(let n) = self { return n }
    return nil
  }

  var bool: Bool? {
    if case .bool(let b) = self { return b }
    return nil
  }

  /// `typeof v === 'string' && v.length > 0`: the TS `str()`.
  var nonEmptyString: String? {
    if case .string(let s) = self, !s.isEmpty { return s }
    return nil
  }

  /// An object of the entries whose value is not nil: a TS object literal with `...(x ? { k: x } : {})` spreads.
  static func fields(_ entries: [(String, JSONValue?)]) -> JSONValue {
    var out: [String: JSONValue] = [:]
    for (key, value) in entries { if let value { out[key] = value } }
    return .object(out)
  }
}

extension Optional where Wrapped == JSONValue {
  var nonEmptyString: String? { self?.nonEmptyString }

  /// JavaScript's `a ?? b`: a missing value and a present `null` both fall through to `other` (Swift's `??` would keep
  /// a present `.null`).
  func nullishOr(_ other: JSONValue?) -> JSONValue? {
    switch self {
    case nil, .null?: other
    default: self
    }
  }
}

extension String {
  public var jsLength: Int { utf16.count }

  /// `slice(start, end)`: UTF-16 units, a negative index counts from the end.
  public func jsSlice(_ start: Int, _ end: Int? = nil) -> String {
    let count = utf16.count
    func clamp(_ i: Int) -> Int { i < 0 ? Swift.max(0, count + i) : Swift.min(i, count) }
    let from = clamp(start)
    let to = clamp(end ?? count)
    guard from < to else { return "" }
    if from == 0 && to == count { return self }
    let units = utf16
    return JSText.string(
      units[units.index(units.startIndex, offsetBy: from)..<units.index(units.startIndex, offsetBy: to)])
  }

  /// `text.length > max ? text.slice(0, max - 1) + '…' : text`.
  func jsTruncated(_ max: Int) -> String { jsLength > max ? jsSlice(0, max - 1) + "…" : self }

  /// ASCII-only lowercase: what a case-insensitive JavaScript regular expression without `u` does for ASCII patterns.
  var asciiLowercased: String {
    String(decoding: utf16.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF16.self)
  }
}

extension JSONValue {
  /// `String(value)` for a value read out of JSON: numbers as JavaScript prints them, arrays joined with `,` (null
  /// elements empty), objects as `[object Object]`.
  var jsStringValue: String {
    switch self {
    case .null: "null"
    case .bool(let b): b ? "true" : "false"
    case .number(let n): n.isFinite ? JSNumber.string(n) : n.isNaN ? "NaN" : n > 0 ? "Infinity" : "-Infinity"
    case .string(let s): s
    case .array(let a): a.map { $0 == .null ? "" : $0.jsStringValue }.joined(separator: ",")
    case .object: "[object Object]"
    }
  }

  /// `typeof v === 'number' && Number.isSafeInteger(v)`.
  var safeInteger: Int? {
    guard let n = number, JSCheck.isInteger(n), abs(n) <= 9_007_199_254_740_991 else { return nil }
    return Int(n)
  }
}

extension Optional where Wrapped == JSONValue {
  /// `String(v ?? '')`: a missing value and a present null are ''.
  var jsStringOrEmpty: String {
    switch self {
    case nil, .null?: ""
    case .some(let value): value.jsStringValue
    }
  }
}
