// Replays Vectors/check-commands.json (src/shared/check-commands.vectors.test.ts) against CheckCommands, and checks
// JSRegex on the JavaScript rules the vectors lean on. The file is read with OrderedJSON (OrderedVectors.swift) so outputs
// compare as the TS `JSON.stringify` text, key order included.
import Testing

@testable import WaviKit

private let splitCases = OrderedCase.list("check-commands", "splitShell")
private let nameCases = OrderedCase.list("check-commands", "kindOfName")
private let verdictCases = OrderedCase.list("check-commands", "outputVerdict")
private let runCases = OrderedCase.list("check-commands", "checkRunsOf")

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
  #expect(JSRegex(#"^b"#, multiline: true).test("a\u{2029}b") && !JSRegex(#"^b"#, multiline: true).test("a\u{0085}b"))
  #expect(!JSRegex(#"^b"#).test("a\nb") && JSRegex(#"a$"#, multiline: true).test("a\r\nb"))
  // Units, not graphemes: a combining mark after `e` does not hide it.
  #expect(JSRegex(#"^e"#).test("e\u{0301}"))
  // `i` folds ASCII only: the Kelvin sign and the long s stay themselves.
  #expect(JSRegex("build", ignoreCase: true).test("BUILD") && !JSRegex("k", ignoreCase: true).test("\u{212A}"))
  #expect(!JSRegex("s", ignoreCase: true).test("ſ"))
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

@Test func jsRegexCaptures() {
  // Expected values are what node 24 prints for the same `exec` / `matchAll` / `search` calls.
  #expect(JSRegex("(a)|b").exec("b") == ["b", nil])
  // ECMAScript clears a repeated group's captures on each iteration; a negative lookahead keeps none.
  #expect(JSRegex("(?:(a)|b)+").exec("ab") == ["ab", nil])
  #expect(JSRegex("(?!(a))b").exec("b") == ["b", nil])
  #expect(JSRegex("(?=(a))a").exec("a") == ["a", "a"])
  #expect(JSRegex("[a-c]+", ignoreCase: true).exec("xABCy") == ["ABC"])
  #expect(JSRegex(#"#(\d+)"#).execAll("#1 #22") == [["#1", "1"], ["#22", "22"]])
  #expect(JSRegex("b+").firstRange("abbc") == 1..<3)
}
