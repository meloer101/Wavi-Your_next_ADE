// Replays Vectors/account-usage.json (src/shared/account-usage.vectors.test.ts: the account answers of both CLIs) and
// Vectors/usage-store.json (src/main/hooks/usage-store.vectors.test.ts: merging readings, alerts, the pace, the stored
// files, the poll cadences).
import Testing

@testable import WaviKit

private let account = Vectors.load("account-usage", as: JSONValue.self)
private let store = Vectors.load("usage-store", as: JSONValue.self)

private func usageJSON(_ u: VendorUsage?) -> JSONValue { u?.json ?? .null }

@Suite struct AccountUsageTests {
  static let at = account["at"]!.n
  static let claude = VectorCase.list("account-usage", "claude") { v, _ in v["name"]!.string! }
  static let codex = VectorCase.list("account-usage", "codex") { v, _ in v["name"]!.string! }

  @Test(arguments: claude) func parseClaudeAccountUsage(_ c: VectorCase) {
    #expect(usageJSON(SessionMeta.parseClaudeAccountUsage(c.value["response"], at: Self.at)) == c.value["out"]!)
  }

  @Test(arguments: codex) func parseCodexAccountRateLimits(_ c: VectorCase) {
    #expect(usageJSON(SessionMeta.parseCodexAccountRateLimits(c.value["result"], at: Self.at)) == c.value["out"]!)
  }

  @Test func sameUsageAlertLevelWindowKey() {
    for v in account["sameUsage"]!.array! {
      let same = SessionMeta.sameUsage(VendorUsage(json: v["a"]!), VendorUsage(json: v["b"]!))
      #expect(.bool(same) == v["out"]!, "\(v["name"]!)")
    }
    for v in account["usageAlertLevel"]!.array! {
      let level = SessionMeta.usageAlertLevel(v["percent"]!.n).map { Double($0.rawValue) } ?? 0
      #expect(level == v["out"]!.n, "\(v)")
    }
    for v in account["windowKey"]!.array! {
      let w = v["window"]!
      #expect(SessionMeta.windowKey(minutes: w["minutes"]!.n, scope: w["scope"]?.string) == v["out"]!.string, "\(v)")
    }
  }

  @Test func orderedJSONToJSONValue() {
    let parsed = OrderedJSON.parse(#"{"a":[1,"x",null,true],"b":{"c":{}}}"#)!
    #expect(
      parsed.jsonValue
        == .object(["a": .array([.number(1), .string("x"), .null, .bool(true)]), "b": .object(["c": .object([:])])]))
  }
}

@Suite struct PlanUsageTests {
  static let storeCases = VectorCase.list("usage-store", "store") { v, _ in v["name"]!.string! }

  @Test func mergeUsage() {
    for v in store["mergeUsage"]!.array! {
      let out = PlanUsage.mergeUsage(VendorUsage(json: v["held"]!), VendorUsage(json: v["next"]!)!)
      #expect(out.json == v["out"]!, "\(v["name"]!)")
    }
  }

  @Test func crossedAlertAndLowered() {
    for v in store["crossedAlert"]!.array! {
      let alert = PlanUsage.crossedAlert(
        CliAgent(rawValue: v["vendor"]!.string!)!, UsageWindow(json: v["window"]!), AlertMark(json: v["mark"]!))
      #expect(alert?.json ?? .null == v["out"]!, "\(v["name"]!)")
    }
    for v in store["lowered"]!.array! {
      let out = PlanUsage.lowered(
        UsageWindow(json: v["held"]!), UsageWindow(json: v["next"]!),
        nextIsAccountAndNewer: v["nextIsAccountAndNewer"]!.bool!)
      #expect(.bool(out) == v["out"]!, "\(v["name"]!)")
    }
  }

  @Test func recentRate() {
    for v in store["recentRate"]!.array! {
      let samples = v["samples"]!.array!.map { PlanUsage.Sample(at: $0["at"]!.n, percent: $0["percent"]!.n) }
      #expect(PlanUsage.recentRate(samples).map(JSONValue.number) ?? .null == v["out"]!, "\(v["name"]!)")
    }
  }

  @Test func storedFiles() {
    for v in store["parseStoredUsage"]!.array! {
      let out = PlanUsage.parseStoredUsage(OrderedJSON.parse(v["text"]!.string!))
      #expect(JSONValue.array(out.map(\.json)) == v["out"]!, "\(v["text"]!)")
    }
    for v in store["parseStoredMarks"]!.array! {
      let out = PlanUsage.parseStoredMarks(OrderedJSON.parse(v["text"]!.string!))
      #expect(JSONValue.array(out.map(\.json)) == v["out"]!, "\(v["text"]!)")
    }
  }

  @Test func intervals() {
    for v in store["intervals"]!.array! {
      let active = v["active"]!.bool!
      let top = v["top"]!.n
      #expect(PlanUsage.codexInterval(active: active, top: top) == v["codex"]!.n, "\(v)")
      #expect(PlanUsage.claudeInterval(active: active, top: top) == v["claude"]!.n, "\(v)")
    }
  }

  @Test(arguments: storeCases) func storeRun(_ c: VectorCase) {
    var state = PlanUsageState(
      stored: c.value["stored"]?.string.flatMap(OrderedJSON.parse),
      marks: c.value["marks"]?.string.flatMap(OrderedJSON.parse))
    #expect(JSONValue.array(state.list.map(\.json)) == c.value["initial"]!)
    for (i, step) in c.value["steps"]!.array!.enumerated() {
      let change = state.update(VendorUsage(json: step["reading"]!)!, now: step["now"]!.n)
      let out = step["out"]!
      #expect(usageJSON(change.broadcast) == out["broadcast"]!, "step \(i) broadcast")
      #expect(change.usageFile.map(JSONValue.string) ?? .null == out["usageFile"]!, "step \(i) plan-usage.json")
      #expect(JSONValue.array(change.alerts.map(\.json)) == out["alerts"]!, "step \(i) alerts")
      #expect(change.marksFile.map(JSONValue.string) ?? .null == out["marksFile"]!, "step \(i) usage-alerts.json")
    }
    #expect(JSONValue.array(state.list.map(\.json)) == c.value["list"]!)
  }
}
