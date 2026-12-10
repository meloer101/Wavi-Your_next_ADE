// Replays Vectors/pty-validate.json (src/main/pty/validate.vectors.test.ts): every terminal request's payload rules
// and `assertCwdExists`.
import Testing

@testable import WaviKit

private func outcome<T>(_ run: () throws(PtyPayloadError) -> T, _ encode: (T) -> OrderedJSON) -> String {
  do {
    return OrderedJSON.object(JSONObject([("out", encode(try run()))])).stringify()
  } catch {
    return OrderedJSON.object(JSONObject([("error", .string(error.message))])).stringify()
  }
}

/// The case's expected `out` / `error`, as text.
private func expected(_ c: OrderedCase) -> String {
  if let error = c["error"] { return OrderedJSON.object(JSONObject([("error", error)])).stringify() }
  return OrderedJSON.object(JSONObject([("out", c["out"] ?? .null)])).stringify()
}

@Test func theLimitsMatchTheTS() {
  let vectors = OrderedVectors.load("pty-validate")
  #expect(vectors.object?["maxWriteChars"]?.number == Double(PtyValidate.maxWriteChars))
  #expect(vectors.object?["writeFrameChars"]?.number == Double(PtyValidate.writeFrameChars))
}

@Test(arguments: OrderedCase.list("pty-validate", "sessionIds"))
func sessionIdsMatchTheTS(_ c: OrderedCase) {
  #expect(
    outcome({ () throws(PtyPayloadError) in try PtyValidate.parseSessionId(c["in"]) }, { .string($0) }) == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "visible"))
func visibilityMatchesTheTS(_ c: OrderedCase) {
  #expect(
    outcome({ () throws(PtyPayloadError) in try PtyValidate.parseVisible(c["in"]) }, { .bool($0) }) == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "sizes"))
func sizesMatchTheTS(_ c: OrderedCase) {
  let got = outcome(
    { () throws(PtyPayloadError) in try PtyValidate.parseSize(c["cols"], c["rows"]) },
    { .object(JSONObject([("cols", .number(Double($0.cols))), ("rows", .number(Double($0.rows)))])) })
  #expect(got == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "acks"))
func acksMatchTheTS(_ c: OrderedCase) {
  #expect(
    outcome({ () throws(PtyPayloadError) in try PtyValidate.parseAckCount(c["in"]) }, { .number($0) }) == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "writes"))
func writesMatchTheTS(_ c: OrderedCase) {
  #expect(
    outcome({ () throws(PtyPayloadError) in try PtyValidate.parseWriteData(c["in"]) }, { .string($0) }) == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "longWrites"))
func longWritesMatchTheTS(_ c: OrderedCase) {
  let data = String(repeating: c["unit"]?.string ?? "", count: Int(c["count"]?.number ?? 0))
  let got = outcome(
    { () throws(PtyPayloadError) in try PtyValidate.parseWriteData(.string(data)) }, { .number(Double($0.utf16.count)) }
  )
  #expect(got == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "frames"))
func framesMatchTheTS(_ c: OrderedCase) {
  let frames = PtyValidate.writeFrames(c["data"]?.string ?? "", max: Int(c["max"]?.number ?? 0))
  #expect(OrderedJSON.array(frames.map(OrderedJSON.string)).stringify() == OrderedJSON.text(c["out"]))
}

@Test(arguments: OrderedCase.list("pty-validate", "spawns"))
func spawnOptionsMatchTheTS(_ c: OrderedCase) {
  #expect(outcome({ () throws(PtyPayloadError) in try PtyValidate.parseSpawnOptions(c["raw"]) }, \.json) == expected(c))
}

@Test(arguments: OrderedCase.list("pty-validate", "cwds"))
func cwdChecksMatchTheTS(_ c: OrderedCase) {
  let dirs: Set<String> = ["/work/app", "/Users/me", "/Users/me/code", "/Users/me/a b", "/"]
  let got = outcome(
    { () throws(PtyPayloadError) in
      try PtyValidate.assertCwdExists(c["cwd"]?.string ?? "", home: "/Users/me", exists: { dirs.contains($0) })
    }, { .string("ok") })
  #expect(got == expected(c))
}
