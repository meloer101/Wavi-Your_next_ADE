// Replays Vectors/session-title.json (src/renderer/state/session-title.vectors.test.ts): a session's title from its
// first prompt and from the agent's own name (PRD F2).
import Testing

@testable import WaviKit

private struct SessionCase: Decodable {
  let kind: String
  let title: String
  let titleSource: String?
  let prompt: String?
  let agentTitle: String?
  let out: String?

  var agentKind: AgentKind { AgentKind(rawValue: kind)! }
  var source: TitleSource? { titleSource.flatMap(TitleSource.init(rawValue:)) }
}

private struct SessionTitleVectors: Decodable {
  let prompt: [SessionCase]
  let agent: [SessionCase]
}

struct SessionTitleTests {
  private let vectors = Vectors.load("session-title", as: SessionTitleVectors.self)

  @Test func firstPromptMatchesTheTS() {
    #expect(!vectors.prompt.isEmpty)
    for c in vectors.prompt {
      let got = SessionTitles.fromFirstPrompt(
        kind: c.agentKind, title: c.title, source: c.source, prompt: c.prompt ?? "")
      #expect(got == c.out, "\(c.kind) \(c.title) \(c.titleSource ?? "nil") \(c.prompt ?? "")")
    }
  }

  @Test func agentTitleMatchesTheTS() {
    #expect(!vectors.agent.isEmpty)
    for c in vectors.agent {
      let got = SessionTitles.fromAgent(
        kind: c.agentKind, title: c.title, source: c.source, agentTitle: c.agentTitle ?? "")
      #expect(got == c.out, "\(c.kind) \(c.title) \(c.titleSource ?? "nil") \(c.agentTitle ?? "")")
    }
  }

  /// A prompt pasted with Windows line ends still gives its first line.
  @Test func crlfPromptGivesItsFirstLine() {
    #expect(
      SessionTitles.fromFirstPrompt(
        kind: .agent(.claude), title: "Claude Code", source: nil, prompt: "\r\nfix it\r\nmore")
        == "fix it")
  }
}
