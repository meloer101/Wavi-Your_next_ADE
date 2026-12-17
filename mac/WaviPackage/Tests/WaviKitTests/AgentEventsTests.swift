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

  @Test func cronTime() {
    #expect(AgentEvents.cronTime("23 6 * * *") == "06:23")
    #expect(AgentEvents.cronTime("5 17 18 12 *") == "17:05")
    #expect(AgentEvents.cronTime("*/10 * * * *") == nil)
    #expect(AgentEvents.cronTime("0 */2 * * *") == nil)
    #expect(AgentEvents.cronTime("61 6 * * *") == nil)
    #expect(AgentEvents.cronTime("23 6 * *") == nil)
  }
}
