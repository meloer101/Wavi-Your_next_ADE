// Replays Vectors/check-commands.json (src/shared/check-commands.vectors.test.ts) against CheckCommands, and checks
// JSRegex on the JavaScript rules the vectors lean on. The file is read with OrderedJSON so outputs compare as the TS
// `JSON.stringify` text, key order included.
import Foundation
import Testing

@testable import WaviKit

/// One vector read with key order kept, named by `name` in the test report.
struct OrderedCase: Sendable, CustomTestStringConvertible {
  let name: String
  let value: OrderedJSON
  var testDescription: String { name }

  static func list(_ file: String, _ section: String, name: (OrderedJSON, Int) -> String) -> [OrderedCase] {
    guard let url = Bundle.module.url(forResource: file, withExtension: "json", subdirectory: "Vectors"),
      let data = try? Data(contentsOf: url), let json = OrderedJSON.parse(String(decoding: data, as: UTF8.self))
    else { fatalError("Vectors/\(file).json is missing or not JSON") }
    let items = json[section]?.array ?? []
    return items.enumerated().map { OrderedCase(name: name($1, $0), value: $1.expandingRuns) }
  }
}

extension OrderedJSON {
  /// The vector files store runs of 1000 or more of one UTF-16 unit as `⟦<count>×<unit>⟧`.
  var expandingRuns: OrderedJSON {
    switch self {
    case .string(let s): .string(JSONValue.expand(s))
    case .array(let a): .array(a.map(\.expandingRuns))
    case .object(let o): .object(JSONObject(o.entries.map { ($0.key, $0.value.expandingRuns) }))
    default: self
    }
  }
}

private func short(_ s: String?) -> String { String((s ?? "").prefix(60)) }

private let splitCases = OrderedCase.list("check-commands", "splitShell") { v, _ in short(v["command"]?.string) }
private let nameCases = OrderedCase.list("check-commands", "kindOfName") { v, _ in v["name"]?.string ?? "" }
private let verdictCases = OrderedCase.list("check-commands", "outputVerdict") { v, i in
  "\(i) \(v["kind"]?.string ?? ""): \(short(v["output"]?.string))"
}
private let runCases = OrderedCase.list("check-commands", "checkRunsOf") { v, i in "\(i) \(short(v["command"]?.string))"
}

@Test(arguments: splitCases)
func splitShell(_ c: OrderedCase) throws {
  let out = CheckCommands.splitShell(try #require(c.value["command"]?.string))
  let json = OrderedJSON.array(
    out.map {
      .object(JSONObject([("words", .strings($0.words)), ("op", $0.op.map { .string($0.rawValue) } ?? .null)]))
    })
  #expect(json.stringify() == c.value["out"]?.stringify())
}

@Test(arguments: nameCases)
func kindOfName(_ c: OrderedCase) throws {
  let out = CheckCommands.kindOfName(try #require(c.value["name"]?.string))
  #expect(out?.rawValue == c.value["out"]?.string)
}

@Test(arguments: verdictCases)
func outputVerdict(_ c: OrderedCase) throws {
  let kind = try #require(c.value["kind"]?.string.flatMap(CheckKind.init(rawValue:)))
  let out = CheckCommands.outputVerdict(kind, try #require(c.value["output"]?.string))
  #expect(out?.rawValue == c.value["out"]?.string)
}

@Test(arguments: runCases)
func checkRunsOf(_ c: OrderedCase) throws {
  let v = c.value
  let result = try #require(v["result"])
  let bash = BashResult(
    exitCode: result["exitCode"]?.number, output: try #require(result["output"]?.string),
    interrupted: result["interrupted"]?.bool ?? false)
  let table = v["scripts"]?.object
  let lookup: ScriptsLookup? = table.map { table in
    { dir in
      guard let scripts = table[dir]?.object else { return nil }
      var record = JSRecord<String>()
      for (key, body) in scripts.entries { record[key] = body.string }
      return record
    }
  }
  let runs = CheckCommands.checkRunsOf(
    try #require(v["command"]?.string), bash, at: try #require(v["at"]?.number), dir: try #require(v["dir"]?.string),
    scripts: lookup)
  #expect(OrderedJSON.array(runs.map(\.json)).stringify() == v["out"]?.stringify())
}

// MARK: - JSRegex

@Test func jsRegexFollowsJavaScript() {
  // `\s` is JavaScript's whitespace (NBSP, U+3000, BOM), not U+0085; `\d`, `\w` and `\b` are ASCII.
  #expect(JSRegex(#"^\s+$"#).test("\u{00A0}\u{3000}\u{FEFF}\u{2028}"))
  #expect(!JSRegex(#"\s"#).test("\u{0085}"))
  #expect(!JSRegex(#"\d"#).test("١"))
  #expect(JSRegex(#"a\b"#).test("aé") && !JSRegex(#"\w"#).test("é"))
  // `.` stops at \n, \r, U+2028, U+2029 only; `^` / `$` under m see the same four.
  #expect(JSRegex(#"a.b"#).test("a\u{0085}b") && !JSRegex(#"a.b"#).test("a\u{2028}b"))
  #expect(JSRegex(#"^b"#, flags: "m").test("a\u{2029}b") && !JSRegex(#"^b"#, flags: "m").test("a\u{0085}b"))
  #expect(!JSRegex(#"^b"#).test("a\nb") && JSRegex(#"a$"#, flags: "m").test("a\r\nb"))
  // Units, not graphemes: a combining mark after `e` does not hide it.
  #expect(JSRegex(#"^e"#).test("e\u{0301}"))
  // `i` folds ASCII only: the Kelvin sign and the long s stay themselves.
  #expect(JSRegex("build", flags: "i").test("BUILD") && !JSRegex("k", flags: "i").test("\u{212A}"))
  #expect(!JSRegex("s", flags: "i").test("ſ"))
  // Backtracking, lookaheads, alternation order, lazy and counted repeats, the empty-iteration rule.
  #expect(JSRegex(#"^a.*b$"#).firstMatch(Array("axbyb".utf16), from: 0) == 0..<5)
  #expect(JSRegex(#"a.*?b"#).firstMatch(Array("axbyb".utf16), from: 0) == 0..<3)
  #expect(JSRegex(#"x(?!y)"#).firstMatch(Array("xyxz".utf16), from: 0) == 2..<3)
  #expect(JSRegex(#"a|ab"#).firstMatch(Array("ab".utf16), from: 0) == 0..<1)
  #expect(JSRegex(#"a{2,3}"#).firstMatch(Array("aaaa".utf16), from: 0) == 0..<3)
  #expect(JSRegex(#"(a|)*b"#).test("aab"))
  #expect(JSRegex(#"x*"#).matches(Array("ab".utf16)) == [0..<0, 1..<1, 2..<2])
  // A long run of `.*` does not recurse per unit.
  let long = Array(String(repeating: "x", count: 200_000).utf16) + Array("!".utf16)
  #expect(JSRegex(#"^.*!"#).test(long))
  #expect(
    JSRegex(#"\x1b\[[0-9;?]*[A-Za-z]"#).removingMatches(Array("a\u{1B}[1;2mb\u{1B}[?25l".utf16)) == Array("ab".utf16))
}
