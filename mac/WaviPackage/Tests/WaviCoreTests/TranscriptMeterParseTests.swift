// TranscriptMeter parses a read off the main actor (`parse`): the same state as WaviKit's parseLines on the same lines,
// for every meter of Vectors/transcript-meter.json (Claude transcripts and Codex rollouts).
import Foundation
import Testing

@testable import WaviCore
@testable import WaviKit

private let file: JSONValue = {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../WaviKitTests/Vectors/transcript-meter.json").standardized
  guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
    fatalError("\(url.path) is missing or not JSON")
  }
  return value
}()

@MainActor
@Test func aReadParsedOffTheMainActorGivesWhatParseLinesGives() async {
  guard case .number(let now)? = file["now"], let meters = file["meters"]?.array else {
    Issue.record("transcript-meter.json has no meters")
    return
  }
  #expect(!meters.isEmpty)
  for meter in meters {
    guard let raw = meter["vendor"]?.string, let vendor = CliAgent(rawValue: raw) else { continue }
    var direct = MeterState()
    var parsed = MeterState()
    for batch in meter["batches"]?.array ?? [] {
      let lines = (batch.array ?? []).compactMap(\.string)
      TranscriptSpend.parseLines(vendor, &direct, lines, now: now)
      parsed = await TranscriptMeter.parse(vendor, parsed, Array(lines.joined(separator: "\n").utf8), now: now)
      #expect(parsed == direct, "\(meter["name"]?.string ?? "-")")
    }
  }
}
