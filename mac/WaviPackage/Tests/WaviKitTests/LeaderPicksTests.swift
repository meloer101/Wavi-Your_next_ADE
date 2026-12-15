// The cases of src/renderer/tasks/picks.test.ts for the leader menu (`leaderAgents`, `modelsFor`, `effortsOf`,
// `usedPick`).
import Testing

@testable import WaviKit

@Suite struct LeaderPicksTests {
  @Test func installedFirstMissingApart() {
    let split = LeaderPicks.agents(installed: [.claude, .codex])
    #expect(split.installed == [.claude, .codex])
    #expect(split.missing.contains(.qwen) && !split.missing.contains(.claude))
    #expect(LeaderPicks.agents(installed: nil).missing.isEmpty)
  }

  @Test func modelsUnderDefault() {
    let probed = [
      GuiConfigValue(value: "default", label: "Default"), GuiConfigValue(value: "opus", label: "Opus 5.5"),
      GuiConfigValue(value: "bad model!", label: "x"),
    ]
    #expect(LeaderPicks.models(.claude, probed: probed).map(\.value) == ["opus"])
  }

  @Test func effortsAsTheCliTakesThem() {
    #expect(LeaderPicks.efforts(.claude) == ["low", "medium", "high", "xhigh", "max"])
    #expect(LeaderPicks.efforts(.codex) == ["low", "medium", "high", "xhigh"])
    #expect(CliAgent.allCases.contains { LeaderPicks.efforts($0).isEmpty })
    #expect(LeaderPicks.usedPick("max", offered: LeaderPicks.efforts(.codex)) == nil)
  }

  @Test func aStalePickIsDefault() {
    #expect(LeaderPicks.usedPick("opus", offered: ["opus", "sonnet"]) == "opus")
    #expect(LeaderPicks.usedPick("haiku", offered: ["opus"]) == nil)
    #expect(LeaderPicks.usedPick(nil, offered: ["opus"]) == nil)
  }
}
