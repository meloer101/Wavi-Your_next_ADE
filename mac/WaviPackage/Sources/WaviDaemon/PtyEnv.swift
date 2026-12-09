// A PTY's environment, working directory and shell, ported from src/pty-host/env.ts.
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

func buildPtyEnv(_ base: [String: String], _ extra: [String: String] = [:]) -> [String: String] {
  var env: [String: String] = [:]
  let insideClaude = base["CLAUDECODE"] != nil
  for (key, value) in base {
    if stripped.contains(key) { continue }
    if insideClaude && isOuterClaudeSessionVar(key, value) { continue }
    env[key] = value
  }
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

/// Expands a leading `~`, and falls back to the home directory if the result is not an existing directory.
func resolveCwd(_ cwd: String, home: String, isDirectory: (String) -> Bool = defaultIsDirectory) -> String {
  var candidate = cwd
  if candidate == "~" {
    candidate = home
  } else if candidate.hasPrefix("~/") {
    candidate = (home as NSString).appendingPathComponent(String(candidate.dropFirst(2)))
  }
  return candidate.hasPrefix("/") && isDirectory(candidate) ? candidate : home
}

private func defaultIsDirectory(_ path: String) -> Bool {
  var isDirectory: ObjCBool = false
  return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
}

func resolveShell(_ env: [String: String]) -> (command: String, args: [String]) {
  let shell = env["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
  return (shell, ["-l"])
}

/// Node's `os.homedir()`: $HOME, else the user database.
func homeDirectory() -> String {
  if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty { return home }
  return NSHomeDirectory()
}
