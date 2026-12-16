// An API error that ended a turn, read from the agent's screen when no hook says so (PRD §6.6, §6.7): Codex sends no
// Stop and has no StopFailure for a failed turn, and a Claude session whose hooks do not work gets no StopFailure either;
// both then end the turn by their title or the self-heal, which alone would read as a normal 空闲. Measured with a
// local mock API answering 400 (2026-12-16): Claude 2.1.348 prints `∷ API Error: 400 <message>` (2.1.304 drew its
// usage-limit line with `⎿`) as the last thing above its input box; Codex 0.167.0 prints `■ <error>` above its `›`
// input line (and `■ Conversation interrupted …` after Esc, which is no error). Only the line right above the input
// counts, so an error from an earlier turn in the scrollback never does. The other CLIs were not measured: nil. Pure.

public enum TurnErrorScreen {
  private static let claudeError = JSRegex(#"^\s*[∷⎿]\s+((?:API Error|You've hit your|You're out of).*)$"#)
  private static let codexError = JSRegex(#"^\s*■\s+(.+)$"#)
  private static let codexInterrupted = JSRegex("interrupted", ignoreCase: true)
  private static let rule = JSRegex(#"^\s*─+\s*$"#)
  private static let limit = JSRegex(
    #"You've hit your|You're out of usage|usage limit|rate limit|\(429\)"#, ignoreCase: true)

  /// The error line that ended the last turn, without its mark; nil when the line above the input is anything else.
  public static func find(_ kind: AgentKind, screen: String) -> String? {
    let codex = kind == .agent(.codex)
    guard kind == .agent(.claude) || codex else { return nil }
    let lines = screen.jsSplit("\n")
    let input: Character = codex ? "›" : "❯"
    guard let at = lines.lastIndex(where: { JSText.trim($0).first == input }) else { return nil }
    guard
      let above = lines[..<at].last(where: { line in
        !JSText.trim(line).isEmpty && !rule.test(line)
      })
    else { return nil }
    if codex {
      guard let match = codexError.exec(above), !codexInterrupted.test(above) else { return nil }
      return match[1].map(JSText.trim)
    }
    return claudeError.exec(above)?[1].map(JSText.trim)
  }

  /// The turn ended in this error: 出错, the error as its line.
  public static func failed(_ state: SessionState, message: String) -> SessionState {
    state.with {
      $0.status = .error
      $0.currentAction = SessionStateMachine.clip(message)
      $0.toolAction = nil
      $0.clearAsks()
    }
  }

  /// Whether the error reads like a plan or rate limit (Claude's StopFailure `rate_limit`): whether it is one is still
  /// for the account's usage to say (LimitResume).
  public static func isLimit(_ message: String) -> Bool { limit.test(message) }
}
