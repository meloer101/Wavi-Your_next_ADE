// Whether a Codex config.toml sets `sandbox_mode` (src/main/dispatch/leader.ts `setsSandboxMode`, PRD F21 v1.198 ·
// 不改代码): at the top, or in the profile its `profile` key selects. Codex ignores a leader's read-only permission
// profile then, so the new-session panel does not offer Codex as leader. The file is read with the smol-toml port
// (`Toml`); one that does not parse is searched for the key on any line, as in the TS.

public enum CodexSandboxMode {
  public static func isSet(inConfig toml: String) -> Bool {
    let config: TomlTable
    do {
      config = try Toml.parse(toml)
    } catch {
      return lineSearch(toml)
    }
    if config["sandbox_mode"] != nil { return true }
    guard case .string(let profile)? = config["profile"], case .table(let profiles)? = config["profiles"],
      case .table(let chosen)? = profiles[profile]
    else { return false }
    return chosen["sandbox_mode"] != nil
  }

  /// `$CODEX_HOME/config.toml` when CODEX_HOME is an absolute path, else `<home>/.codex/config.toml` (leader.ts
  /// `codexConfigPath`).
  public static func configPath(env: [String: String], home: String) -> String {
    let codexHome = env["CODEX_HOME"].flatMap { NodePath.isAbsolute($0) ? $0 : nil } ?? NodePath.join(home, ".codex")
    return NodePath.join(codexHome, "config.toml")
  }

  /// `/^\s*sandbox_mode\s*=/m`: JavaScript's `^` with the `m` flag starts after any line terminator, and `\s` spans
  /// line terminators too.
  static func lineSearch(_ toml: String) -> Bool {
    let units = Array(toml.utf16)
    let key = Array("sandbox_mode".utf16)
    for start in units.indices.filter({ $0 == 0 || isLineTerminator(units[$0 - 1]) }) + [units.count] {
      var at = start
      while at < units.count && JSText.isWhitespace(units[at]) { at += 1 }
      guard units[at...].starts(with: key) else { continue }
      at += key.count
      while at < units.count && JSText.isWhitespace(units[at]) { at += 1 }
      if at < units.count && units[at] == 0x3D { return true }
    }
    return false
  }

  private static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }
}
