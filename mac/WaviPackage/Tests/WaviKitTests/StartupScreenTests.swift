// Replays Vectors/startup-screen.json (src/shared/startup-screen.vectors.test.ts): whether a Claude TUI's screen shows
// ultracode on its prompt box border (the terminal session header's Ultracode mark, PRD F25, Figma 147N).
import Testing

@testable import WaviKit

private struct UltracodeCase: Decodable {
  let screen: String
  let out: Bool?
}

private struct StartupScreenVectors: Decodable {
  let ultracode: [UltracodeCase]
}

struct StartupScreenTests {
  private let vectors = Vectors.load("startup-screen", as: StartupScreenVectors.self)

  @Test func ultracodeOnScreenMatchesTheTS() {
    #expect(vectors.ultracode.count > 10)
    for c in vectors.ultracode {
      #expect(StartupScreen.ultracodeOnScreen(c.screen) == c.out, "\(c.screen.debugDescription)")
    }
  }
}
