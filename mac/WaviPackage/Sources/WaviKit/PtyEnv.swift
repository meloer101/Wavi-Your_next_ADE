// A PTY's environment and shell, ported from src/pty-host/env.ts: what the daemon gives terminals and what the app
// gives the programs it starts the way a terminal would (scripts, the agents' one-shot runs).
import Foundation

/// Variables from the app's own environment that must not leak into user shells.
private let stripped: Set<String> = [
  "ELECTRON_RUN_AS_NODE", "ELECTRON_RENDERER_URL", "ELECTRON_NO_ATTACH_CONSOLE", "NODE_OPTIONS", "CLAUDECODE",
  // Who is calling, as Claude reports it to Anthropic (PRD §6.17): a TUI here is `cli`.
  "CLAUDE_CODE_ENTRYPOINT",
]

/// The app was started from inside a Claude Code session: everything that session put in the environment describes it,
/// not the user. Only then are its markers dropped. CLAUDE_CONFIG_DIR is the user's choice of config either way.
private func isOuterClaudeSessionVar(_ key: String, _ value: String) -> Bool {
  if key == "CLAUDE_CONFIG_DIR" { return false }
  if key.hasPrefix("CLAUDE_") { return true }
  if key == "ANTHROPIC_BASE_URL" { return true }
  return key == "AI_AGENT" || key == "BAGGAGE" || (key == "GIT_EDITOR" && value == "true")
}

/// `env` without what an outer Claude Code session put there; `env` itself when there is none.
public func withoutOuterClaudeSession(_ env: [String: String]) -> [String: String] {
  guard env["CLAUDECODE"] != nil else { return env }
  return env.filter { $0.key != "CLAUDECODE" && !isOuterClaudeSessionVar($0.key, $0.value) }
}

public func buildPtyEnv(_ base: [String: String], _ extra: [String: String] = [:]) -> [String: String] {
  var env = withoutOuterClaudeSession(base).filter { !stripped.contains($0.key) }
  env.merge(extra) { _, new in new }

  func isUTF8(_ value: String?) -> Bool {
    value?.range(of: "utf-?8", options: [.regularExpression, .caseInsensitive]) != nil
  }
  if !isUTF8(env["LANG"]) { env["LANG"] = "en_US.UTF-8" }
  if env["LC_ALL"] != nil && !isUTF8(env["LC_ALL"]) { env["LC_ALL"] = nil }

  env["TERM"] = "xterm-256color"
  env["COLORTERM"] = "truecolor"
  env["TERM_PROGRAM"] = "Wavi"
  return env
}

/// The user's login shell from `env` (zsh unless SHELL is absolute) and its arguments.
public func resolveShell(_ env: [String: String]) -> (command: String, args: [String]) {
  let shell = env["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
  return (shell, ["-l"])
}
