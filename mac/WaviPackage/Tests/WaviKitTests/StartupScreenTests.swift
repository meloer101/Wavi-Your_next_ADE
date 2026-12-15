// Replays Vectors/startup-screen.json (src/shared/startup-screen.vectors.test.ts): whether a Claude TUI's screen shows
// ultracode on its prompt box border (the terminal session header's Ultracode mark, PRD F25, Figma 147N), and the
// startup dialogs a screen shows with the status text they give (Codex 0.167's folder trust and hooks review).
import Testing

@testable import WaviKit

private struct UltracodeCase: Decodable {
  let screen: String
  let out: Bool?
}

private struct DialogCase: Decodable {
  let kind: String
  let screen: String
  let dialog: String?
  let zh: String?
  let en: String?
}

private struct StartupScreenVectors: Decodable {
  let ultracode: [UltracodeCase]
  let dialogs: [DialogCase]
}

struct StartupScreenTests {
  private let vectors = Vectors.load("startup-screen", as: StartupScreenVectors.self)

  @Test func ultracodeOnScreenMatchesTheTS() {
    #expect(vectors.ultracode.count > 10)
    for c in vectors.ultracode {
      #expect(StartupScreen.ultracodeOnScreen(c.screen) == c.out, "\(c.screen.debugDescription)")
    }
  }

  @Test func dialogsAndTheirStatusMatchTheTS() {
    #expect(vectors.dialogs.contains { $0.dialog == "codex-hooks" })
    for c in vectors.dialogs {
      let kind: AgentKind = c.kind == "shell" ? .shell : .agent(c.kind == "claude" ? .claude : .codex)
      let reading = StartupScreen.readScreen(kind, c.screen)
      #expect(reading.dialog?.rawValue == c.dialog, "\(c.screen.debugDescription)")
      let reason = StartupScreen.blockedReasonOf(reading)
      #expect(reason.map { StartupScreen.blockedAction($0, lang: .zh) } == c.zh, "\(c.screen.debugDescription)")
      #expect(reason.map { StartupScreen.blockedAction($0, lang: .en) } == c.en, "\(c.screen.debugDescription)")
    }
  }
}
