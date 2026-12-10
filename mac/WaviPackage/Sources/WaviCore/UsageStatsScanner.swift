// 设置 · 额度's token statistics (PRD F11 · 额度页): finds and reads every agent's logs into one UsageDataset, the port
// of src/main/usage-stats/{scanner,service}.ts, sources/{index,files,opencode}.ts and the worker thread. The line
// parsing is WaviKit's (UsageRecords.swift). A file's records are kept in memory by its size + mtime signature, so a
// later scan reads only the files that changed; a file that is gone drops out. Nothing is written to disk.
import Foundation
import SQLite3
import Synchronization
import WaviKit

/// Where each agent's logs live.
public struct StatsDirs: Hashable, Sendable {
  public var home: String
  /// `projects` under ~/.claude and $CLAUDE_CONFIG_DIR.
  public var claudeProjects: [String]
  /// $CODEX_HOME or ~/.codex.
  public var codexHome: String
  /// ~/.local/share/opencode (or $XDG_DATA_HOME/opencode).
  public var opencodeData: String
  public var piSessions: String
  public var grokSessions: String

  public init(
    home: String, claudeProjects: [String], codexHome: String, opencodeData: String, piSessions: String,
    grokSessions: String
  ) {
    self.home = home
    self.claudeProjects = claudeProjects
    self.codexHome = codexHome
    self.opencodeData = opencodeData
    self.piSessions = piSessions
    self.grokSessions = grokSessions
  }

  /// Every log folder under one home; `TR_USAGE_STATS_HOME` puts them all there (e2e runs never read the real logs),
  /// and the agents' own overrides are ignored then.
  public static func defaults(
    environment: [String: String] = ProcessInfo.processInfo.environment, realHome: String = NSHomeDirectory()
  ) -> StatsDirs {
    func absolute(_ key: String, _ env: [String: String]) -> String? {
      guard let value = env[key], value.hasPrefix("/") else { return nil }
      return value
    }
    let pinned = absolute("TR_USAGE_STATS_HOME", environment)
    let env = pinned == nil ? environment : [:]
    let home = pinned ?? realHome
    var claude = [NodePath.join(home, ".claude", "projects")]
    if let config = absolute("CLAUDE_CONFIG_DIR", env) {
      let projects = NodePath.join(config, "projects")
      if !claude.contains(projects) { claude.append(projects) }
    }
    return StatsDirs(
      home: home, claudeProjects: claude, codexHome: absolute("CODEX_HOME", env) ?? NodePath.join(home, ".codex"),
      opencodeData: NodePath.join(absolute("XDG_DATA_HOME", env) ?? NodePath.join(home, ".local", "share"), "opencode"),
      // As src/main/gui/history.ts piSessionsDir.
      piSessions: NodePath.join(
        absolute("PI_CODING_AGENT_DIR", env) ?? NodePath.join(home, ".pi", "agent"), "sessions"),
      grokSessions: NodePath.join(home, ".grok", "sessions"))
  }
}

/// Node's `path.join` (POSIX): the parts joined with `/`, then `.`, `..` and repeated slashes resolved.
enum NodePath {
  static func join(_ parts: String...) -> String {
    let joined = parts.filter { !$0.isEmpty }.joined(separator: "/")
    guard !joined.isEmpty else { return "." }
    let absolute = joined.hasPrefix("/")
    var segments: [Substring] = []
    for segment in joined.split(separator: "/", omittingEmptySubsequences: true) {
      if segment == "." { continue }
      if segment == ".." {
        if let last = segments.last, last != ".." {
          segments.removeLast()
        } else if !absolute {
          segments.append(segment)
        }
        continue
      }
      segments.append(segment)
    }
    let body = segments.joined(separator: "/")
    let path = absolute ? "/" + body : (body.isEmpty ? "." : body)
    return joined.hasSuffix("/") && !body.isEmpty ? path + "/" : path
  }
}

/// A log file and what tells a changed file from an unchanged one.
struct UsageLogFile: Hashable {
  var path: String
  var signature: String
}

/// Reads the agents' logs. Not thread-safe: UsageStatsService keeps one on its own queue.
public final class UsageScanner: @unchecked Sendable {
  let dirs: StatsDirs
  let zone: TimeZone
  private var cache: [String: (signature: String, records: [StoredUsageRecord])] = [:]
  /// Files read (not answered from the cache), for the tests.
  private(set) var reads = 0

  /// Walks a log folder this deep (symlinks are not followed).
  static let maxDepth = 6
  static let openCodeDatabase = "opencode.db"

  public init(dirs: StatsDirs, zone: TimeZone = .current) {
    self.dirs = dirs
    self.zone = zone
  }

  public func scan() -> UsageDataset {
    var seen = Set<String>()
    var results: [[StoredUsageRecord]] = []
    for agent in StatsAgent.allCases {
      for file in list(agent) {
        let key = "\(agent.rawValue)\0\(file.path)"
        seen.insert(key)
        if let cached = cache[key], cached.signature == file.signature {
          results.append(cached.records)
          continue
        }
        // Unreadable (permissions, a database being migrated, a file deleted mid-scan): the rest goes on.
        guard let records = try? read(agent, file.path) else { continue }
        reads += 1
        cache[key] = (file.signature, records)
        results.append(records)
      }
    }
    for key in cache.keys where !seen.contains(key) { cache[key] = nil }
    return UsageLogParser.merge(results, zone: zone)
  }

  func list(_ agent: StatsAgent) -> [UsageLogFile] {
    switch agent {
    case .claude: dirs.claudeProjects.flatMap { Self.jsonlFiles($0) { _ in true } }
    case .codex:
      ["sessions", "archived_sessions"].flatMap {
        Self.jsonlFiles(NodePath.join(dirs.codexHome, $0)) { $0.hasPrefix("rollout-") }
      }
    case .opencode: Self.openCodeFile(NodePath.join(dirs.opencodeData, Self.openCodeDatabase)).map { [$0] } ?? []
    case .pi: Self.jsonlFiles(dirs.piSessions) { _ in true }
    case .grok: Self.jsonlFiles(dirs.grokSessions) { $0 == "updates.jsonl" }
    }
  }

  func read(_ agent: StatsAgent, _ path: String) throws -> [StoredUsageRecord] {
    var parser = UsageLogParser(agent: agent, path: path, home: dirs.home)
    if agent == .opencode {
      try Self.readOpenCode(path) { parser.feedOpenCode(session: $0, data: $1, directory: $2) }
    } else {
      try Self.forEachLine(path) { parser.feed(line: $0) }
    }
    return parser.finish()
  }

  /// The `.jsonl` files under `root` whose name `keep` takes, each with its size + mtime.
  static func jsonlFiles(_ root: String, keep: (String) -> Bool) -> [UsageLogFile] {
    var out: [UsageLogFile] = []
    func walk(_ dir: String, _ depth: Int) {
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
      for name in names.sorted() {
        let path = (dir as NSString).appendingPathComponent(name)
        var info = stat()
        guard lstat(path, &info) == 0 else { continue }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
          if depth < maxDepth { walk(path, depth + 1) }
        case S_IFREG where name.hasSuffix(".jsonl") && keep(name):
          out.append(UsageLogFile(path: path, signature: signature(info)))
        default:
          break
        }
      }
    }
    walk(root, 0)
    return out
  }

  static func signature(_ info: stat) -> String {
    "\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
  }

  /// OpenCode's database with its write-ahead log in the signature (a write may sit in the WAL alone).
  static func openCodeFile(_ path: String) -> UsageLogFile? {
    var db = stat()
    guard stat(path, &db) == 0 else { return nil }
    var wal = stat()
    let walSignature = stat(path + "-wal", &wal) == 0 ? signature(wal) : "0:0"
    return UsageLogFile(path: path, signature: "\(signature(db)):\(walSignature)")
  }

  /// Each line of a file, read in chunks (a log can be hundreds of MB).
  static func forEachLine(_ path: String, _ body: (String) -> Void) throws {
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    var splitter = UsageLineSplitter()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
      for line in splitter.push(chunk) { body(line) }
    }
    for line in splitter.finish() { body(line) }
  }

  struct SQLiteError: Error, CustomStringConvertible {
    var description: String
  }

  /// OpenCode's assistant messages with their session's directory, opened read-only, one row at a time.
  static func readOpenCode(_ path: String, _ row: (String?, String?, String?) -> Void) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      throw SQLiteError(description: String(cString: sqlite3_errmsg(db)))
    }
    let query =
      "SELECT m.session_id AS session, m.data AS data, s.directory AS directory FROM message m "
      + "LEFT JOIN session s ON s.id = m.session_id"
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
      throw SQLiteError(description: String(cString: sqlite3_errmsg(db)))
    }
    func text(_ column: Int32) -> String? {
      guard sqlite3_column_type(statement, column) != SQLITE_NULL, let value = sqlite3_column_text(statement, column)
      else { return nil }
      return String(cString: value)
    }
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { return }
      guard step == SQLITE_ROW else { throw SQLiteError(description: String(cString: sqlite3_errmsg(db))) }
      row(text(0), text(1), text(2))
    }
  }
}

/// The 额度 page's figures on demand (the TS IPC `agentGetUsageStats`; service.ts + worker.ts). One scan at a time:
/// callers share it. A scan that takes longer than the limit fails this call only: the background scan goes on and keeps
/// its cache, so the next call (which joins a scan still running) gets the figures. Scans run on a background queue.
public actor UsageStatsService {
  public static let scanTimeoutMs = 60_000.0

  public struct TimedOut: Error, CustomStringConvertible {
    public var description: String { "scan timed out" }
  }

  private let scanBody: @Sendable () throws -> UsageDataset
  private let timeoutMs: Double
  private let log: @Sendable (String) -> Void
  private let queue = DispatchQueue(label: "app.wavi.usage-stats", qos: .utility)
  /// The scan itself (worker.ts `running`): outlives a call that timed out.
  private var running: Task<UsageDataset, any Error>?
  /// The callers' shared wait with its time limit (service.ts `inFlight`).
  private var inFlight: Task<UsageDataset, any Error>?

  /// Scans `dirs` (the real log folders by default).
  public init(
    dirs: StatsDirs = .defaults(), zone: TimeZone = .current, timeoutMs: Double = scanTimeoutMs,
    log: @escaping @Sendable (String) -> Void = { print("[usage-stats] \($0)") }
  ) {
    let scanner = UsageScanner(dirs: dirs, zone: zone)
    self.init(scan: { scanner.scan() }, timeoutMs: timeoutMs, log: log)
  }

  /// With the scan itself given (tests).
  init(
    scan: @escaping @Sendable () throws -> UsageDataset, timeoutMs: Double,
    log: @escaping @Sendable (String) -> Void
  ) {
    scanBody = scan
    self.timeoutMs = timeoutMs
    self.log = log
  }

  public func scan() async throws -> UsageDataset {
    let wait = inFlight ?? startWait()
    return try await wait.value
  }

  private func startWait() -> Task<UsageDataset, any Error> {
    let scan = running ?? startScan()
    let timeoutMs = timeoutMs
    let log = log
    let wait = Task {
      do {
        return try await firstOf(scan, timeoutMs: timeoutMs)
      } catch is TimedOut {
        log("scan took longer than \(Int(timeoutMs)) ms; it goes on")
        throw TimedOut()
      } catch {
        log("scan failed: \(error)")
        throw error
      }
    }
    inFlight = wait
    Task {
      _ = try? await wait.value
      self.waitFinished(wait)
    }
    return wait
  }

  private func startScan() -> Task<UsageDataset, any Error> {
    let body = scanBody
    let queue = queue
    let scan = Task {
      try await withCheckedThrowingContinuation { (done: CheckedContinuation<UsageDataset, any Error>) in
        queue.async { done.resume(with: Result { try body() }) }
      }
    }
    running = scan
    Task {
      _ = try? await scan.value
      self.scanFinished(scan)
    }
    return scan
  }

  private func waitFinished(_ task: Task<UsageDataset, any Error>) {
    if inFlight == task { inFlight = nil }
  }

  private func scanFinished(_ task: Task<UsageDataset, any Error>) {
    if running == task { running = nil }
  }
}

/// The scan's result, or TimedOut after `timeoutMs`, whichever comes first; the scan itself is not cancelled.
private func firstOf(_ scan: Task<UsageDataset, any Error>, timeoutMs: Double) async throws -> UsageDataset {
  try await withCheckedThrowingContinuation { cont in
    let once = FirstResult(cont)
    let timer = Task {
      try await Task.sleep(for: .milliseconds(Int(timeoutMs)))
      once.resume(.failure(UsageStatsService.TimedOut()))
    }
    Task {
      do {
        once.resume(.success(try await scan.value))
      } catch {
        once.resume(.failure(error))
      }
      timer.cancel()
    }
  }
}

/// A continuation that the first of several racers resumes; the others' results are dropped.
final class FirstResult<T: Sendable>: Sendable {
  private let pending: Mutex<CheckedContinuation<T, any Error>?>

  init(_ cont: CheckedContinuation<T, any Error>) {
    pending = Mutex(cont)
  }

  /// True for the result that resumed the continuation.
  @discardableResult
  func resume(_ result: Result<T, any Error>) -> Bool {
    pending.withLock { cont in
      guard let resuming = cont else { return false }
      cont = nil
      resuming.resume(with: result)
      return true
    }
  }
}
