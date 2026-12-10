// The 额度 page's log scan on disk (src/main/usage-stats/scanner.test.ts, service.test.ts; PRD F11): fixture logs of
// every source (Claude, Codex, OpenCode, Pi, Grok) in a temporary home, never the user's real ~/.claude, ~/.codex, …
import Foundation
import SQLite3
import Synchronization
import Testing
import WaviKit

@testable import WaviCore

/// A fresh home folder for one test, removed when it ends.
private final class TempHome: Sendable {
  let path: String

  init() throws {
    path = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-usage-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  var dirs: StatsDirs {
    StatsDirs(
      home: path, claudeProjects: [path + "/.claude/projects"], codexHome: path + "/.codex",
      opencodeData: path + "/.local/share/opencode", piSessions: path + "/.pi/agent/sessions",
      grokSessions: path + "/.grok/sessions")
  }

  /// Writes `text` at `relative` under the home, making its folders.
  func write(_ relative: String, _ text: String) throws {
    let file = path + "/" + relative
    try FileManager.default.createDirectory(
      atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: file))
  }
}

private let at = "2026-11-09T02:15:00.000Z"
private let atMs = 1_794_190_500_000.0

private func jsonl(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }

private func claudeLine(
  _ home: String, id: String, output: Int, session: String = "s1", timestamp: String = at, extra: String = ""
) -> String {
  #"{"type":"assistant","timestamp":"\#(timestamp)","sessionId":"\#(session)","cwd":"\#(home)/code/wavi/.claude/worktrees/x","requestId":"r","#
    + #""message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"#
    + #""cache_read_input_tokens":1000,"output_tokens":\#(output)}}\#(extra)}"#
}

private func sum(_ buckets: [UsageBucket], _ part: KeyPath<TokenSplit, Double>) -> Double {
  buckets.reduce(0) { $0 + $1.split[keyPath: part] }
}

/// OpenCode's database with one assistant message and one user message of session `o1`.
private func writeOpenCode(_ home: TempHome) throws {
  let dir = home.dirs.opencodeData
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  var db: OpaquePointer?
  #expect(sqlite3_open(dir + "/opencode.db", &db) == SQLITE_OK)
  defer { sqlite3_close(db) }
  let message =
    #"{"role":"assistant","modelID":"deepseek-v4-pro","tokens":{"input":7,"output":3,"reasoning":2,"#
    + #""cache":{"read":8,"write":0}},"time":{"created":\#(Int(atMs))}}"#
  let sql = """
    CREATE TABLE session (id TEXT, directory TEXT);
    CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
    INSERT INTO session VALUES ('o1', '\(home.path)/code/oc');
    INSERT INTO message VALUES ('m1', 'o1', 0, 0, '\(message)');
    INSERT INTO message VALUES ('m2', 'o1', 0, 0, '{"role":"user"}');
    """
  #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

@Suite struct UsageScannerTests {
  @Test func claudeCountsAMessageOnceAndJoinsSubagentFiles() throws {
    let home = try TempHome()
    let h = home.path
    try home.write(
      ".claude/projects/-code-wavi/s1.jsonl",
      jsonl([
        claudeLine(h, id: "m1", output: 5), claudeLine(h, id: "m1", output: 5), claudeLine(h, id: "m1", output: 9),
        #"{"type":"user","message":{"content":"hi"}}"#,
      ]) + "{\"usage\": broken\n")
    try home.write(
      ".claude/projects/-code-wavi/s1/subagents/agent-a.jsonl",
      jsonl([claudeLine(h, id: "m2", output: 1, extra: #","isSidechain":true"#)]))
    let data = UsageScanner(dirs: home.dirs).scan()
    let claude = data.buckets.filter { $0.agent == .claude }
    #expect(sum(claude, \.output) == 10)
    #expect(sum(claude, \.cacheRead) == 2000)
    #expect(claude.first?.project == "wavi")
    #expect((claude.first?.cost ?? 0) > 0)
    #expect(data.sessions.count == 1)
    #expect(data.firstAt[.claude] == atMs)
  }

  @Test func codexCountsEachResponseOnce() throws {
    let home = try TempHome()
    func tc(_ total: Int, _ input: Int, _ cached: Int, _ output: Int) -> String {
      #"{"type":"event_msg","timestamp":"\#(at)","payload":{"type":"token_count","info":{"total_token_usage":"#
        + #"{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"#
        + #""output_tokens":\#(output),"total_tokens":\#(input + output)}}}}"#
    }
    let lines = [
      #"{"type":"session_meta","timestamp":"\#(at)","payload":{"id":"c1","cwd":"\#(home.path)/code/api"}}"#,
      #"{"type":"turn_context","timestamp":"\#(at)","payload":{"model":"gpt-6-sol"}}"#,
      tc(110, 100, 60, 10), tc(110, 100, 60, 10), tc(330, 200, 150, 20),
    ]
    try home.write(".codex/sessions/2026/11/09/rollout-2026-11-09-a.jsonl", jsonl(lines))
    // Archived rollouts count too; a file without the rollout- prefix does not.
    try home.write(".codex/archived_sessions/rollout-b.jsonl", jsonl([lines[0], lines[1], tc(5, 4, 0, 1)]))
    try home.write(".codex/sessions/other.jsonl", jsonl([lines[0], lines[1], tc(50, 40, 0, 10)]))
    let data = UsageScanner(dirs: home.dirs).scan()
    let codex = data.buckets.filter { $0.agent == .codex }
    #expect(codex.count == 1)
    let b = try #require(codex.first)
    #expect(b.model == "gpt-6-sol")
    #expect(b.project == "api")
    #expect(b.split == TokenSplit(input: 94, output: 31, cacheRead: 210, cacheWrite: 0))
  }

  @Test func readsPiGrokAndOpenCode() throws {
    let home = try TempHome()
    try home.write(
      ".pi/agent/sessions/--code-pi--/a.jsonl",
      jsonl([
        #"{"type":"session","id":"p1","timestamp":"\#(at)","cwd":"\#(home.path)/code/pi"}"#,
        #"{"type":"message","timestamp":"\#(at)","message":{"model":"deepseek-v4-pro","usage":{"input":10,"output":2,"#
          + #""cacheRead":30,"cacheWrite":0,"cost":{"total":0.5}}}}"#,
      ]))
    func turn(_ input: Int) -> String {
      #"{"timestamp":1794257204,"method":"_x.ai/session/update","_meta":{"eventId":"e1"},"params":{"update":"#
        + #"{"sessionUpdate":"turn_completed","usage":{"inputTokens":\#(input),"outputTokens":5,"cachedReadTokens":40,"#
        + #""costUsdTicks":1e10,"modelUsage":{"grok-4.7":{"inputTokens":\#(input),"outputTokens":5,"#
        + #""cachedReadTokens":40}}}}}}"#
    }
    let cwd = (home.path + "/code/grok").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    try home.write(".grok/sessions/\(cwd)/g1/updates.jsonl", jsonl([turn(80), turn(100)]))
    // Only updates.jsonl is Grok's log.
    try home.write(".grok/sessions/\(cwd)/g1/other.jsonl", jsonl([turn(80)]))
    try writeOpenCode(home)

    let data = UsageScanner(dirs: home.dirs).scan()
    let pi = data.buckets.filter { $0.agent == .pi }
    #expect(pi.first?.project == "pi")
    #expect(pi.first?.split.input == 10)
    #expect(pi.first?.split.cacheRead == 30)
    #expect(pi.first?.cost == 0.5)
    let grok = data.buckets.filter { $0.agent == .grok }
    #expect(grok.count == 1)
    #expect(grok.first?.project == "grok")
    #expect(grok.first?.model == "grok-4.7")
    #expect(grok.first?.split == TokenSplit(input: 60, output: 5, cacheRead: 40, cacheWrite: 0))
    #expect(grok.first?.cost == 1)
    let opencode = data.buckets.filter { $0.agent == .opencode }
    #expect(opencode.first?.project == "oc")
    #expect(opencode.first?.split == TokenSplit(input: 7, output: 5, cacheRead: 8, cacheWrite: 0))
    #expect(Set(data.firstAt.keys) == [.grok, .opencode, .pi])
  }

  @Test func countsARepeatedMessageOnceAndSplitsAnIdleConversation() throws {
    let home = try TempHome()
    let h = home.path
    let later = "2026-11-09T05:15:00.000Z"
    try home.write(".claude/projects/p/old.jsonl", jsonl([claudeLine(h, id: "m1", output: 5)]))
    try home.write(
      ".claude/projects/p/resumed.jsonl",
      jsonl([claudeLine(h, id: "m1", output: 5), claudeLine(h, id: "m2", output: 7, timestamp: later)]))
    let data = UsageScanner(dirs: home.dirs).scan()
    #expect(sum(data.buckets, \.output) == 12)
    #expect(data.sessions.map(\.id) == ["s1", "s1"])
    #expect(data.sessions.last?.start == atMs + 3 * 3_600_000)
  }

  @Test func rereadsOnlyChangedFilesAndForgetsDeletedOnes() throws {
    let home = try TempHome()
    let h = home.path
    try home.write(".claude/projects/p/a.jsonl", jsonl([claudeLine(h, id: "m1", output: 1)]))
    try home.write(".claude/projects/p/b.jsonl", jsonl([claudeLine(h, id: "m2", output: 1, session: "s2")]))
    try writeOpenCode(home)
    let scanner = UsageScanner(dirs: home.dirs)
    _ = scanner.scan()
    #expect(scanner.reads == 3)
    _ = scanner.scan()
    #expect(scanner.reads == 3)
    try FileManager.default.removeItem(atPath: h + "/.claude/projects/p/b.jsonl")
    let data = scanner.scan()
    #expect(scanner.reads == 3)
    #expect(data.sessions.filter { $0.agent == .claude }.count == 1)
    // A changed file (size) is read again.
    try home.write(
      ".claude/projects/p/a.jsonl", jsonl([claudeLine(h, id: "m1", output: 1), claudeLine(h, id: "m3", output: 2)]))
    #expect(sum(scanner.scan().buckets.filter { $0.agent == .claude }, \.output) == 3)
    #expect(scanner.reads == 4)
  }

  @Test func doesNotFollowSymlinksOrGoDeeperThanSixFolders() throws {
    let home = try TempHome()
    let h = home.path
    try home.write("elsewhere/x.jsonl", jsonl([claudeLine(h, id: "m1", output: 1)]))
    try home.write(".claude/projects/1/2/3/4/5/6/deep.jsonl", jsonl([claudeLine(h, id: "m2", output: 2)]))
    try home.write(".claude/projects/1/2/3/4/5/6/7/deeper.jsonl", jsonl([claudeLine(h, id: "m3", output: 4)]))
    try FileManager.default.createDirectory(atPath: h + "/.claude/projects", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: h + "/.claude/projects/link", withDestinationPath: h + "/elsewhere")
    try FileManager.default.createSymbolicLink(
      atPath: h + "/.claude/projects/l.jsonl", withDestinationPath: h + "/elsewhere/x.jsonl")
    #expect(sum(UsageScanner(dirs: home.dirs).scan().buckets, \.output) == 2)
  }

  @Test func nothingThereIsAnEmptyDataset() throws {
    let home = try TempHome()
    let data = UsageScanner(dirs: home.dirs).scan()
    #expect(data.buckets.isEmpty && data.sessions.isEmpty && data.firstAt.isEmpty)
  }

  @Test func defaultDirsUnderThePinnedHome() {
    let pinned = StatsDirs.defaults(
      environment: ["TR_USAGE_STATS_HOME": "/tmp/h", "CODEX_HOME": "/x/codex", "CLAUDE_CONFIG_DIR": "/x/claude"],
      realHome: "/Users/m")
    #expect(
      pinned
        == StatsDirs(
          home: "/tmp/h", claudeProjects: ["/tmp/h/.claude/projects"], codexHome: "/tmp/h/.codex",
          opencodeData: "/tmp/h/.local/share/opencode", piSessions: "/tmp/h/.pi/agent/sessions",
          grokSessions: "/tmp/h/.grok/sessions"))
    let own = StatsDirs.defaults(
      environment: [
        "CODEX_HOME": "/x/codex", "CLAUDE_CONFIG_DIR": "/x/claude/", "XDG_DATA_HOME": "/x/data",
        "PI_CODING_AGENT_DIR": "/x/pi", "TR_USAGE_STATS_HOME": "relative",
      ], realHome: "/Users/m")
    #expect(own.home == "/Users/m")
    #expect(own.claudeProjects == ["/Users/m/.claude/projects", "/x/claude/projects"])
    #expect(own.codexHome == "/x/codex")
    #expect(own.opencodeData == "/x/data/opencode")
    #expect(own.piSessions == "/x/pi/sessions")
    #expect(StatsDirs.defaults(environment: ["CODEX_HOME": "rel"], realHome: "/Users/m").codexHome == "/Users/m/.codex")
  }

  @Test func nodePathJoin() {
    #expect(NodePath.join("/a/", "b", "../c", "./d") == "/a/c/d")
    #expect(NodePath.join("/a", "") == "/a")
    #expect(NodePath.join("a", "..", "..", "b") == "../b")
    #expect(NodePath.join("/", "..", "x") == "/x")
  }
}

private func dataset(_ marker: Double) -> UsageDataset {
  UsageDataset(buckets: [], sessions: [], firstAt: [.claude: marker])
}

private struct Failure: Error, CustomStringConvertible {
  var description: String { "EACCES" }
}

/// Lines logged by a service under test.
private final class Logs: Sendable {
  private let lines = Mutex<[String]>([])
  func add(_ line: String) { lines.withLock { $0.append(line) } }
  var all: [String] { lines.withLock { $0 } }
}

@Suite struct UsageStatsServiceTests {
  @Test func sharesOneScanBetweenCallers() async throws {
    let count = Logs()
    let service = UsageStatsService(
      scan: {
        count.add("scan")
        let n = count.all.count
        Thread.sleep(forTimeInterval: 0.05)
        return dataset(Double(n))
      }, timeoutMs: 5_000, log: { _ in })
    async let a = service.scan()
    async let b = service.scan()
    let (first, second) = try await (a, b)
    #expect(first == second)
    #expect(first.firstAt[.claude] == 1)
    #expect(try await service.scan().firstAt[.claude] == 2)
  }

  @Test func aSlowScanFailsThatCallButGoesOnForTheNext() async throws {
    let logs = Logs()
    let service = UsageStatsService(
      scan: {
        Thread.sleep(forTimeInterval: 0.3)
        return dataset(7)
      }, timeoutMs: 100, log: logs.add)
    await #expect(throws: UsageStatsService.TimedOut.self) { try await service.scan() }
    #expect(logs.all.first?.contains("longer than 100 ms") == true)
    // The next call joins the scan still running; a loaded machine may time it out once more.
    var result: UsageDataset?
    for _ in 0..<20 where result == nil { result = try? await service.scan() }
    #expect(result?.firstAt[.claude] == 7)
  }

  @Test func reportsAFailedScan() async {
    let logs = Logs()
    let service = UsageStatsService(scan: { throw Failure() }, timeoutMs: 5_000, log: logs.add)
    await #expect(throws: Failure.self) { try await service.scan() }
    #expect(logs.all == ["scan failed: EACCES"])
  }
}
