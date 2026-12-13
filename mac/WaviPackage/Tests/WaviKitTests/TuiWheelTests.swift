// Replays Vectors/tui-wheel.json (src/renderer/terminal/tui-wheel.vectors.test.ts): the wheel reports each step of a
// trackpad, mouse-wheel or page sequence becomes, the rows carried after it, and which inputs count as a notched wheel.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("tui-wheel", as: JSONValue.self)

private func input(_ value: JSONValue?) -> TuiWheel.Input {
  TuiWheel.Input(
    deltaY: value?["deltaY"]?.number ?? 0,
    mode: value?["deltaMode"]?.number.flatMap { TuiWheel.Mode(rawValue: Int($0)) } ?? .pixel,
    timeStamp: value?["timeStamp"]?.number,
    wheelDeltaY: value?["wheelDeltaY"]?.number)
}

@Test func reportCountsMatchTheTS() {
  let sequences = vectors["sequences"]?.array ?? []
  #expect(sequences.count == 20)
  for sequence in sequences {
    let name = sequence["name"]?.string ?? ""
    let metrics = TuiWheel.Metrics(
      cellHeight: sequence["metrics"]?["cellHeight"]?.number,
      rows: sequence["metrics"]?["rows"]?.number.map { Int($0) })
    var state = TuiWheel.State()
    for (index, step) in (sequence["steps"]?.array ?? []).enumerated() {
      let reports = TuiWheel.reportCount(input(step["input"]), &state, metrics: metrics)
      #expect(reports == step["reports"]?.number.map { Int($0) }, "\(name) step \(index)")
      let pending = step["pendingRows"]?.number ?? .nan
      #expect(abs(state.pendingRows - pending) < 1e-9, "\(name) step \(index) pending \(state.pendingRows) \(pending)")
    }
  }
}

@Test func discreteMatchesTheTS() {
  for item in vectors["discrete"]?.array ?? [] {
    #expect(TuiWheel.isDiscrete(input(item["input"])) == item["discrete"]?.bool, "\(item)")
  }
}
