// The usage types (usage stats, plan usage) to and from the JSON the TS vectors hold, field for field as the TS objects
// serialize (a missing optional is left out, a TS `null` is `.null`).
@testable import WaviKit

private func num(_ n: Double?) -> JSONValue { n.map(JSONValue.number) ?? .null }

extension JSONValue {
  /// A required number of a vector.
  var n: Double { number! }
}

extension UsageWindow {
  init(json: JSONValue) {
    self.init(
      minutes: json["minutes"]!.n, scope: json["scope"]?.string, percent: json["percent"]!.n,
      resetsAt: json["resetsAt"]?.number, rate: json["rate"]?.number)
  }

  var json: JSONValue {
    .fields([
      ("minutes", .number(minutes)), ("scope", scope.map(JSONValue.string)), ("percent", .number(percent)),
      ("resetsAt", resetsAt.map(JSONValue.number)), ("rate", rate.map(JSONValue.number)),
    ])
  }
}

extension VendorUsage {
  init?(json: JSONValue) {
    guard let o = json.object else { return nil }
    self.init(
      vendor: CliAgent(rawValue: o["vendor"]!.string!)!, windows: o["windows"]!.array!.map(UsageWindow.init(json:)),
      at: o["at"]!.n, complete: o["complete"]?.bool)
  }
}

extension UsageAlert {
  var json: JSONValue {
    .fields([
      ("vendor", .string(vendor.rawValue)), ("minutes", .number(minutes)), ("scope", scope.map(JSONValue.string)),
      ("percent", .number(percent)), ("level", .number(Double(level.rawValue))),
      ("resetsAt", resetsAt.map(JSONValue.number)),
    ])
  }
}

extension AlertMark {
  init?(json: JSONValue) {
    guard let o = json.object else { return nil }
    self.init(
      vendor: CliAgent(rawValue: o["vendor"]!.string!)!, minutes: o["minutes"]!.n, scope: o["scope"]?.string,
      resetsAt: o["resetsAt"]?.number, level: UsageAlertLevel(rawValue: Int(o["level"]!.n))!)
  }

  var json: JSONValue {
    .fields([
      ("vendor", .string(vendor.rawValue)), ("minutes", .number(minutes)), ("scope", scope.map(JSONValue.string)),
      ("level", .number(Double(level.rawValue))), ("resetsAt", resetsAt.map(JSONValue.number)),
    ])
  }
}

extension TokenSplit {
  init(json: JSONValue) {
    self.init(
      input: json["input"]!.n, output: json["output"]!.n, cacheRead: json["cacheRead"]!.n,
      cacheWrite: json["cacheWrite"]!.n)
  }

  var json: JSONValue {
    .fields([
      ("input", .number(input)), ("output", .number(output)), ("cacheRead", .number(cacheRead)),
      ("cacheWrite", .number(cacheWrite)),
    ])
  }
}

extension StoredUsageRecord {
  init(json: JSONValue) {
    self.init(
      agent: StatsAgent(rawValue: json["agent"]!.string!)!, session: json["session"]!.string!,
      id: json["id"]!.string!, at: json["at"]!.n, model: json["model"]!.string!, project: json["project"]!.string!,
      split: TokenSplit(json: json["split"]!), cost: json["cost"]?.number)
  }

  var json: JSONValue {
    .fields([
      ("agent", .string(agent.rawValue)), ("session", .string(session)), ("id", .string(id)), ("at", .number(at)),
      ("model", .string(model)), ("project", .string(project)), ("split", split.json), ("cost", num(cost)),
    ])
  }
}

private func agentRecord(_ values: [StatsAgent: Double]) -> JSONValue {
  .object(Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, JSONValue.number($0.value)) }))
}

extension UsageDataset {
  /// A TS dataset: buckets with their token fields flat, `firstAt` keyed by agent.
  init(json: JSONValue) {
    self.init(
      buckets: json["buckets"]!.array!.map { b in
        UsageBucket(
          hour: b["hour"]!.n, agent: StatsAgent(rawValue: b["agent"]!.string!)!, model: b["model"]!.string!,
          project: b["project"]!.string!, split: TokenSplit(json: b), cost: b["cost"]!.n, unpriced: b["unpriced"]!.n)
      },
      sessions: json["sessions"]!.array!.map { s in
        SessionSpan(
          agent: StatsAgent(rawValue: s["agent"]!.string!)!, id: s["id"]!.string!, start: s["start"]!.n,
          end: s["end"]!.n)
      },
      firstAt: Dictionary(
        uniqueKeysWithValues: json["firstAt"]!.object!.map { (StatsAgent(rawValue: $0.key)!, $0.value.n) }))
  }

  var json: JSONValue {
    .fields([
      (
        "buckets",
        .array(
          buckets.map { b in
            .fields([
              ("hour", .number(b.hour)), ("agent", .string(b.agent.rawValue)), ("model", .string(b.model)),
              ("project", .string(b.project)), ("input", .number(b.split.input)), ("output", .number(b.split.output)),
              ("cacheRead", .number(b.split.cacheRead)), ("cacheWrite", .number(b.split.cacheWrite)),
              ("cost", .number(b.cost)), ("unpriced", .number(b.unpriced)),
            ])
          })
      ),
      (
        "sessions",
        .array(
          sessions.map { s in
            .fields([
              ("agent", .string(s.agent.rawValue)), ("id", .string(s.id)), ("start", .number(s.start)),
              ("end", .number(s.end)),
            ])
          })
      ),
      ("firstAt", agentRecord(firstAt)),
    ])
  }
}

extension ShareRow {
  var json: JSONValue { .fields([("key", .string(key)), ("tokens", .number(tokens)), ("share", .number(share))]) }

  init(json: JSONValue) { self.init(key: json["key"]!.string!, tokens: json["tokens"]!.n, share: json["share"]!.n) }
}

extension UsageView {
  var json: JSONValue {
    .fields([
      ("period", .string(period.rawValue)), ("start", .number(start)), ("unit", .string(unit.rawValue)),
      ("tokens", .number(tokens)), ("previousTokens", num(previousTokens)), ("cost", .number(cost)),
      ("previousCost", num(previousCost)), ("unpricedShare", .number(unpricedShare)),
      ("sessions", .number(Double(sessions))), ("maxConcurrent", .number(Double(maxConcurrent))),
      ("activeDays", .number(Double(activeDays))), ("recordedDays", .number(Double(recordedDays))),
      ("currentStreak", .number(Double(currentStreak))), ("longestStreak", .number(Double(longestStreak))),
      ("firstAt", num(firstAt)),
      (
        "startsInPeriod",
        .array(startsInPeriod.map { .fields([("agent", .string($0.agent.rawValue)), ("at", .number($0.at))]) })
      ),
      (
        "bars",
        .array(
          bars.map { b in
            .fields([
              ("start", .number(b.start)), ("end", .number(b.end)), ("tokens", .number(b.tokens)),
              ("perAgent", agentRecord(b.perAgent)), ("noRecord", .bool(b.noRecord)),
            ])
          })
      ),
      (
        "byAgent",
        .array(
          byAgent.map { r in
            .fields([
              ("key", .string(r.row.key)), ("tokens", .number(r.row.tokens)), ("share", .number(r.row.share)),
              ("agent", .string(r.agent.rawValue)), ("firstAt", .number(r.firstAt)),
            ])
          })
      ),
      ("byModel", .array(byModel.map(\.json))), ("byProject", .array(byProject.map(\.json))),
      ("hours", .array(hours.map(JSONValue.number))),
    ])
  }
}

extension Heatmap {
  /// The vectors' compact form (src/shared/usage-stats.vectors.test.ts `compactHeatmap`).
  var compactJSON: JSONValue {
    .fields([
      ("longestStreak", .number(Double(longestStreak))),
      ("busiest", busiest.map { .fields([("day", .number($0.day)), ("tokens", .number($0.tokens))]) } ?? .null),
      ("count", .number(Double(days.count))), ("first", .number(days[0].day)), ("last", .number(days.last!.day)),
      ("noLevel", .number(Double(days.filter { $0.level == nil }.count))),
      (
        "marked",
        .array(
          days.filter { $0.tokens > 0 || ($0.level ?? 0) > 0 }.map {
            .string("\(JSNumber.string($0.day)) \(JSNumber.string($0.tokens)) \($0.level.map(String.init) ?? "-")")
          })
      ),
    ])
  }
}
