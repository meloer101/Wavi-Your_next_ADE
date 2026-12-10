// Replays Vectors/toml.json (src/shared/toml.vectors.test.ts): smol-toml's `parse`, values and errors.
import Testing

@testable import WaviKit

private func caseName(_ value: JSONValue, _ index: Int) -> String { value["name"]?.string ?? "#\(index)" }

/// A parsed value in the vectors' tagged JSON (see the TS test's header).
private func tagged(_ value: TomlValue) -> JSONValue {
  switch value {
  case .string(let s): return .string(s)
  case .bool(let b): return .bool(b)
  case .number(let n):
    if n.isNaN { return .object(["number": .string("NaN")]) }
    if n.isInfinite { return .object(["number": .string(n > 0 ? "Infinity" : "-Infinity")]) }
    if n == 0 && n.sign == .minus { return .object(["number": .string("-0")]) }
    return .number(n)
  case .date(let d): return .object(["date": .string(d.iso), "kind": .string(d.kind.rawValue)])
  case .array(let items): return .array(items.map(tagged))
  case .table(let t): return tagged(t)
  }
}

private func tagged(_ table: TomlTable) -> JSONValue {
  .object(["table": .array(table.entries.map { .array([.string($0.key), tagged($0.value)]) })])
}

private func result(_ toml: String) -> Result<TomlTable, TomlError> {
  do {
    return .success(try Toml.parse(toml))
  } catch {
    return .failure(error)
  }
}

@Test(arguments: VectorCase.list("toml", "valid", name: caseName))
func validDocumentsParseAsInTheTS(_ v: VectorCase) throws {
  switch result(v.value["toml"]?.string ?? "") {
  case .success(let table): #expect(tagged(table) == v.value["out"]?["value"])
  case .failure(let error): Issue.record("unexpected error: \(error.message)")
  }
}

@Test(arguments: VectorCase.list("toml", "invalid", name: caseName))
func invalidDocumentsFailAsInTheTS(_ v: VectorCase) throws {
  let expected = v.value["out"]?["error"]
  switch result(v.value["toml"]?.string ?? "") {
  case .success(let table): Issue.record("parsed: \(tagged(table))")
  case .failure(let error):
    #expect(Double(error.line) == expected?["line"]?.number)
    #expect(Double(error.column) == expected?["column"]?.number)
    #expect(error.message == expected?["message"]?.string)
  }
}

/// The known differences: what Swift gives instead of the JS result in `out`.
@Test(arguments: VectorCase.list("toml", "divergent", name: caseName))
func divergentDocumentsGiveThePinnedSwiftResult(_ v: VectorCase) throws {
  let expected = v.value["swift"]?["error"]
  switch result(v.value["toml"]?.string ?? "") {
  case .success(let table): Issue.record("parsed: \(tagged(table))")
  case .failure(let error):
    #expect(Double(error.line) == expected?["line"]?.number)
    #expect(Double(error.column) == expected?["column"]?.number)
    #expect(error.reason == expected?["reason"]?.string)
  }
}

@Test func tableLookupComparesUTF16Units() throws {
  let table = try Toml.parse("\"e\u{301}\" = 1\n\"\u{e9}\" = 2")
  #expect(table.entries.count == 2)
  if case .number(let n) = table["\u{e9}"] { #expect(n == 2) } else { Issue.record("missing key") }
}

/// A hostile `.tr/settings.toml` (64 KB is enough for 30 000 key parts) is an error, not a stack overflow: every table
/// of a header or dotted key's path counts against `Toml.maxDepth` with the arrays and inline tables.
@Test func keyPathsDeeperThanTheLimitAreAnError() throws {
  let deep = Array(repeating: "a", count: 30_000).joined(separator: ".")
  for toml in ["[\(deep)]\n", "[[\(deep)]]\n", "\(deep) = 1\n", "x = { \(deep) = 1 }\n", "[a]\nb = { \(deep) = 1 }\n"] {
    guard case .failure(let error) = result(toml) else {
      Issue.record("parsed \(toml.prefix(20))")
      continue
    }
    #expect(error.reason == "document contains excessively nested structures. aborting.")
  }
  // Up to the limit in all: header, dotted key and inline table add up.
  let parts = { (n: Int) in Array(repeating: "a", count: n).joined(separator: ".") }
  #expect(throws: Never.self) { try Toml.parse("[\(parts(50))]\n\(parts(49)) = { b = 1 }\n") }
  #expect(throws: TomlError.self) { try Toml.parse("[\(parts(50))]\n\(parts(51)) = { b = 1 }\n") }
  #expect(throws: Never.self) { try Toml.parse("[\(parts(100))]\nb = 1\n[c]\n\(parts(100)) = 1\n") }
  #expect(throws: TomlError.self) { try Toml.parse("[\(parts(101))]\n") }
}
