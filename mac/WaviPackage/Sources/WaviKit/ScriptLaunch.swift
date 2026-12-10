// How a repository's scripts (RepoScripts.swift) run (PRD F4), the port of src/shared/script-launch.ts. Pure shell
// text: scripts are POSIX sh (`/bin/sh -e`, stop at the first failing command) whatever the user's own shell is; they
// still run inside the user's interactive login shell, so its PATH (nvm, Homebrew, …) applies. Replayed against
// Vectors/script-launch.json (src/shared/script-launch.vectors.test.ts).

public enum ScriptLaunch {
  /// OSC number the setup runner reports through (the agent's own markers use AgentLaunch.markerOsc).
  public static let markerOsc = 7772
  public static let setupDonePayload = "setup-done"

  public enum Marker: Equatable, Sendable {
    /// The setup script ended with this exit code (non-zero: the runner now waits for ↵ before going on).
    case setupExit(code: Int)
    /// The runner is done; the agent (or the shell) starts next.
    case setupDone
  }

  public static func parseMarker(_ payload: String) -> Marker? {
    if payload.jsEquals(setupDonePayload) { return .setupDone }
    // /^setup;(\d{1,3})$/
    let prefix = "setup;"
    guard payload.jsStarts(with: prefix) else { return nil }
    let digits = Array(payload.utf16.dropFirst(prefix.utf16.count))
    guard (1...3).contains(digits.count), digits.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
    return .setupExit(code: digits.reduce(0) { $0 * 10 + Int($1 - 0x30) })
  }

  /// Runs the setup script ($1) and reports how it went. A failure (or ⌃C, which only stops the script) waits for ↵ so
  /// its output can be read before the agent's TUI takes the screen; the strip under the session sends that ↵ too.
  /// Both texts sit inside printf formats in single quotes: no `'`, and `%s` is the exit code.
  static func setupRunner(_ lang: Lang) -> String {
    let running = localized("[运行 setup 脚本 · .tr/settings.toml]", lang)
    let failed = localized("[setup 脚本失败，退出码 \("%s") · 按回车继续]", lang)
    return [
      "trap : INT",
      #"printf '\033[2m"# + running + #"\033[0m\n'"#,
      #"/bin/sh -ec "$1""#,
      "code=$?",
      #"printf '\033]"# + String(markerOsc) + #";setup;%s\007' "$code""#,
      #"if [ "$code" -ne 0 ]; then"#,
      #"  printf '\n\033[2m"# + failed + #"\033[0m' "$code""#,
      "  read -r _ || true",
      #"  printf '\n'"#,
      "fi",
      #"printf '\033]"# + String(markerOsc) + ";" + setupDonePayload + #"\007'"#,
    ].joined(separator: "\n")
  }

  /// One command (valid in sh, bash, zsh and fish) that runs the setup script before whatever follows it.
  public static func setupCommand(_ script: String, lang: Lang) -> String {
    "/bin/sh -c \(AgentLaunch.shellQuote(setupRunner(lang))) tr-setup \(AgentLaunch.shellQuote(script))"
  }

  /// Login-shell arguments for the Run button's terminal (and a captured run): the script and nothing after it, so the
  /// process ends with the script (its exit code is the terminal's).
  public static func runShellArgs(_ script: String) -> [String] {
    ["-l", "-i", "-c", "/bin/sh -ec \(AgentLaunch.shellQuote(script))"]
  }

  /// Stdout and stderr kept from a captured script (the merge test), in UTF-16 units. The tail, so a long run stays
  /// bounded.
  public static let maxOutput = 8 * 1024

  /// Appends `chunk` and, past `maxOutput`, keeps the tail. A cut that lands mid-line drops that partial first line
  /// when a later newline exists, so the sheet shows whole lines. A cut inside a surrogate pair leaves U+FFFD where
  /// the JS keeps the lone half.
  public static func appendOutput(_ current: String, _ chunk: String) -> String {
    let next = current + chunk
    let count = next.utf16.count
    if count <= maxOutput { return next }
    let cut = Array(next.utf16.suffix(maxOutput))
    guard let newline = cut.firstIndex(of: 0x0A), newline != cut.count - 1 else {
      return String(decoding: cut, as: UTF16.self)
    }
    return String(decoding: cut[(newline + 1)...], as: UTF16.self)
  }
}
