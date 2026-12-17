import Foundation
import Testing

@testable import WaviKit

private func state(_ status: SessionStatus, phase: AgentPhase?, kind: AgentKind = .agent(.claude)) -> SessionState {
  SessionState(kind: kind, now: 1_000, options: .init(status: status, currentAction: "运行 pnpm lint", phase: phase))
}

/// An agent that went back to the shell (its launch script's exit marker): the terminal itself is still up.
private func backInShell() -> SessionState {
  var out = state(.exited, phase: .exited)
  out.ended = false
  return out
}

/// The state a reattach leaves: phase ready, idle.
private func reattached(_ kind: AgentKind = .agent(.claude)) -> SessionState {
  SessionStateMachine.reduce(
    SessionState(kind: kind, now: 5_000, options: .init(phase: .notStarted)), .reattached(exited: false), now: 5_000,
    lang: .zh)
}

@Test func onlyWhatAReattachWouldNotShowIsKept() {
  #expect(SavedSessionStatus.of(state(.running, phase: .ready), now: 2_000) != nil)
  #expect(SavedSessionStatus.of(backInShell(), now: 2_000) != nil)
  #expect(SavedSessionStatus.of(state(.idle, phase: .ready), now: 2_000) == nil)
  #expect(SavedSessionStatus.of(state(.running, phase: .starting), now: 2_000) == nil)
  #expect(SavedSessionStatus.of(state(.idle, phase: .notStarted), now: 2_000) == nil)
  #expect(SavedSessionStatus.of(state(.idle, phase: nil, kind: .shell), now: 2_000) == nil)
}

@Test func aSavedStatusComesBackOnAReattachThroughJSON() throws {
  var asking = state(.needsYou, phase: .ready)
  asking.asks = [Ask(key: "k", agent: "", label: "等你确认：运行 pnpm lint", at: 900, kind: .permission)]
  asking.under = Underneath(status: .running, action: "运行 pnpm lint")
  asking.turnStartedAt = 800
  let saved = try #require(SavedSessionStatus.of(asking, now: 2_000))
  let decoded = try JSONDecoder().decode(SavedSessionStatus.self, from: JSONEncoder().encode(saved))
  let back = decoded.restore(into: reattached(), now: 5_000)
  #expect(back.status == .needsYou && back.asks == asking.asks && back.under == asking.under)
  #expect(back.currentAction == "运行 pnpm lint" && back.turnStartedAt == 800 && back.lastEventAt == 5_000)
  #expect(back.phase == .ready && back.hooksSeen)
}

@Test func anAgentThatWentBackToTheShellStaysThere() throws {
  let saved = try #require(SavedSessionStatus.of(backInShell(), now: 2_000))
  let back = saved.restore(into: reattached(), now: 5_000)
  #expect(back.status == .exited && back.phase == .exited)
}

@Test func nothingIsPutBackOutsideAReattachToALiveProcess() throws {
  let saved = try #require(SavedSessionStatus.of(state(.running, phase: .ready), now: 2_000))
  let gone = SessionStateMachine.reduce(
    SessionState(kind: .agent(.claude), now: 5_000, options: .init(phase: .notStarted)), .reattached(exited: true),
    now: 5_000, lang: .zh)
  #expect(saved.restore(into: gone, now: 5_000) == gone)
  let starting = state(.idle, phase: .starting)
  #expect(saved.restore(into: starting, now: 5_000) == starting)
}

@Test func aReplyOnScreenIsReadOnTheWayBack() throws {
  let saved = try #require(SavedSessionStatus.of(state(.doneUnread, phase: .ready), now: 2_000))
  var viewed = reattached()
  viewed.viewing = true
  #expect(saved.restore(into: viewed, now: 5_000).status == .idle)
  #expect(saved.restore(into: reattached(), now: 5_000).status == .doneUnread)
}

// MARK: - TurnErrorScreen

private let rule = String(repeating: "─", count: 30)

@Test func theErrorRightAboveTheInputEndedTheTurn() {
  let claude = "❯ go\n\n∷ API Error: 400 Mock failure for the lab\n\n\(rule)\n❯ \n\(rule)\n  status"
  #expect(TurnErrorScreen.find(.agent(.claude), screen: claude) == "API Error: 400 Mock failure for the lab")
  let limit = "❯ go\n  ⎿  You've hit your session limit · resets 5:22pm\n\(rule)\n❯ \n\(rule)"
  #expect(TurnErrorScreen.find(.agent(.claude), screen: limit) == "You've hit your session limit · resets 5:22pm")
  let codex = "› go\n\n■ stream disconnected before completion\n\n\n› Ask Codex to do anything\n\n  gpt-5"
  #expect(TurnErrorScreen.find(.agent(.codex), screen: codex) == "stream disconnected before completion")
}

@Test func anythingElseAboveTheInputIsNoError() {
  // An error of an earlier turn, a reply after it, Codex's Esc, no input in sight, another agent.
  let earlier = "∷ API Error: 500\n❯ again\n⏺ fine now\n\(rule)\n❯ \n\(rule)"
  #expect(TurnErrorScreen.find(.agent(.claude), screen: earlier) == nil)
  let esc = "› go\n■ Conversation interrupted - tell the model what to do differently.\n› Ask Codex"
  #expect(TurnErrorScreen.find(.agent(.codex), screen: esc) == nil)
  #expect(TurnErrorScreen.find(.agent(.claude), screen: "∷ API Error: 500") == nil)
  #expect(TurnErrorScreen.find(.agent(.gemini), screen: "■ error\n› ") == nil)
  #expect(TurnErrorScreen.isLimit("You've hit your session limit") && !TurnErrorScreen.isLimit("API Error: 400 bad"))
}

@Test func aTerminalThatEndedIsNotKept() {
  let ended = state(.exited, phase: .exited)
  #expect(ended.ended)
  #expect(SavedSessionStatus.of(ended, now: 2_000) == nil)
}
