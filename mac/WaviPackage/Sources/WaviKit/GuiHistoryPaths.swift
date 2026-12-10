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
    var claude = [PosixPath.join(home, ".claude", "projects")]
    if let dir = env["CLAUDE_CONFIG_DIR"], PosixPath.isAbsolute(dir) {
      let projects = PosixPath.join(dir, "projects")
      if !claude.contains(where: { PosixPath.same($0, projects) }) { claude.append(projects) }
    }
    let codexHome = env["CODEX_HOME"].flatMap { PosixPath.isAbsolute($0) ? $0 : nil } ?? PosixPath.join(home, ".codex")
    return AgentDataDirs(claudeProjects: claude, codexHome: codexHome)
  }

  /// A transcript path from a hook payload, accepted only inside Claude's projects directory.
  public static func claudeTranscriptPath(_ raw: String?, dirs: AgentDataDirs) -> String? {
    guard let raw, PosixPath.isAbsolute(raw), raw.utf8.reversed().starts(with: ".jsonl".utf8.reversed()),
      !raw.utf8.contains(0)
    else { return nil }
    let path = PosixPath.normalize(raw)
    return dirs.claudeProjects.contains { path.utf8.starts(with: ($0 + "/").utf8) } ? path : nil
  }

  /// Pi's sessions folder: `$PI_CODING_AGENT_DIR/sessions` or ~/.pi/agent/sessions (Paseo session-descriptor.ts).
  public static func piSessionsDir(env: [String: String], home: String) -> String {
    let agentDir =
      env["PI_CODING_AGENT_DIR"].flatMap { PosixPath.isAbsolute($0) ? $0 : nil } ?? PosixPath.join(home, ".pi", "agent")
    return PosixPath.join(agentDir, "sessions")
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

/// Node's `path.posix` `isAbsolute`, `normalize` and `join`, for paths built the way the TS builds them. Strings are
/// compared by their bytes, as JS compares them, not by Swift's canonical equivalence.
public enum PosixPath {
  /// The same string, byte for byte.
  public static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

  public static func isAbsolute(_ path: String) -> Bool { path.utf8.first == UInt8(ascii: "/") }

  /// `.` and `..` resolved, repeated slashes collapsed, a trailing slash kept; `..` above the root of an absolute
  /// path is dropped.
  public static func normalize(_ path: String) -> String {
    if path.isEmpty { return "." }
    let absolute = isAbsolute(path)
    let trailing = path.utf8.last == UInt8(ascii: "/")
    var parts: [String] = []
    for slice in path.unicodeScalars.split(separator: "/") {
      let part = String(String.UnicodeScalarView(slice))
      if same(part, ".") { continue }
      if same(part, "..") {
        if let last = parts.last, !same(last, "..") {
          parts.removeLast()
        } else if !absolute {
          parts.append(part)
        }
        continue
      }
      parts.append(part)
    }
    var out = parts.joined(separator: "/")
    if out.isEmpty {
      if absolute { return "/" }
      return trailing ? "./" : "."
    }
    if trailing { out += "/" }
    return absolute ? "/" + out : out
  }

  /// The non-empty parts joined with `/`, then normalized (`.` when nothing is left).
  public static func join(_ parts: String...) -> String {
    let joined = parts.filter { !$0.isEmpty }.joined(separator: "/")
    return joined.isEmpty ? "." : normalize(joined)
  }
}
