// The cases of src/renderer/panels/git/graph-model.test.ts for `agentOfCoAuthor` and `cardTime`.
import Foundation
import Testing

@testable import WaviKit

@Suite struct GitCardsTests {
  @Test func knowsAnAgentByNameAndAddress() {
    #expect(GitCards.agentOfCoAuthor(name: "Claude Opus 5.5", email: "noreply@anthropic.com") == .claude)
    #expect(GitCards.agentOfCoAuthor(name: "Claude", email: "") == .claude)
    #expect(GitCards.agentOfCoAuthor(name: "Codex", email: "") == .codex)
    #expect(GitCards.agentOfCoAuthor(name: "Codex", email: "x@y.z") == nil)
    #expect(GitCards.agentOfCoAuthor(name: "Cursor Agent", email: "cursoragent@cursor.com") == .cursor)
    #expect(GitCards.agentOfCoAuthor(name: "Copilot", email: "copilot@github.com") == .copilot)
    #expect(GitCards.agentOfCoAuthor(name: "Gemini CLI", email: "gemini[bot]@example.com") == .gemini)
    #expect(GitCards.agentOfCoAuthor(name: "AI", email: "noreply@openai.com") == .codex)
  }

  @Test func knowsEveryAgentByItsLabel() {
    for id in CliAgent.allCases { #expect(GitCards.agentOfCoAuthor(name: id.spec.label, email: "") == id) }
  }

  @Test func leavesPeopleUnmarked() {
    #expect(GitCards.agentOfCoAuthor(name: "Jane", email: "jane@anthropic.com") == nil)
    #expect(GitCards.agentOfCoAuthor(name: "Claude Martin", email: "claude@gmail.com") == nil)
    #expect(GitCards.agentOfCoAuthor(name: "Jacoy Yu", email: "jacoy@example.com") == nil)
    #expect(GitCards.agentOfCoAuthor(name: "Some Bot", email: "bot@example.com") == nil)
  }

  @Test func shortIdLaterInNameIsNoAgent() {
    #expect(GitCards.agentOfCoAuthor(name: "Mary Pi", email: "") == nil)
    #expect(GitCards.agentOfCoAuthor(name: "Lee Amp Jones", email: "") == nil)
    #expect(GitCards.agentOfCoAuthor(name: "Anna Kiro", email: "") == nil)
  }

  @Test func cardTimeDropsTheCurrentYear() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Double {
      calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!.timeIntervalSince1970
    }
    let now = at(2026, 12, 8, 15, 0)
    #expect(GitCards.cardTime(Int(at(2026, 12, 8, 13, 2)), now: now, calendar: calendar) == "12-08 13:02")
    #expect(GitCards.cardTime(Int(at(2025, 1, 3, 9, 5)), now: now, calendar: calendar) == "2025-01-03 09:05")
  }
}
