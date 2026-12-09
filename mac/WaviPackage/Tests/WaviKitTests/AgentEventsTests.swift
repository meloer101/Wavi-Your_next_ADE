// Replays Vectors/agent-events.json (src/shared/agent-events.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct AgentEventsTests {
  static let crons = VectorCase.list("agent-events", "cronLabel") { v, _ in v["cron"]?.string ?? "" }

  @Test(arguments: crons) func cronLabel(_ c: VectorCase) {
    let cron = c.value["cron"]!.string!
    #expect(AgentEvents.cronLabel(cron, lang: .zh) == c.value["zh"]!.string!)
    #expect(AgentEvents.cronLabel(cron, lang: .en) == c.value["en"]!.string!)
  }
}
