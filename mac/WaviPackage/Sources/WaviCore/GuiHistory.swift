// A GUI session's earlier conversation, rebuilt from the agent's own transcript (PRD F23 历史) with the phone's parser
// (WaviKit TranscriptChat): when it is resumed, and when a reattached process kept too few lines to replay. Claude's
// JSONL under ~/.claude/projects, Codex's rollout under ~/.codex/sessions, Pi's session file under
// ~/.pi/agent/sessions (read with PiRpc). Port of src/main/gui/history.ts: the folders come in as arguments
// (GuiHistoryPaths.defaultAgentDataDirs / piSessionsDir); the async functions read off the caller's actor.
import Foundation
import WaviKit

/// A transcript to read: Claude's format for `.claude`, Codex's for any other agent (the TS takes only these two).
public struct TranscriptSource: Hashable, Sendable {
  public var agent: CliAgent
  public var path: String

  public init(agent: CliAgent, path: String) {
    self.agent = agent
    self.path = path
  }
}

/// An edited Claude message of the current branch with its earlier versions as chat, oldest first.
public struct ClaudeBranch: Hashable, Sendable {
  /// The message's uuid; nil when its line has none (the TS leaves the field undefined).
  public var messageId: String?
  public var older: [[ChatItem]]

  public init(messageId: String?, older: [[ChatItem]]) {
    self.messageId = messageId
    self.older = older
  }
}

public enum GuiHistory {
  /// Like the phone's first read (remote/feed.ts): the newest part of a long transcript.
  static let readBytes = 32 * 1024 * 1024
  /// Day folders looked at when searching Codex's rollouts for a thread (newest first).
  static let maxDayDirs = 400
  /// Folders of Pi's sessions folder looked at (one per working folder).
  static let maxPiDirs = 2_000
  /// Earlier versions kept per edited message, and edited messages read (the newest ones).
  static let maxVersions = 9
  static let maxBranches = 50

  /// `<projects>/<cwd with every non-alphanumeric as ->/<id>.jsonl`, for the folder as given and as resolved.
  public static func claudeTranscriptFor(_ cwd: String, agentSessionId: String, dirs: AgentDataDirs) -> String? {
    let folders = asGivenAndResolved(cwd)
    for root in dirs.claudeProjects {
      for folder in folders {
        let raw = PosixPath.join(root, claudeProjectFolder(folder), "\(agentSessionId).jsonl")
        if let path = GuiHistoryPaths.claudeTranscriptPath(raw, dirs: dirs),
          FileManager.default.fileExists(atPath: path)
        {
          return path
        }
      }
    }
    return nil
  }

  /// Claude's folder name for a working folder: every UTF-16 unit that is not an ASCII letter or digit is a `-`.
  static func claudeProjectFolder(_ cwd: String) -> String {
    String(
      decoding: cwd.utf16.map { unit -> UInt16 in
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
        default: 0x2D
        }
      }, as: UTF16.self)
  }

  /// Codex's rollout of a thread: `sessions/YYYY/MM/DD/rollout-<time>-<thread id>.jsonl`.
  @concurrent public static func codexRolloutFor(_ threadId: String, codexHome: String) async -> String? {
    let root = PosixPath.join(codexHome, "sessions")
    var looked = 0
    for year in numericDesc(root) {
      for month in numericDesc(PosixPath.join(root, year)) {
        for day in numericDesc(PosixPath.join(root, year, month)) {
          looked += 1
          if looked > maxDayDirs { return nil }
          let folder = PosixPath.join(root, year, month, day)
          guard let entries = readdir(folder) else { continue }
          if let entry = entries.first(where: {
            hasPrefix($0.name, "rollout-") && hasSuffix($0.name, "-\(threadId).jsonl")
          }) {
            return PosixPath.join(folder, entry.name)
          }
        }
      }
    }
    return nil
  }

  /// Pi's session file of a conversation: `<sessions>/--<cwd>--/<time>_<id>.jsonl` — in the folder of `cwd` (as given
  /// or resolved; Pi names it after its process's folder), else whichever folder holds it.
  @concurrent public static func piSessionFileFor(_ sessionId: String, sessionsDir: String, cwd: String? = nil) async
    -> String?
  {
    func find(_ folder: String) -> String? {
      guard
        let entry = readdir(PosixPath.join(sessionsDir, folder))?.first(where: {
          hasSuffix($0.name, "_\(sessionId).jsonl")
        })
      else { return nil }
      return PosixPath.join(sessionsDir, folder, entry.name)
    }
    // `if (cwd)`: an empty folder is none.
    if let cwd, !cwd.isEmpty {
      for folder in asGivenAndResolved(cwd) {
        if let hit = find(GuiHistoryPaths.piSessionFolder(folder)) { return hit }
      }
    }
    guard let entries = readdir(sessionsDir) else { return nil }
    for entry in entries.filter(\.isDirectory).prefix(maxPiDirs) {
      if let hit = find(entry.name) { return hit }
    }
    return nil
  }

  /// A Pi session file's conversation (its active branch).
  @concurrent public static func readPiHistory(_ path: String, cwd: String, keep: KeepImage? = nil, lang: Lang) async
    -> [ChatItem]?
  {
    guard let lines = readLines(path) else { return nil }
    return PiRpc.historyItems(PiRpc.branchMessages(lines), cwd: cwd, keep: keep, lang: lang)
  }

  /// Every chat item of a transcript; for Claude only its current branch (an edit leaves the cut turns in the file).
  /// `keepImage` keeps the pictures sent inline as files.
  @concurrent public static func readTranscript(_ source: TranscriptSource, keepImage: KeepImage? = nil, lang: Lang)
    async -> [ChatItem]?
  {
    guard let lines = readLines(source.path) else { return nil }
    let keep = source.agent == .claude ? ClaudeRewind.currentBranch(lines.map(parseRow)) : nil
    let parser = TranscriptChat.createChatParser(source.agent, lang: lang, keep: keepImage)
    for (i, line) in lines.enumerated() where keep?[i] ?? true {
      _ = parser.push(line)
    }
    return parser.items
  }

  /// Claude: the edited messages of the current branch with their earlier versions as chat (ClaudeRewind
  /// branchVersions).
  @concurrent public static func claudeBranches(_ path: String, keepImage: KeepImage? = nil, lang: Lang) async
    -> [ClaudeBranch]
  {
    guard let lines = readLines(path) else { return [] }
    return ClaudeRewind.branchVersions(lines.map(parseRow)).suffix(maxBranches)
      .map { version in
        ClaudeBranch(
          messageId: version.current,
          older: version.older.suffix(maxVersions).map { indexes in
            let parser = TranscriptChat.createChatParser(.claude, lang: lang, keep: keepImage)
            for i in indexes { _ = parser.push(lines[i]) }
            return parser.items
          })
      }
      .filter { branch in
        branch.older.allSatisfy { items in items.contains { if case .user = $0 { true } else { false } } }
      }
  }

  /// Claude: where `--resume-session-at` resumes to edit the prompt `messageId` (ClaudeRewind resumePointOf);
  /// `.unknown` when the transcript cannot be read.
  @concurrent public static func claudeResumePoint(_ path: String, messageId: String) async -> ClaudeResumePoint {
    guard let lines = readLines(path) else { return .unknown }
    return ClaudeRewind.resumePointOf(lines.map(parseRow), messageId)
  }

  // MARK: Reading files the way Node does

  /// A transcript's lines (its newest `readBytes`); nil when it cannot be read.
  static func readLines(_ path: String, maxBytes: Int = readBytes) -> [String]? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    do {
      let size = try handle.seekToEnd()
      let length = min(size, UInt64(maxBytes))
      try handle.seek(toOffset: size - length)
      var data = length > 0 ? try handle.read(upToCount: Int(length)) ?? Data() : Data()
      // Started mid-file: the first line is cut.
      if length < size, let newline = data.firstIndex(of: 0x0A) { data = data[(newline + 1)...] }
      // Split on the byte: a Swift Character would keep "\r\n" together.
      return data.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    } catch {
      return nil
    }
  }

  static func parseRow(_ line: String) -> JSONObject? { OrderedJSON.parse(line)?.object }

  /// The folder as given and, when it resolves, as resolved (a JS Set: no duplicate, insertion order).
  static func asGivenAndResolved(_ cwd: String) -> [String] {
    guard let real = realpath(cwd), !PosixPath.same(real, cwd) else { return [cwd] }
    return [cwd, real]
  }

  /// Node's `fs.realpathSync` (its JS implementation): symlinks resolved one part at a time, the case of each name kept
  /// as given (realpath(3) would change it to the case on disk). Nil when a part does not exist or links loop.
  static func realpath(_ path: String) -> String? {
    let absolute = PosixPath.isAbsolute(path) ? path : FileManager.default.currentDirectoryPath + "/" + path
    var parts = components(PosixPath.normalize(absolute))
    var resolved = ""
    var i = 0
    var links = 0
    while i < parts.count {
      let next = resolved + "/" + parts[i]
      var info = stat()
      guard lstat(next, &info) == 0 else { return nil }
      if info.st_mode & S_IFMT == S_IFLNK {
        links += 1
        guard links <= 64, let target = readlink(next) else { return nil }
        let base = PosixPath.isAbsolute(target) ? target : (resolved.isEmpty ? "/" : resolved) + "/" + target
        parts = components(PosixPath.normalize(base)) + parts[(i + 1)...]
        resolved = ""
        i = 0
        continue
      }
      resolved = next
      i += 1
    }
    return resolved.isEmpty ? "/" : resolved
  }

  private static func components(_ path: String) -> [String] {
    path.unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
  }

  private static func readlink(_ path: String) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let count = Darwin.readlink(path, &buffer, buffer.count - 1)
    guard count >= 0 else { return nil }
    return String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  struct DirEntry {
    let name: String
    let isDirectory: Bool
  }

  /// Node's `readdir` (libuv scandir): every name but `.` and `..`, sorted by its bytes; whether it is a directory
  /// from the entry's type, a symlink not followed. Nil when the folder cannot be read.
  static func readdir(_ path: String) -> [DirEntry]? {
    guard let dir = opendir(path) else { return nil }
    defer { closedir(dir) }
    var raw: [(bytes: [UInt8], type: UInt8)] = []
    while let entry = Darwin.readdir(dir) {
      let length = Int(entry.pointee.d_namlen)
      let bytes = withUnsafeBytes(of: entry.pointee.d_name) { Array($0.prefix(length)) }
      if bytes == [0x2E] || bytes == [0x2E, 0x2E] { continue }
      raw.append((bytes, entry.pointee.d_type))
    }
    raw.sort { $0.bytes.lexicographicallyPrecedes($1.bytes) }
    return raw.map { item in
      let name = String(decoding: item.bytes, as: UTF8.self)
      var isDirectory = Int32(item.type) == DT_DIR
      if Int32(item.type) == DT_UNKNOWN {
        var info = stat()
        isDirectory = lstat(path + "/" + name, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
      }
      return DirEntry(name: name, isDirectory: isDirectory)
    }
  }

  /// The names that are all ASCII digits, largest number first (ties keep their order).
  private static func numericDesc(_ path: String) -> [String] {
    let names = (readdir(path) ?? []).map(\.name).filter { name in
      !name.isEmpty && name.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }
    return names.enumerated()
      .sorted { a, b in
        let x = Double(a.element) ?? 0
        let y = Double(b.element) ?? 0
        return x != y ? x > y : a.offset < b.offset
      }
      .map(\.element)
  }

  private static func hasPrefix(_ s: String, _ prefix: String) -> Bool { s.utf8.starts(with: prefix.utf8) }

  private static func hasSuffix(_ s: String, _ suffix: String) -> Bool {
    s.utf8.reversed().starts(with: suffix.utf8.reversed())
  }
}

/// Where a GUI session reads its agent's own transcripts (the `history`, `resumePoint` and `branches` of
/// src/main/gui/index.ts): the folders come in, so tests point them at a temp home.
public struct GuiTranscripts: Sendable {
  public var dirs: AgentDataDirs
  public var piSessionsDir: String
  public var keepImage: KeepImage?
  public var lang: Lang

  public init(dirs: AgentDataDirs, piSessionsDir: String, keepImage: KeepImage? = nil, lang: Lang) {
    self.dirs = dirs
    self.piSessionsDir = piSessionsDir
    self.keepImage = keepImage
    self.lang = lang
  }

  /// The earlier conversation `agentSessionId` names (Claude, Codex, Pi); nil when there is none.
  public func history(_ agent: CliAgent, cwd: String, agentSessionId: String) async -> [ChatItem]? {
    switch agent {
    case .claude:
      guard let path = GuiHistory.claudeTranscriptFor(cwd, agentSessionId: agentSessionId, dirs: dirs) else {
        return nil
      }
      return await GuiHistory.readTranscript(
        TranscriptSource(agent: .claude, path: path), keepImage: keepImage, lang: lang)
    case .codex:
      guard let path = await GuiHistory.codexRolloutFor(agentSessionId, codexHome: dirs.codexHome) else { return nil }
      return await GuiHistory.readTranscript(
        TranscriptSource(agent: .codex, path: path), keepImage: keepImage, lang: lang)
    case .pi:
      guard let path = await GuiHistory.piSessionFileFor(agentSessionId, sessionsDir: piSessionsDir, cwd: cwd) else {
        return nil
      }
      return await GuiHistory.readPiHistory(path, cwd: cwd, keep: keepImage, lang: lang)
    default:
      return nil
    }
  }

  /// Claude: where an edit of the prompt `messageId` resumes to; `.unknown` for the other agents.
  public func resumePoint(_ agent: CliAgent, cwd: String, agentSessionId: String, messageId: String) async
    -> ClaudeResumePoint
  {
    guard agent == .claude, let path = GuiHistory.claudeTranscriptFor(cwd, agentSessionId: agentSessionId, dirs: dirs)
    else { return .unknown }
    return await GuiHistory.claudeResumePoint(path, messageId: messageId)
  }

  /// Claude: the edited messages with their earlier versions (Figma 90G′); none for the other agents.
  public func branches(_ agent: CliAgent, cwd: String, agentSessionId: String) async -> [GuiBranch] {
    guard agent == .claude, let path = GuiHistory.claudeTranscriptFor(cwd, agentSessionId: agentSessionId, dirs: dirs)
    else { return [] }
    // A message without a uuid is no chat message to match (the TS filters `undefined` out the same way).
    return await GuiHistory.claudeBranches(path, keepImage: keepImage, lang: lang).compactMap { branch in
      branch.messageId.map { GuiBranch(messageId: $0, older: branch.older) }
    }
  }
}
