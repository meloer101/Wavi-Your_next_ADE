// Replays Vectors/gui-status.json (src/main/gui/status.vectors.test.ts): GuiStatusTracker's AgentEvents and the
// GuiState that GuiState.apply folds, step by step, on Codex streams and hand-written event sequences.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("gui-status", as: JSONValue.self)

private func section(_ name: String) -> [VectorCase] {
  (vectors[name]?.array ?? []).enumerated().map { i, v in
    let value = v.expandingRuns
    return VectorCase(name: "\(name) \(i): \(value["name"]?.string ?? value["tool"]?.string ?? "")", value: value)
  }
}

@Suite struct GuiStatusTests {
  @Test(arguments: section("toolInput")) func toolInput(_ c: VectorCase) {
    let out = GuiStatus.toolInputOf(c.value["tool"]!.string!, c.value["arg"]!.string!)
    #expect(JSONValue.object(out) == c.value["out"]!)
  }

  @Test(arguments: section("scenarios")) func scenario(_ c: VectorCase) {
    let tracker = GuiStatusTracker()
    var state = GuiState()
    for (i, step) in (c.value["steps"]?.array ?? []).enumerated() {
      let out: [AgentEvent]
      switch step["call"]?.string {
      case "started": out = tracker.started(step["id"]?.string)
      case "sent": out = tracker.sent(step["text"]!.string!)
      case "turnEnd": out = tracker.turnEnd(failed: step["failed"]!.bool!, message: step["message"]?.string)
      case "exit": out = tracker.exit()
      case "events":
        let events = (step["events"]?.array ?? []).map { GuiEvent(vector: $0) }
        #expect(!events.contains(nil), "step \(i) reads its events")
        let decoded = events.compactMap { $0 }
        out = tracker.events(decoded)
        state.apply(decoded)
        #expect(state.json.unordered == step["state"]!, "state after step \(i)")
      default:
        Issue.record("step \(i): unknown call")
        continue
      }
      #expect(JSONValue.array(out.map(\.json)) == step["out"]!, "step \(i) (\(step["call"]?.string ?? ""))")
    }
  }
}
