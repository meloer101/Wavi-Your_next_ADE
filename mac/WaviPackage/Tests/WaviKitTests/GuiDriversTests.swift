// GuiDrivers.make: every agent with a GUI protocol gets the driver of that protocol (host.ts `createDriver`).
import Testing

@testable import WaviKit

@MainActor
private final class SilentIO: DriverIO {
  func write(_ message: JSONObject) -> Bool { true }
  func emit(_ events: [GuiEvent]) {}
  func ready() {}
  func agentSession(_ id: String) {}
  func title(_ title: String) {}
  func context(_ context: ContextUsage?) {}
  func turnEnd(_ outcome: TurnOutcome) {}
  func fail(_ reason: String) {}
  func image(_ path: String) async -> ImageBlock? { nil }
  func relaunch(_ change: RelaunchChange) async -> Bool { false }
}

@MainActor
@Suite struct GuiDriversTests {
  @Test(arguments: CliAgent.allCases) func eachAgentGetsItsProtocolsDriver(_ agent: CliAgent) {
    let io = SilentIO()
    let driver = GuiDrivers.make(
      agent: agent, io: io, options: DriverOptions(cwd: "/tmp", clientVersion: "0", lang: .zh),
      schedule: { _, _ in {} },
      env: ["DISABLE_AUTO_COMPACT": "1"])
    switch agent.gui?.guiProtocol {
    case .claudeStream: #expect(driver is ClaudeDriver)
    case .codexAppServer: #expect(driver is CodexDriver)
    case .piRpc: #expect(driver is PiDriver)
    // An agent without a GUI protocol falls back to ACP, as the host does.
    case .acp, nil: #expect(driver is AcpDriver)
    }
  }

  @Test func theTableCoversEveryProtocol() {
    let protocols = Set(CliAgent.allCases.compactMap { $0.gui?.guiProtocol })
    #expect(protocols == [.claudeStream, .codexAppServer, .piRpc, .acp])
  }
}
