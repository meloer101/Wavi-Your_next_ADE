// Where the agents keep their own conversations, for reading a GUI session's earlier conversation back (PRD F23 历史):
// Claude's projects folders and Codex's home (port of `AgentDataDirs`, `defaultAgentDataDirs` and
// `claudeTranscriptPath` of src/main/hooks/agent-title.ts) and Pi's sessions folder (`piSessionsDir`,
// `piSessionFolder` of src/main/gui/history.ts). Pure: the environment and the home folder come in as arguments.
// Replayed against Vectors/gui-history.json.

public struct AgentDataDirs: Hashable, Sendable {
  /// `projects` under $CLAUDE_CONFIG_DIR or ~/.claude.
  public var claudeProjects: [String]
  /// $CODEX_HOME or ~/.codex.
  public var codexHome: String

  public init(claudeProjects: [String], codexHome: String) {
    self.claudeProjects = claudeProjects
    self.codexHome = codexHome
  }
}

public enum GuiHistoryPaths {
  public static func defaultAgentDataDirs(env: [String: String], home: String) -> AgentDataDirs {
    var claude = [NodePath.join(home, ".claude", "projects")]
    if let dir = env["CLAUDE_CONFIG_DIR"], NodePath.isAbsolute(dir) {
      let projects = NodePath.join(dir, "projects")
      if !claude.contains(where: { $0.jsEquals(projects) }) { claude.append(projects) }
    }
    let codexHome = env["CODEX_HOME"].flatMap { NodePath.isAbsolute($0) ? $0 : nil } ?? NodePath.join(home, ".codex")
    return AgentDataDirs(claudeProjects: claude, codexHome: codexHome)
  }

  /// A transcript path from a hook payload, accepted only inside Claude's projects directory.
  public static func claudeTranscriptPath(_ raw: String?, dirs: AgentDataDirs) -> String? {
    guard let raw, NodePath.isAbsolute(raw), raw.utf8.reversed().starts(with: ".jsonl".utf8.reversed()),
      !raw.utf8.contains(0)
    else { return nil }
    let path = NodePath.normalize(raw)
    return dirs.claudeProjects.contains { path.utf8.starts(with: ($0 + "/").utf8) } ? path : nil
  }

  /// Pi's sessions folder: `$PI_CODING_AGENT_DIR/sessions` or ~/.pi/agent/sessions (Paseo session-descriptor.ts).
  public static func piSessionsDir(env: [String: String], home: String) -> String {
    let agentDir =
      env["PI_CODING_AGENT_DIR"].flatMap { NodePath.isAbsolute($0) ? $0 : nil } ?? NodePath.join(home, ".pi", "agent")
    return NodePath.join(agentDir, "sessions")
  }

  /// Pi's folder name for a working folder (session-manager.js `getDefaultSessionDirPath`, 0.84.1).
  public static func piSessionFolder(_ cwd: String) -> String {
    var rest = Substring(cwd).unicodeScalars
    if rest.first == "/" || rest.first == "\\" { rest = rest.dropFirst() }
    var name = String.UnicodeScalarView()
    for c in rest { name.append(c == "/" || c == "\\" || c == ":" ? "-" : c) }
    return "--\(String(name))--"
  }
}
