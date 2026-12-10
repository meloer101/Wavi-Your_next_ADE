// 设置 · 指令 (PRD F27): which user-level instruction file each agent reads, and the rows the pane lists. The port of
// src/shared/instruction-files.ts (PRD §6.21). Pure: the paths come from the agent specs, and the caller says which of
// them exist. Replayed against Vectors/instruction-files.json; WaviCore's InstructionFileService reads and writes them.

/// One row of the pane: a distinct file and every installed agent that reads it.
public struct InstructionFileRow: Hashable, Sendable {
  /// As shown: `~/…`.
  public var path: String
  public var exists: Bool
  /// Every installed agent that reads this file, in `CliAgent.allCases` order; never empty.
  public var agents: [CliAgent]

  public init(path: String, exists: Bool, agents: [CliAgent]) {
    self.path = path
    self.exists = exists
    self.agents = agents
  }
}

public struct InstructionFileContent: Hashable, Sendable {
  /// Empty when the file does not exist.
  public var text: String
  public var exists: Bool

  public init(text: String, exists: Bool) {
    self.text = text
    self.exists = exists
  }
}

/// What `read` answers: also the file it read, as shown (`~/…`), which may be another than the row's by now.
public struct InstructionFileRead: Hashable, Sendable {
  public var text: String
  public var exists: Bool
  public var path: String

  public init(text: String, exists: Bool, path: String) {
    self.text = text
    self.exists = exists
    self.path = path
  }
}

/// `exists` is what the disk says after the write: an empty first write creates nothing.
public enum InstructionWriteResult: Hashable, Sendable {
  case written(exists: Bool)
  case failed
}

/// The watched file's content on disk changed.
public struct InstructionFileChange: Hashable, Sendable {
  public var agent: CliAgent
  public var text: String
  public var exists: Bool

  public init(agent: CliAgent, text: String, exists: Bool) {
    self.agent = agent
    self.text = text
    self.exists = exists
  }
}

public enum InstructionFiles {
  /// The file `agent` reads, relative to the home directory: its first candidate that exists, else its last. Nil for an
  /// agent without one.
  public static func fileOf(_ agent: CliAgent, exists: (String) -> Bool) -> String? {
    guard let candidates = agent.spec.instructionFile else { return nil }
    return candidates.first(where: exists) ?? candidates.last
  }

  /// One row per distinct file among the installed agents; agents that share a file share its row.
  public static func rows(
    installed: [CliAgent: Bool], exists: @escaping (String) -> Bool,
    fileOf: (CliAgent, (String) -> Bool) -> String? = InstructionFiles.fileOf
  ) -> [InstructionFileRow] {
    var rows: [InstructionFileRow] = []
    var index: [String: Int] = [:]
    for agent in CliAgent.allCases where installed[agent] == true {
      guard let file = fileOf(agent, exists) else { continue }
      if let at = index[file] {
        rows[at].agents.append(agent)
      } else {
        index[file] = rows.count
        rows.append(InstructionFileRow(path: "~/\(file)", exists: exists(file), agents: [agent]))
      }
    }
    return rows
  }
}
