// TOML parsing as the TS app does it with smol-toml 1.9.1 (`parse` with its default options), for `.tr/settings.toml`
// (RepoScripts.swift): the same values, and the same error messages, lines and columns, since the settings sheet shows
// them. Replayed against Vectors/toml.json (src/shared/toml.vectors.test.ts). Works on UTF-16 units like the JS.
//
// Adapted from smol-toml (https://github.com/squirrelchat/smol-toml), dist/{parse,struct,extract,primitive,util,error,
// date}.js:
//
// Copyright (c) Squirrel Chat et al., All rights reserved.
// SPDX-License-Identifier: BSD-3-Clause
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// 1. Redistributions of source code must retain the above copyright notice, this
//    list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright notice,
//    this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
// 3. Neither the name of the copyright holder nor the names of its contributors
//    may be used to endorse or promote products derived from this software without
//    specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
// ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
// FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
// DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
// SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
// CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
// OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
// Known differences from the JS (each pinned by a vector):
// - Dates: smol-toml hands the date text to `new Date(...)`, which falls back to V8's lenient legacy parser for text
//   that is not ISO 8601 (`2024-01- 1`, an offset without a colon); here only the ISO form is a date, the rest is
//   `invalid date`.
// - Nesting: smol-toml allows 1000 levels of arrays and inline tables and any number of key parts; here `maxDepth`
//   levels in all, each table of a header or dotted key's path counted as one (`[a.b.c]` is 3 deep), since building
//   and freeing the tree recurses per level and a Swift concurrency thread's stack is 512 KB (a header of 30 000 parts
//   would crash the app on opening a repo). Past it: smol-toml's nesting error.

/// A TOML value as the JS has it: integers and floats are one number type (JS numbers), dates keep their kind.
public indirect enum TomlValue: Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case date(TomlDate)
  case array([TomlValue])
  case table(TomlTable)
}

/// A table's keys and values in the JS object's order: array-index keys ("0", "1", …) ascending first, then the rest
/// in the order they were defined.
public struct TomlTable: Sendable {
  public let entries: [(key: String, value: TomlValue)]

  /// The value of `key`, compared by UTF-16 units as JS property names are.
  public subscript(key: String) -> TomlValue? {
    entries.first { $0.key.utf16.elementsEqual(key.utf16) }?.value
  }
}

/// smol-toml's TomlDate: the kind, and the text its `toISOString()` gives.
public struct TomlDate: Sendable, Equatable {
  public enum Kind: String, Sendable {
    case offsetDateTime = "offset-datetime"
    case localDateTime = "local-datetime"
    case localDate = "local-date"
    case localTime = "local-time"
  }

  public let kind: Kind
  public let iso: String
}

/// smol-toml's TomlError.
public struct TomlError: Error, Sendable, Equatable {
  /// What is wrong, without the `Invalid TOML document: ` prefix.
  public let reason: String
  /// 1-based.
  public let line: Int
  /// 1-based, in UTF-16 units.
  public let column: Int
  /// The lines around the error with a caret under the column.
  public let codeblock: String

  /// The JS error's `message`.
  public var message: String { "Invalid TOML document: \(reason)\n\n\(codeblock)" }

  init(_ reason: String, _ text: [UInt16], _ ptr: Int) {
    self.reason = reason
    let before = text[0..<Swift.max(0, Swift.min(ptr, text.count))]
    let lines = Self.lines(before)
    line = lines.count
    column = lines[lines.count - 1].count + 1
    codeblock = Self.codeblock(text, line: line, column: column)
  }

  /// `string.split(/\r?\n/)`.
  static func lines(_ text: ArraySlice<UInt16>) -> [ArraySlice<UInt16>] {
    var out: [ArraySlice<UInt16>] = []
    var start = text.startIndex
    var i = text.startIndex
    while i < text.endIndex {
      if text[i] == 0x0A {
        let end = i > start && text[i - 1] == 0x0D ? i - 1 : i
        out.append(text[start..<end])
        start = i + 1
      }
      i += 1
    }
    out.append(text[start..<text.endIndex])
    return out
  }

  static func codeblock(_ text: [UInt16], line: Int, column: Int) -> String {
    let lines = Self.lines(text[...])
    var out = ""
    // `(Math.log10(line + 1) | 0) + 1`: the digits of line + 1.
    let numberLen = String(line + 1).count
    for i in (line - 1)...(line + 1) {
      guard i >= 1, i <= lines.count, !lines[i - 1].isEmpty else { continue }
      let number = String(i)
      out += number + String(repeating: " ", count: Swift.max(0, numberLen - number.count))
      out += ":  " + String(decoding: lines[i - 1], as: UTF16.self) + "\n"
      if i == line { out += String(repeating: " ", count: numberLen + column + 2) + "^\n" }
    }
    return out
  }
}

public enum Toml {
  /// Arrays, inline tables and key-path tables nested deeper than this are an error (smol-toml: 1000 for arrays and
  /// inline tables; see the file header).
  static let maxDepth = 100

  /// smol-toml's `parse(text)`: the document's root table, or the error the JS throws.
  public static func parse(_ text: String) throws(TomlError) -> TomlTable {
    var parser = TomlParser(Array(text.utf16))
    return try parser.document().value
  }
}

// MARK: - The parser's working values (reference types: the JS keeps references into the tree it builds)

private typealias Key = [UInt16]

private final class Table {
  var keys: [Key] = []
  var values: [Key: Node] = [:]

  func has(_ key: Key) -> Bool { values[key] != nil }

  subscript(key: Key) -> Node? {
    get { values[key] }
    set {
      if values.updateValue(newValue!, forKey: key) == nil { keys.append(key) }
    }
  }

  var value: TomlTable {
    let names = keys.map { String(decoding: $0, as: UTF16.self) }
    var indexed: [(UInt32, Int)] = []
    var rest: [Int] = []
    for (at, name) in names.enumerated() {
      if let index = JSONObject.arrayIndex(name) { indexed.append((index, at)) } else { rest.append(at) }
    }
    let order = indexed.sorted { $0.0 < $1.0 }.map(\.1) + rest
    return TomlTable(entries: order.map { (names[$0], values[keys[$0]]!.value) })
  }
}

private final class TableArray {
  var items: [Table] = []
}

private enum Node {
  case leaf(TomlValue)
  case array([Node])
  case table(Table)
  case tables(TableArray)

  var value: TomlValue {
    switch self {
    case .leaf(let v): v
    case .array(let items): .array(items.map(\.value))
    case .table(let t): .table(t.value)
    case .tables(let a): .array(a.items.map { .table($0.value) })
    }
  }
}

/// smol-toml's per-key bookkeeping (`meta`): how the key was defined.
private final class Meta {
  var t: Int
  var d = false
  var i = 0
  let c = MetaMap()
  init(_ t: Int) { self.t = t }
}

private final class MetaMap {
  var map: [Key: Meta] = [:]
}

private let dotted = 0
private let explicit = 1
private let arrayType = 2
private let arrayDotted = 3

/// `charCodeAt` past the end (NaN in the JS: every comparison is false).
private let none = -1

// MARK: - Parser

private struct TomlParser {
  let s: [UInt16]
  var p = 0
  var d = Toml.maxDepth

  init(_ s: [UInt16]) { self.s = s }

  /// `levels` more levels of nesting from here (a key path's tables), or smol-toml's nesting error.
  mutating func descend(_ levels: Int, at ptr: Int) throws(TomlError) {
    if levels > d { throw error("document contains excessively nested structures. aborting.", ptr) }
    d -= levels
  }

  func cc(_ i: Int) -> Int { i >= 0 && i < s.count ? Int(s[i]) : none }

  func error(_ message: String, _ ptr: Int? = nil) -> TomlError { TomlError(message, s, ptr ?? p) }

  /// `s.slice(start, end)`.
  func slice(_ start: Int, _ end: Int) -> ArraySlice<UInt16> {
    let a = Swift.max(0, Swift.min(start, s.count))
    let b = Swift.max(a, Swift.min(end, s.count))
    return s[a..<b]
  }

  // MARK: util.js

  mutating func skipComment() throws(TomlError) {
    while p < s.count {
      let c = Int(s[p])
      if c == 0x0A { break }
      if c == 0x0D && cc(p + 1) == 0x0A {
        p += 1
        break
      }
      if (c < 0x20 && c != 0x09) || c == 0x7F { throw error("control characters are not allowed in comments") }
      p += 1
    }
  }

  mutating func skipVoid(banNewLines: Bool = false, banComments: Bool = false) throws(TomlError) {
    var c = none
    while p < s.count {
      while p < s.count {
        c = Int(s[p])
        guard
          c == 0x20 || c == 0x09 || (!banNewLines && (c == 0x0A || (c == 0x0D && cc(p + 1) == 0x0A)))
        else { break }
        p += 1
      }
      if banComments || c != 0x23 { break }
      try skipComment()
    }
  }

  // MARK: parse.js

  /// `peekTable`: nil where the JS returns null (a redefinition).
  func peekTable(_ key: [Key], _ table: Table, _ meta: MetaMap, _ type: Int) -> (Key, Table, MetaMap)? {
    var t = table
    var m = meta
    var k: Key = []
    var hasOwn = false
    for i in 0..<key.count {
      if i > 0 {
        if hasOwn {
          switch t[k] {
          case .table(let next): t = next
          case .tables(let list):
            // Handled below once the meta says so; the JS keeps the array in `t` until then.
            guard let last = list.items.last else { return nil }
            t = last
          default: return nil
          }
        } else {
          let next = Table()
          t[k] = .table(next)
          t = next
        }
        guard let state = m.map[k] else { return nil }
        m = state.c
        if type == dotted && (state.t == explicit || state.t == arrayType) { return nil }
        if state.t == arrayType {
          guard let last = m.map[Array(String(state.i - 1).utf16)] else { return nil }
          m = last.c
        }
      }
      k = key[i]
      hasOwn = t.has(k)
      if hasOwn, let existing = m.map[k], existing.t == dotted, existing.d { return nil }
      if !hasOwn {
        m.map[k] = Meta(i < key.count - 1 && type == arrayType ? arrayDotted : type)
      }
    }
    guard var current = m.map[k] else { return nil }
    if current.t != type && !(type == explicit && current.t == arrayDotted) { return nil }
    if type == arrayType {
      let list: TableArray
      if !current.d {
        current.d = true
        list = TableArray()
        t[k] = .tables(list)
      } else if case .tables(let existing) = t[k] {
        list = existing
      } else {
        return nil
      }
      let next = Table()
      list.items.append(next)
      t = next
      let element = Meta(explicit)
      current.c.map[Array(String(current.i).utf16)] = element
      current.i += 1
      current = element
    }
    if current.d { return nil }
    current.d = true
    if type == explicit {
      if hasOwn {
        guard case .table(let next) = t[k] else { return nil }
        t = next
      } else {
        let next = Table()
        t[k] = .table(next)
        t = next
      }
    } else if type == dotted && hasOwn {
      return nil
    }
    return (k, t, current.c)
  }

  mutating func document() throws(TomlError) -> Table {
    let res = Table()
    let meta = MetaMap()
    var tbl = res
    var m = meta
    if cc(0) == 0xFEFF { p += 1 }
    try skipVoid()
    while p < s.count {
      if s[p] == 0x5B {
        p += 1
        let isTableArray = cc(p) == 0x5B
        if isTableArray { p += 1 }
        let tmp = p
        let k = try parseKey(end: 0x5D)
        if isTableArray {
          if cc(p) != 0x5D { throw error("expected end of table array declaration") }
          p += 1
        }
        // The header's tables (and the array of a table array) are the depth the key-values below start at.
        d = Toml.maxDepth
        try descend(k.count + (isTableArray ? 1 : 0), at: tmp)
        guard let peek = peekTable(k, res, meta, isTableArray ? arrayType : explicit) else {
          throw error("trying to redefine an already defined table or value", tmp)
        }
        m = peek.2
        tbl = peek.1
      } else {
        let tmp = p
        let k = try parseKey()
        try descend(k.count - 1, at: tmp)
        guard let peek = peekTable(k, tbl, m, dotted) else {
          throw error("trying to redefine an already defined table or value", tmp)
        }
        try skipVoid(banNewLines: true, banComments: true)
        let v = try extractValue(end: nil)
        d += k.count - 1
        peek.1[peek.0] = v
      }
      try skipVoid(banNewLines: true)
      if p < s.count {
        let c = Int(s[p])
        if c != 0x0A && (c != 0x0D || cc(p + 1) != 0x0A) {
          throw error("each key-value declaration must be followed by an end-of-line")
        }
      }
      try skipVoid()
    }
    return res
  }

  // MARK: struct.js

  mutating func parseKey(end: Int = 0x3D) throws(TomlError) -> [Key] {
    // 0: before the first character, 1: in a bare key, 2: after a key part.
    var state = 0
    var parsed: [Key] = []
    var sliceStart = 0
    let startPtr = p
    var c = cc(p)
    repeat {
      if c == end {
        if state == 0 { throw error("unexpected end of key") }
        if state == 1 { parsed.append(Array(slice(sliceStart, p))) }
        p += 1
        return parsed
      } else if c == 0x2E {
        if state == 0 { throw error("illegal empty bare key") }
        if state == 1 { parsed.append(Array(slice(sliceStart, p))) }
        state = 0
      } else if state == 0 && (c == 0x22 || c == 0x27) {
        if c == cc(p + 1) && c == cc(p + 2) {
          throw error("illegal quoted key: multiline strings are not allowed")
        }
        parsed.append(try parseString())
        state = 2
        p -= 1
      } else if c == 0x20 || c == 0x09 {
        if state == 1 {
          parsed.append(Array(slice(sliceStart, p)))
          state = 2
        }
      } else if state == 2
        || (c != none
          && ((c < 0x30 && c != 0x2D) || (c > 0x39 && c < 0x41) || (c > 0x5A && c < 0x61 && c != 0x5F) || c > 0x7A))
      {
        throw error("illegal character in key")
      } else if state == 0 {
        state = 1
        sliceStart = p
      }
      p += 1
      c = cc(p)
    } while c > 0
    throw error("incomplete key-value: cannot find end of key", startPtr)
  }

  mutating func parseInlineTable() throws(TomlError) -> Node {
    let startPtr = p
    p += 1
    let res = Table()
    var seen = Set<ObjectIdentifier>()
    while p < s.count {
      try skipVoid()
      if cc(p) == 0x7D {
        p += 1
        return .table(res)
      }
      var k: Key = []
      var t = res
      var hasOwn = false
      let errPtr = p
      let key = try parseKey()
      try descend(key.count - 1, at: errPtr)
      for i in 0..<key.count {
        if i > 0 {
          if hasOwn, case .table(let next) = t[k] {
            t = next
          } else {
            let next = Table()
            t[k] = .table(next)
            t = next
          }
        }
        k = key[i]
        hasOwn = t.has(k)
        if hasOwn {
          guard case .table(let existing) = t[k], !seen.contains(ObjectIdentifier(existing)) else {
            throw error("trying to redefine an already defined value", errPtr)
          }
        }
      }
      if hasOwn { throw error("trying to redefine an already defined value", errPtr) }
      try skipVoid(banNewLines: true, banComments: true)
      let value = try extractValue(end: 0x7D)
      d += key.count - 1
      t[k] = value
      if case .table(let assigned) = value { seen.insert(ObjectIdentifier(assigned)) }
      try skipVoid()
      let c = cc(p)
      p += 1
      if c == 0x7D { return .table(res) }
      if c != 0x2C { throw error("expected comma or end of structure", p - 1) }
    }
    throw error("unfinished table", startPtr)
  }

  mutating func parseArray() throws(TomlError) -> Node {
    let startPtr = p
    p += 1
    var res: [Node] = []
    while p < s.count {
      try skipVoid()
      if cc(p) == 0x5D {
        p += 1
        return .array(res)
      }
      res.append(try extractValue(end: 0x5D))
      try skipVoid()
      let c = cc(p)
      p += 1
      if c == 0x5D { return .array(res) }
      if c != 0x2C { throw error("expected comma or end of structure", p - 1) }
    }
    throw error("unfinished array", startPtr)
  }

  // MARK: primitive.js

  mutating func parseString() throws(TomlError) -> Key {
    let startPtr = p
    var c = cc(p)
    p += 1
    let first = c
    let isLiteral = c == 0x27
    let isMultiline = c == cc(p) && c == cc(p + 1)
    if isMultiline {
      p += 2
      c = cc(p)
      if c == 0x0A {
        p += 1
      } else if c == 0x0D && cc(p + 1) == 0x0A {
        p += 2
      }
    }
    var parsed: [UInt16] = []
    var sliceStart = p
    // 0: decoding, 1: after a backslash, 2: line-ending backslash before its newline, 3: after that newline.
    var state = 0
    while p < s.count {
      c = Int(s[p])
      if isMultiline && (c == 0x0A || (c == 0x0D && cc(p + 1) == 0x0A)) {
        state = state == 0 ? 0 : 3
      } else if (c < 0x20 && c != 0x09) || c == 0x7F {
        throw error("control characters are not allowed in strings")
      } else if (state == 0 || state == 3) && c == first
        && (!isMultiline || (cc(p + 1) == first && cc(p + 2) == first))
      {
        if isMultiline {
          if cc(p + 3) == first { p += 1 }
          if cc(p + 3) == first { p += 1 }
        }
        if state == 0 { parsed += slice(sliceStart, p) }
        p += isMultiline ? 3 : 1
        return parsed
      } else if state == 0 {
        if !isLiteral && c == 0x5C {
          parsed += slice(sliceStart, p)
          sliceStart = p
          state = 1
        }
      } else if state == 1 {
        if c == 0x78 || c == 0x75 || c == 0x55 {
          let errPtr = p - 1
          p += 1
          var value: Int32 = 0
          let count = c == 0x78 ? 2 : c == 0x75 ? 4 : 8
          for _ in 0..<count {
            let hex = cc(p)
            let digit: Int32 =
              hex >= 0x30 && hex <= 0x39
              ? Int32(hex - 0x30)
              : hex >= 0x41 && hex <= 0x46
                ? Int32(hex - 0x41 + 10) : hex >= 0x61 && hex <= 0x66 ? Int32(hex - 0x61 + 10) : -1
            if digit < 0 { throw error("invalid non-hex character in unicode escape") }
            value = (value &<< 4) | digit
            p += 1
          }
          // JS bitwise operators work on signed 32-bit integers: 0x8xxxxxxx and up are negative.
          guard value >= 0, value <= 0x10FFFF, !(value >= 0xD800 && value <= 0xDFFF),
            let scalar = Unicode.Scalar(UInt32(value))
          else { throw error("invalid unicode escape", errPtr) }
          parsed += String(scalar).utf16
          sliceStart = p
          p -= 1
          state = 0
        } else if isMultiline && (c == 0x20 || c == 0x09) {
          state = 2
        } else {
          switch c {
          case 0x62: parsed.append(0x08)
          case 0x74: parsed.append(0x09)
          case 0x6E: parsed.append(0x0A)
          case 0x66: parsed.append(0x0C)
          case 0x72: parsed.append(0x0D)
          case 0x65: parsed.append(0x1B)
          case 0x22: parsed.append(0x22)
          case 0x5C: parsed.append(0x5C)
          default: throw error("unrecognised escape sequence")
          }
          sliceStart = p + 1
          state = 0
        }
      } else if c != 0x20 && c != 0x09 {
        if state == 2 { throw error("invalid escape: only line-ending whitespace may be escaped", sliceStart) }
        state = !isLiteral && c == 0x5C ? 1 : 0
        sliceStart = p
      }
      p += 1
    }
    throw error("unfinished string", startPtr)
  }

  // MARK: extract.js

  static func isDigit(_ c: Int, base: Int = 10) -> Bool {
    base == 16
      ? (c > 0x2F && c < 0x3A) || (c > 0x40 && c < 0x47) || (c > 0x60 && c < 0x67)
      : (c > 0x2F && c < 0x30 + base)
  }

  static func isEndOfValue(_ c: Int, _ delim: Int?) -> Bool {
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || (delim != nil && (c == delim || c == 0x2C)) || c == 0x23
  }

  mutating func extractValue(end: Int?) throws(TomlError) -> Node {
    let errPtr = p
    let c = cc(p)
    if c == 0x5B || c == 0x7B {
      if d == 0 { throw error("document contains excessively nested structures. aborting.") }
      d -= 1
      let value = c == 0x5B ? try parseArray() : try parseInlineTable()
      d += 1
      return value
    }
    if c == 0x22 || c == 0x27 { return .leaf(.string(String(decoding: try parseString(), as: UTF16.self))) }
    if c == 0x74 {
      for expected in [0x72, 0x75, 0x65] {
        p += 1
        if cc(p) != expected { throw error("invalid value", errPtr) }
      }
      p += 1
      return .leaf(.bool(true))
    }
    if c == 0x66 {
      for expected in [0x61, 0x6C, 0x73, 0x65] {
        p += 1
        if cc(p) != expected { throw error("invalid value", errPtr) }
      }
      p += 1
      return .leaf(.bool(false))
    }
    if c == 0x2B || c == 0x2D {
      let start = p
      p += 1
      return .leaf(try parseNumber(start, cc(p), 0x2C - c, end))
    }
    if cc(p + 4) == 0x2D && cc(p + 7) == 0x2D { return .leaf(try parseDate(c, end)) }
    if cc(p + 2) == 0x3A { return .leaf(try parseTime(c, end)) }
    return .leaf(try parseNumber(p, c, 0, end))
  }

  /// States: 0 start, 1 integer, 2 after `.`, 3 fraction, 4 after `e`, 5 exponent, 6 exponent sign, 7 signed
  /// exponent; +11 after an underscore (odd states allow one, even states need a digit next).
  mutating func parseNumber(_ startPtr: Int, _ startChr: Int, _ sign: Int, _ endChr: Int?) throws(TomlError)
    -> TomlValue
  {
    var c = startChr
    var state = 0
    var hasUnderscores = false
    if c == 0x69 {
      p += 1
      guard cc(p) == 0x6E else { throw error("invalid value", startPtr) }
      p += 1
      guard cc(p) == 0x66 else { throw error("invalid value", startPtr) }
      p += 1
      return .number(sign < 0 ? -.infinity : .infinity)
    }
    if c == 0x6E {
      p += 1
      guard cc(p) == 0x61 else { throw error("invalid value", startPtr) }
      p += 1
      guard cc(p) == 0x6E else { throw error("invalid value", startPtr) }
      p += 1
      return .number(.nan)
    }
    if c == 0x30 {
      p += 1
      if p >= s.count { return .number(0) }
      c = cc(p)
      if Self.isEndOfValue(c, endChr) { return .number(0) }
      if sign == 0 {
        if c == 0x78 { return try parseIntegerBaseN(startPtr, 16, endChr) }
        if c == 0x62 { return try parseIntegerBaseN(startPtr, 2, endChr) }
        if c == 0x6F { return try parseIntegerBaseN(startPtr, 8, endChr) }
      }
      if c == 0x2E {
        state = 2
      } else if c == 0x65 || c == 0x45 {
        state = 4
      } else {
        throw error("illegal leading zero", startPtr)
      }
    } else if !Self.isDigit(c) {
      throw error("invalid value", startPtr)
    }
    while true {
      p += 1
      guard p < s.count else { break }
      c = cc(p)
      if Self.isEndOfValue(c, endChr) { break }
      if state == 0 { state = 1 }
      if c == 0x5F {
        if state & 1 == 0 { throw error("illegal underscore") }
        state += 11
        hasUnderscores = true
      } else if state == 1 && c == 0x2E {
        state = 2
      } else if (state == 1 || state == 3) && (c == 0x65 || c == 0x45) {
        state = 4
      } else if state == 4 && (c == 0x2B || c == 0x2D) {
        state = 6
      } else if !Self.isDigit(c) {
        throw error("illegal character in numeric literal")
      } else if state > 9 {
        state -= 11
      } else if state & 1 == 0 {
        state += 1
      }
    }
    if state == 0 { return .number(Double((startChr - 0x30) * (sign == 0 ? 1 : sign))) }
    if state & 1 == 0 { throw error("unfinished numeric value", startPtr) }
    var str = String(decoding: slice(startPtr, p), as: UTF16.self)
    if hasUnderscores { str = str.replacing("_", with: "") }
    if state > 1 { return .number(Double(str) ?? .nan) }
    return try parseInteger(str, 10, startPtr)
  }

  mutating func parseIntegerBaseN(_ startPtr: Int, _ base: Int, _ endChr: Int?) throws(TomlError) -> TomlValue {
    var underscore = 1
    while true {
      p += 1
      guard p < s.count else { break }
      let c = cc(p)
      if Self.isEndOfValue(c, endChr) { break }
      if c == 0x5F {
        if underscore & 1 != 0 { throw error("illegal underscore") }
        underscore = 3
      } else if !Self.isDigit(c, base: base) {
        throw error("illegal character in numeric literal")
      } else if underscore & 1 != 0 {
        underscore -= 1
      }
    }
    if underscore & 1 != 0 { throw error("unfinished numeric value") }
    var str = String(decoding: slice(startPtr + 2, p), as: UTF16.self)
    if underscore != 0 { str = str.replacing("_", with: "") }
    return try parseInteger(str, base, startPtr)
  }

  /// `parseInt(str, base)`, which must be a safe integer (|n| < 2^53).
  func parseInteger(_ str: String, _ base: Int, _ startPtr: Int) throws(TomlError) -> TomlValue {
    guard let value = Int64(str, radix: base), value.magnitude <= (1 << 53) - 1 else {
      throw error("integer value cannot be represented losslessly", startPtr)
    }
    return .number(Double(value))
  }

  mutating func parseDate(_ first: Int, _ endChr: Int?) throws(TomlError) -> TomlValue {
    let startPtr = p
    p += 1
    var digits = Self.isDigit(first)
    for _ in 0..<3 where digits {
      digits = Self.isDigit(cc(p))
      p += 1
    }
    if !digits {
      p = startPtr
      return try parseNumber(startPtr, first, 0, endChr)
    }
    p += 5
    let day = cc(p)
    p += 1
    if !Self.isDigit(day) { throw error("invalid date-time: date part is malformed", startPtr) }
    var unsafeSeparator = false
    var isDateOnly = p >= s.count
    if !isDateOnly {
      let c = cc(p)
      var notSpaceDigit = c != 0x20
      if !notSpaceDigit {
        unsafeSeparator = true
        notSpaceDigit = !Self.isDigit(cc(p + 1))
      }
      isDateOnly = notSpaceDigit && c != 0x54 && c != 0x74
    }
    if isDateOnly { return try readDate(slice(startPtr, p), 3, false, startPtr) }
    p += 3
    if cc(p) != 0x3A { throw error("invalid date-time: time part is malformed", startPtr) }
    p += 3
    if cc(p) == 0x3A { p += 3 }
    if cc(p) == 0x2E {
      repeat { p += 1 } while Self.isDigit(cc(p))
    }
    let c = cc(p)
    if c > 0 {
      if c == 0x5A || c == 0x7A {
        p += 1
        return try readDate(slice(startPtr, p), 1, unsafeSeparator, startPtr)
      }
      if c == 0x2B || c == 0x2D {
        p += 6
        return try readDate(slice(startPtr, p), 1, unsafeSeparator, startPtr)
      }
    }
    return try readDate(slice(startPtr, p), 2, unsafeSeparator, startPtr)
  }

  mutating func parseTime(_ first: Int, _ endChr: Int?) throws(TomlError) -> TomlValue {
    let start = p
    if !Self.isDigit(first) {
      // `!isDigit(c) || !isDigit(s.charCodeAt(++p))` stops before the `++p`, then `--p`: one before the value.
      p -= 1
      return try parseNumber(p, first, 0, endChr)
    }
    p += 1
    if !Self.isDigit(cc(p)) {
      p -= 1
      return try parseNumber(p, first, 0, endChr)
    }
    p += 4
    if cc(p) == 0x3A { p += 3 }
    if cc(p) == 0x2E {
      repeat { p += 1 } while Self.isDigit(cc(p))
    }
    return try readDate(slice(start, p), 4, false, start)
  }

  /// smol-toml's `readDate` with its default `useLegacyDate`: a TomlDate, which must be a valid date.
  func readDate(_ text: ArraySlice<UInt16>, _ type: Int, _ unsafeDelim: Bool, _ errPtr: Int) throws(TomlError)
    -> TomlValue
  {
    guard let date = TomlDateText.read(Array(text), type: type, unsafeDelim: unsafeDelim) else {
      throw error("invalid date", errPtr)
    }
    return .date(date)
  }
}

// MARK: - date.js

/// smol-toml's TomlDate built from the parser's text: what `new Date(text)` accepts as ISO 8601 (the date text
/// after TomlDate's own changes), and `toISOString()` of the result.
private enum TomlDateText {
  /// type 1: offset date-time, 2: local date-time, 3: local date, 4: local time.
  static func read(_ text: [UInt16], type: Int, unsafeDelim: Bool) -> TomlDate? {
    var date = text
    var offset: [UInt16]? = Array("Z".utf16)
    if type < 3 {
      if type == 2 {
        offset = nil
        date += [0x5A]
      } else if let last = date.last, last != 0x5A && last != 0x7A {
        offset = Array(date.suffix(6))
      }
      if unsafeDelim, date.count > 10 { date[10] = 0x54 }
    } else if type == 4 {
      date = Array("0000-01-01T".utf16) + date + [0x5A]
    }
    guard let parsed = ISO(date) else { return nil }
    // `+date.slice(11, 13) > 23`: no rolled-over hours (the ISO form already has two digits there).
    if parsed.hasTime && parsed.hour > 23 { return nil }
    let kind: TomlDate.Kind =
      switch type {
      case 1: .offsetDateTime
      case 2: .localDateTime
      case 3: .localDate
      default: .localTime
      }
    // toISOString: the date as written, a day past the month's end carried into the next month (what Date does).
    var year = parsed.year
    var month = parsed.month
    var day = parsed.day
    let length = daysIn(month: month, year: year)
    if day > length {
      day -= length
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
    let ymd = pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2)
    let hms = pad(parsed.hour, 2) + ":" + pad(parsed.minute, 2) + ":" + pad(parsed.second, 2) + "." + pad(parsed.ms, 3)
    let iso: String =
      switch kind {
      case .localDate: ymd
      case .localTime: hms
      case .localDateTime: ymd + "T" + hms
      case .offsetDateTime:
        ymd + "T" + hms + (offset.map { $0 == Array("Z".utf16) ? "Z" : String(decoding: $0, as: UTF16.self) } ?? "Z")
      }
    return TomlDate(kind: kind, iso: iso)
  }

  struct ISO {
    var year = 0
    var month = 1
    var day = 1
    var hasTime = false
    var hour = 0
    var minute = 0
    var second = 0
    var ms = 0

    /// `YYYY-MM-DD`, or `YYYY-MM-DDTHH:mm[:ss[.f…]](Z|±HH:mm)` (T and Z in either case), in range.
    init?(_ u: [UInt16]) {
      var i = 0
      func number(_ count: Int) -> Int? {
        guard i + count <= u.count else { return nil }
        var value = 0
        for unit in u[i..<i + count] {
          guard unit >= 0x30 && unit <= 0x39 else { return nil }
          value = value * 10 + Int(unit - 0x30)
        }
        i += count
        return value
      }
      func take(_ unit: UInt16) -> Bool {
        guard i < u.count, u[i] == unit else { return false }
        i += 1
        return true
      }
      guard let year = number(4), take(0x2D), let month = number(2), take(0x2D), let day = number(2) else {
        return nil
      }
      guard (1...12).contains(month), (1...31).contains(day) else { return nil }
      self.year = year
      self.month = month
      self.day = day
      if i == u.count { return }
      guard take(0x54) || take(0x74), let hour = number(2), take(0x3A), let minute = number(2) else { return nil }
      hasTime = true
      if take(0x3A) {
        guard let second = number(2) else { return nil }
        self.second = second
        if take(0x2E) {
          let start = i
          while i < u.count, u[i] >= 0x30 && u[i] <= 0x39 { i += 1 }
          guard i > start else { return nil }
          let digits = u[start..<Swift.min(i, start + 3)].map { Int($0 - 0x30) }
          ms = digits.enumerated().reduce(0) { $0 + $1.element * [100, 10, 1][$1.offset] }
        }
      }
      guard hour <= 23, minute <= 59, second <= 59 else { return nil }
      self.hour = hour
      self.minute = minute
      if take(0x5A) || take(0x7A) {
        // done
      } else if take(0x2B) || take(0x2D) {
        guard let tzHour = number(2), take(0x3A), let tzMinute = number(2), tzHour <= 23, tzMinute <= 59 else {
          return nil
        }
      } else {
        return nil
      }
      guard i == u.count else { return nil }
    }
  }

  static func daysIn(month: Int, year: Int) -> Int {
    switch month {
    case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
    case 4, 6, 9, 11: 30
    default: 31
    }
  }

  static func pad(_ value: Int, _ width: Int) -> String {
    let text = String(value)
    return String(repeating: "0", count: Swift.max(0, width - text.count)) + text
  }
}
