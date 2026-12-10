// Replays Vectors/turn-checks.json (src/shared/turn-checks.vectors.test.ts) against TurnChecks in both languages, and
// checks the JSON form both ways.
import Testing

@testable import WaviKit

private let scenarios = OrderedCase.list("turn-checks", "scenarios") { v, _ in v["name"]?.string ?? "" }
private let kindStatusCases = OrderedCase.list("turn-checks", "kindStatus") { _, i in "kindStatus \(i)" }
private let viewCases = OrderedCase.list("turn-checks", "views") { v, _ in v["name"]?.string ?? "" }
private let noteCases = OrderedCase.list("turn-checks", "runNote") { _, i in "runNote \(i)" }

private func runs(_ json: OrderedJSON?) throws -> [CheckRun] {
  try (json?.array ?? []).map { try #require(CheckRun(json: $0)) }
}

private func viewJSON(_ view: TurnCheckView?) -> OrderedJSON {
  guard let view else { return .null }
  return .object(
    JSONObject([
      ("turn", .string(view.turn.rawValue)), ("edited", .bool(view.edited)),
      (
        "kinds",
        .array(
          view.kinds.map {
            .object(JSONObject([("kind", .string($0.kind.rawValue)), ("status", .string($0.status.rawValue))]))
          })
      ),
      ("runs", .array(view.runs.map(\.json))),
    ]))
}

/// The `zh` / `en` texts of a view as the TS vectors write them.
private func textsJSON(_ view: TurnCheckView?, agents: [String], _ lang: Lang) -> OrderedJSON {
  guard let view else { return .null }
  let verdicts = agents.map { agent in
    let verdict = view.verdict(agent: agent, lang)
    return OrderedJSON.object(
      JSONObject([("agent", .string(agent)), ("tone", .string(verdict.tone.rawValue)), ("text", .string(verdict.text))])
    )
  }
  return .object(
    JSONObject([
      ("text", .string(view.text(lang))), ("description", .string(view.description(lang))),
      ("verdicts", .array(verdicts)),
      ("notes", .array(view.runs.map { $0.note(lang).map(OrderedJSON.string) ?? .null })),
    ]))
}

private func expectTexts(_ v: OrderedJSON, _ view: TurnCheckView?, agents: [String]) {
  #expect(viewJSON(view).stringify() == v["view"]?.stringify())
  #expect(textsJSON(view, agents: agents, .zh).stringify() == v["zh"]?.stringify())
  #expect(textsJSON(view, agents: agents, .en).stringify() == v["en"]?.stringify())
}

@Test(arguments: scenarios)
func turnChecksScenario(_ c: OrderedCase) throws {
  var checks = TurnChecks.empty
  for item in c.value["steps"]?.array ?? [] {
    let step = try #require(item["step"])
    switch step["op"]?.string {
    case "begin": checks = checks.beginTurn(at: try #require(step["at"]?.number))
    case "edit": checks = checks.recordEdit()
    default: checks = checks.recordRuns(try runs(step["runs"]))
    }
    let state = try #require(item["state"])
    #expect(checks.json.stringify() == state.stringify())
    // The JSON form reads back as the same value.
    #expect(TurnChecks(json: state) == checks)
    if item["view"] != nil { expectTexts(item, checks.view, agents: ["Claude"]) }
  }
}

@Test(arguments: kindStatusCases)
func kindStatus(_ c: OrderedCase) throws {
  #expect(TurnCheckView.kindStatus(try runs(c.value["runs"])).rawValue == c.value["out"]?.string)
}

@Test(arguments: viewCases)
func turnCheckView(_ c: OrderedCase) throws {
  let input = try #require(c.value["checks"])
  let checks = try #require(TurnChecks(json: input))
  #expect(checks.json.stringify() == input.stringify())
  let agents = Vectors.load("turn-checks", as: JSONValue.self)["agents"].flatMap { value -> [String]? in
    if case .array(let items) = value { return items.compactMap(\.string) }
    return nil
  }
  expectTexts(c.value, checks.view, agents: try #require(agents))
}

@Test(arguments: noteCases)
func runNote(_ c: OrderedCase) throws {
  let run = try #require(c.value["run"].flatMap(CheckRun.init(json:)))
  #expect((run.note(.zh).map(OrderedJSON.string) ?? .null) == c.value["zh"])
  #expect((run.note(.en).map(OrderedJSON.string) ?? .null) == c.value["en"])
}

// MARK: - JSON form

@Test func turnChecksJSONRejectsWrongShapes() {
  let good =
    #"{"since":1,"edited":true,"runs":[{"kind":"test","command":"npm test","outcome":"pass","basis":"exit","full":true,"at":2}],"known":["lint"]}"#
  #expect(OrderedJSON.parse(good).flatMap(TurnChecks.init(json:))?.json.stringify() == good)
  for bad in [
    #"{"since":1,"edited":true,"runs":[],"known":["lint","bogus"]}"#,
    #"{"since":"1","edited":true,"runs":[],"known":[]}"#,
    #"{"since":1,"edited":1,"runs":[],"known":[]}"#,
    #"{"since":1,"edited":true,"runs":[{"kind":"test"}],"known":[]}"#,
    #"{"since":1,"edited":true,"runs":[],"known":[],"previous":null}"#,
    #"{"since":1,"edited":true,"runs":[]}"#,
    #"[]"#,
  ] {
    #expect(OrderedJSON.parse(bad).flatMap(TurnChecks.init(json:)) == nil, "\(bad)")
  }
}

@Test func turnChecksJSONValueRoundTrip() throws {
  let checks = TurnChecks.empty.recordEdit().recordRuns([
    CheckRun(kind: .lint, command: "eslint .", outcome: .fail, basis: .exit, full: true, at: 3)
  ]).beginTurn(at: 9)
  #expect(TurnChecks(json: checks.jsonValue) == checks)
  #expect(TurnChecks.same(checks, try #require(TurnChecks(json: checks.jsonValue))))
  #expect(!TurnChecks.same(checks, checks.recordEdit()))
}

@Test func spacedFollowsTheTS() {
  #expect(spaced("lint没过，的lint，a中b，中1，1中") == "lint 没过，的 lint，a 中 b，中1，1 中")
}
