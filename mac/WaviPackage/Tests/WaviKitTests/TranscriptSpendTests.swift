// Replays Vectors/transcript-meter.json (src/main/hooks/transcript-meter.vectors.test.ts): token spend from Claude
// transcripts and Codex rollouts, and which rollout paths and providers count.
import Foundation
import Testing

@testable import WaviKit

private let file = Vectors.load("transcript-meter", as: JSONValue.self)

@Suite struct TranscriptSpendTests {
  @Test func meters() {
    let now = file["now"]!.n
    for m in file["meters"]!.array! {
      var state = MeterState()
      let vendor = CliAgent(rawValue: m["vendor"]!.string!)!
      for (i, batch) in m["batches"]!.array!.enumerated() {
        TranscriptSpend.parseLines(vendor, &state, batch.array!.map { $0.string! }, now: now)
        let after = m["after"]!.array![i]
        let want = after["state"]!
        let spend = JSONValue.array(
          state.spend.map { .fields([("at", .number($0.at)), ("tokens", .number($0.tokens))]) })
        #expect(spend == want["spend"]!, "\(m["name"]!) #\(i)")
        let last = state.countedOrder.suffix(3).map { JSONValue.array([.string($0), .number(state.counted[$0]!)]) }
        #expect(JSONValue.array(last) == want["counted"]!, "\(m["name"]!) #\(i)")
        #expect(Double(state.counted.count) == want["countedSize"]!.n, "\(m["name"]!) #\(i)")
        #expect(state.cumulative == want["cumulative"]!.n, "\(m["name"]!) #\(i)")
        for s in after["since"]!.array! {
          #expect(TranscriptSpend.spendSince(state, since: s["since"]!.n) == s["out"]!.n, "\(m["name"]!) #\(i) \(s)")
        }
      }
    }
  }

  @Test func rolloutPaths() {
    let d = file["dirs"]!
    let dirs = AgentDataDirs(
      claudeProjects: d["claudeProjects"]!.array!.map { $0.string! }, codexHome: d["codexHome"]!.string!)
    for v in file["rolloutPaths"]!.array! {
      let out = TranscriptSpend.codexRolloutPath(v["raw"]!.string, dirs: dirs)
      #expect((out.map(JSONValue.string) ?? .null) == v["out"]!, "\(v["raw"]!)")
    }
  }

  @Test func onPlan() {
    for v in file["onPlan"]!.array! {
      let out = TranscriptSpend.codexRolloutOnPlan(v["head"]!.string!)
      #expect((out.map(JSONValue.bool) ?? .null) == v["out"]!, "\(v["head"]!)")
    }
  }
}
