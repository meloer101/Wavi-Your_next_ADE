// The token usage the agents' own logs report (PRD F11 · 额度页), the port of src/shared/usage-records.ts and of the
// line parsing in src/main/usage-stats (sources/{claude,codex,grok,opencode,pi}.ts, accumulate.ts, scanner.ts merge).
// WaviCore lists and reads the files and hands the lines here; nothing of a transcript but token counts, model, time,
// project and conversation id is kept. Tests/WaviKitTests/Vectors/usage-records.json and usage-sources.json hold the
// TS outputs.
// - Claude (`~/.claude/projects/…/<id>.jsonl`): an assistant line carries `message.usage`; one message is written as
//   several lines that repeat its usage (its output count can grow), and a resumed or forked conversation's file repeats
//   earlier messages: each is counted once by message id (else request id), across files (`merge`).
// - Codex (rollout `event_msg / token_count`): `last_token_usage` is this response, counted when the running total
//   grows; the model is the last `turn_context`'s, the project the `session_meta` cwd. Its input includes the cached part.
// - Grok (`~/.grok/sessions/<url-encoded cwd>/<session>/updates.jsonl`): each `turn_completed` carries the turn's usage
//   per model, input including the cached part, cost in ticks of 1e-10 USD; a turn reported twice counts once, the
//   later report winning.
// - OpenCode (its SQLite database): each assistant message's `data` JSON, input excluding cache, reasoning as output.
// - Pi (`~/.pi/agent/sessions/<cwd>/<time>_<id>.jsonl`): a `session` line names the cwd; each `message` its usage.
import Foundation

/// A non-negative whole token count, 0 for anything else.
func usageTokenCount(_ value: OrderedJSON?) -> Double {
  guard let n = value?.number, n.isFinite, n > 0 else { return 0 }
  return JSCheck.round(n)
}

public struct ClaudeUsage: Hashable, Sendable {
  /// `message.id`, else `requestId`; '' when neither is there (counted every time).
  public var id: String
  public var model: String
  /// Uncached input.
  public var input: Double
  public var cacheWrite: Double
  public var cacheRead: Double
  public var output: Double
}

public struct CodexTokenCount: Hashable, Sendable {
  /// `total_token_usage.total_tokens`: the running total, to tell a new response from a repeat.
  public var runningTotal: Double
  /// This response (`last_token_usage`); nil when the event has none.
  public var last: (input: Double, cached: Double, output: Double)?

  public static func == (a: CodexTokenCount, b: CodexTokenCount) -> Bool {
    a.runningTotal == b.runningTotal && a.last?.input == b.last?.input && a.last?.cached == b.last?.cached
      && a.last?.output == b.last?.output
  }

  public func hash(into hasher: inout Hasher) { hasher.combine(runningTotal) }
}

public enum UsageRecords {
  /// An ISO `timestamp` field in ms, or `fallback`.
  public static func entryTime(_ entry: OrderedJSON, fallback: Double) -> Double {
    entry["timestamp"]?.string.flatMap(JSDate.parse) ?? fallback
  }

  /// The usage of a Claude assistant line, or nil.
  public static func claudeUsage(_ entry: OrderedJSON) -> ClaudeUsage? {
    guard entry["type"]?.string == "assistant", let message = entry["message"]?.object,
      let usage = message["usage"]?.object
    else { return nil }
    return ClaudeUsage(
      id: message["id"]?.string ?? entry["requestId"]?.string ?? "", model: message["model"]?.string ?? "",
      input: usageTokenCount(usage["input_tokens"]), cacheWrite: usageTokenCount(usage["cache_creation_input_tokens"]),
      cacheRead: usageTokenCount(usage["cache_read_input_tokens"]), output: usageTokenCount(usage["output_tokens"]))
  }

  /// A Codex rollout `token_count` event, or nil.
  public static func codexTokenCount(_ entry: OrderedJSON) -> CodexTokenCount? {
    guard entry["type"]?.string == "event_msg", let payload = entry["payload"]?.object,
      payload["type"]?.string == "token_count", let info = payload["info"]?.object
    else { return nil }
    let last = info["last_token_usage"]?.object
    return CodexTokenCount(
      runningTotal: usageTokenCount(info["total_token_usage"]?.object?["total_tokens"]),
      last: last.map {
        (
          usageTokenCount($0["input_tokens"]), usageTokenCount($0["cached_input_tokens"]),
          usageTokenCount($0["output_tokens"])
        )
      })
  }
}

/// One model response as a log file reports it, before it is attributed to a file's agent and project.
struct UsageRecord {
  var at: Double
  var model: String
  var split: TokenSplit
  /// USD the log itself reports for this response; the price table is used when absent.
  var cost: Double?
  /// The response's own id (Claude's message id), to count it once across files; '' when there is none.
  var id = ""
}

/// One response as a file's result keeps it.
public struct StoredUsageRecord: Hashable, Sendable {
  public var agent: StatsAgent
  public var session: String
  public var id: String
  public var at: Double
  public var model: String
  public var project: String
  public var split: TokenSplit
  /// USD at API prices, nil when the model has no known price.
  public var cost: Double?
}

/// One file's records: a response written as several lines keeps its fullest line (its output count can grow).
struct UsageAccumulator {
  let agent: StatsAgent
  let home: String
  private var records: [StoredUsageRecord] = []
  private var byId: [[UInt16]: Int] = [:]
  private var identified: [StoredUsageRecord] = []

  init(agent: StatsAgent, home: String) {
    self.agent = agent
    self.home = home
  }

  mutating func add(session: String, cwd: String, _ r: UsageRecord) {
    guard r.at.isFinite, r.split.tokens > 0 else { return }
    let cost = r.cost.flatMap { $0 > 0 ? $0 : nil } ?? ModelPrices.apiCost(r.model, r.split)
    var record = StoredUsageRecord(
      agent: agent, session: session, id: r.id, at: r.at, model: r.model,
      project: cwd.isEmpty ? "?" : UsageStats.projectOf(cwd, home: home), split: r.split, cost: cost)
    if record.id.isEmpty {
      records.append(record)
      return
    }
    let key = Array(record.id.utf16)
    guard let at = byId[key] else {
      byId[key] = identified.count
      identified.append(record)
      return
    }
    if record.split.output > identified[at].split.output {
      record.at = identified[at].at
      identified[at] = record
    }
  }

  var result: [StoredUsageRecord] { records + identified }
}

/// Splits a log's bytes into lines as Node's readline does (`\n`, `\r\n` or a lone `\r`); each line is decoded as UTF-8
/// with invalid bytes as U+FFFD. Bytes can come in chunks of any size.
public struct UsageLineSplitter: Sendable {
  private var pending: [UInt8] = []
  private var afterCR = false

  public init() {}

  public mutating func push(_ bytes: some Sequence<UInt8>) -> [String] {
    var lines: [String] = []
    for byte in bytes {
      if afterCR {
        afterCR = false
        if byte == 0x0A { continue }
      }
      if byte == 0x0A || byte == 0x0D {
        lines.append(String(decoding: pending, as: UTF8.self))
        pending.removeAll(keepingCapacity: true)
        afterCR = byte == 0x0D
      } else {
        pending.append(byte)
      }
    }
    return lines
  }

  /// The last line when the file does not end with a line break.
  public mutating func finish() -> [String] {
    defer { pending = [] }
    return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
  }
}

/// Reads one log file's lines (or OpenCode's rows) into its records, as the TS source for `agent` does.
public struct UsageLogParser {
  public let agent: StatsAgent
  private var acc: UsageAccumulator
  private var session: String
  private var cwd = ""
  /// Codex: the last `turn_context`'s model and the running total already counted.
  private var model = ""
  private var running = 0.0
  /// Grok: turns by id in first-seen order, the later report of a turn replacing the earlier.
  private var turnIds: [[UInt16]] = []
  private var turns: [[UInt16]: [UsageRecord]] = [:]
  private var unnamedTurns = 0

  public init(agent: StatsAgent, path: String, home: String) {
    self.agent = agent
    acc = UsageAccumulator(agent: agent, home: home)
    switch agent {
    case .grok:
      session = PosixPath.basename(PosixPath.dirname(path))
      cwd = Self.decodeURIComponent(PosixPath.basename(PosixPath.dirname(PosixPath.dirname(path)))) ?? ""
    default:
      session = PosixPath.basename(path, ext: ".jsonl")
    }
  }

  /// The substring test a line must pass before it is parsed (the TS sources' `keep`).
  static func keeps(_ agent: StatsAgent, _ line: String) -> Bool {
    switch agent {
    case .claude: line.jsIncludes("\"usage\"")
    case .codex:
      line.jsIncludes("\"token_count\"") || line.jsIncludes("\"turn_context\"") || line.jsIncludes("\"session_meta\"")
    case .pi: line.jsIncludes("\"type\":\"session\"") || line.jsIncludes("\"usage\"")
    case .grok: line.jsIncludes("turn_completed")
    case .opencode: false
    }
  }

  public mutating func feed(line: String) {
    guard Self.keeps(agent, line), let entry = OrderedJSON.parse(line) else { return }
    switch agent {
    case .claude: claude(entry)
    case .codex: codex(entry)
    case .pi: pi(entry)
    case .grok: grok(entry)
    case .opencode: break
    }
  }

  /// One row of OpenCode's `message` table joined to its session: `String(row.x)` of each column (nil is SQL NULL).
  public mutating func feedOpenCode(session: String?, data: String?, directory: String?) {
    guard let data = OrderedJSON.parse(data ?? "null")?.object, data["role"]?.string == "assistant",
      let t = data["tokens"]?.object
    else { return }
    let cache = t["cache"]?.object ?? JSONObject()
    let time = data["time"]?.object?["created"]?.number ?? .nan
    let cwd = data["path"]?.object?["cwd"]?.string ?? directory ?? ""
    let split = TokenSplit(
      input: usageTokenCount(t["input"]), output: usageTokenCount(t["output"]) + usageTokenCount(t["reasoning"]),
      cacheRead: usageTokenCount(cache["read"]), cacheWrite: usageTokenCount(cache["write"]))
    acc.add(
      session: session ?? "null", cwd: cwd,
      UsageRecord(at: time, model: data["modelID"]?.string ?? "", split: split, cost: data["cost"]?.number))
  }

  public func finish() -> [StoredUsageRecord] {
    var acc = acc
    for id in turnIds { for r in turns[id] ?? [] { acc.add(session: session, cwd: cwd, r) } }
    return acc.result
  }

  private mutating func claude(_ entry: OrderedJSON) {
    guard entry.object != nil, let u = UsageRecords.claudeUsage(entry) else { return }
    acc.add(
      session: entry["sessionId"]?.string ?? session, cwd: entry["cwd"]?.string ?? "",
      UsageRecord(
        at: UsageRecords.entryTime(entry, fallback: .nan), model: u.model,
        split: TokenSplit(input: u.input, output: u.output, cacheRead: u.cacheRead, cacheWrite: u.cacheWrite),
        id: u.id))
  }

  private mutating func codex(_ entry: OrderedJSON) {
    guard let payload = entry["payload"]?.object else { return }
    switch entry["type"]?.string {
    case "session_meta":
      if let value = payload["cwd"]?.string { cwd = value }
      if let value = payload["id"]?.string { session = value }
    case "turn_context":
      if let value = payload["model"]?.string { model = value }
    default:
      guard let tc = UsageRecords.codexTokenCount(entry), let last = tc.last, tc.runningTotal > running else { return }
      running = tc.runningTotal
      acc.add(
        session: session, cwd: cwd,
        UsageRecord(
          at: UsageRecords.entryTime(entry, fallback: .nan), model: model,
          split: TokenSplit(input: max(0, last.input - last.cached), output: last.output, cacheRead: last.cached)))
    }
  }

  private mutating func pi(_ entry: OrderedJSON) {
    guard entry.object != nil else { return }
    if entry["type"]?.string == "session" {
      if let value = entry["cwd"]?.string { cwd = value }
      if let value = entry["id"]?.string { session = value }
      return
    }
    guard entry["type"]?.string == "message", let message = entry["message"]?.object,
      let u = message["usage"]?.object
    else { return }
    acc.add(
      session: session, cwd: cwd,
      UsageRecord(
        at: UsageRecords.entryTime(entry, fallback: .nan), model: message["model"]?.string ?? "",
        split: TokenSplit(
          input: usageTokenCount(u["input"]), output: usageTokenCount(u["output"]),
          cacheRead: usageTokenCount(u["cacheRead"]), cacheWrite: usageTokenCount(u["cacheWrite"])),
        cost: u["cost"]?.object?["total"]?.number))
  }

  private mutating func grok(_ entry: OrderedJSON) {
    guard let update = entry["params"]?.object?["update"]?.object, update["sessionUpdate"]?.string == "turn_completed",
      let usage = update["usage"]?.object
    else { return }
    let meta = entry["_meta"]?.object ?? JSONObject()
    let id: String
    if let eventId = meta["eventId"]?.string {
      id = eventId
    } else if let promptId = update["prompt_id"]?.string {
      id = promptId
    } else {
      id = "#\(unnamedTurns)"
      unnamedTurns += 1
    }
    let at = meta["agentTimestampMs"]?.number ?? entry["timestamp"]?.number.map { $0 * 1000 } ?? .nan
    func split(_ u: JSONObject) -> TokenSplit {
      let cached = usageTokenCount(u["cachedReadTokens"])
      return TokenSplit(
        input: max(0, usageTokenCount(u["inputTokens"]) - cached), output: usageTokenCount(u["outputTokens"]),
        cacheRead: cached, cacheWrite: usageTokenCount(u["cacheCreationTokens"]))
    }
    func ticks(_ u: JSONObject) -> Double? { u["costUsdTicks"]?.number.map { $0 * 1e-10 } }
    let perModel = (usage["modelUsage"]?.object?.entries ?? []).compactMap { entry in
      entry.value.object.map { (entry.key, $0) }
    }
    let records =
      perModel.isEmpty
      ? [UsageRecord(at: at, model: "", split: split(usage), cost: ticks(usage))]
      : perModel.map { model, u in
        UsageRecord(at: at, model: model, split: split(u), cost: ticks(u) ?? (perModel.count == 1 ? ticks(usage) : nil))
      }
    let key = Array(id.utf16)
    if turns[key] == nil { turnIds.append(key) }
    turns[key] = records
  }

  /// `decodeURIComponent`, nil where it throws (a `%` without two hex digits, escapes that are not UTF-8).
  static func decodeURIComponent(_ text: String) -> String? {
    let units = Array(text.utf16)
    var out: [UInt16] = []
    var bytes: [UInt8] = []
    func flush() -> Bool {
      guard !bytes.isEmpty else { return true }
      defer { bytes = [] }
      guard let decoded = String(validating: bytes, as: UTF8.self) else { return false }
      out += decoded.utf16
      return true
    }
    func hex(_ u: UInt16) -> UInt8? {
      switch u {
      case 0x30...0x39: UInt8(u - 0x30)
      case 0x41...0x46: UInt8(u - 0x41 + 10)
      case 0x61...0x66: UInt8(u - 0x61 + 10)
      default: nil
      }
    }
    var i = 0
    while i < units.count {
      if units[i] == 0x25 {
        guard i + 2 < units.count, let hi = hex(units[i + 1]), let lo = hex(units[i + 2]) else { return nil }
        bytes.append(hi << 4 | lo)
        i += 3
        continue
      }
      guard flush() else { return nil }
      out.append(units[i])
      i += 1
    }
    guard flush() else { return nil }
    return JSText.string(out)
  }

  /// A conversation idle this long is two stretches, so one resumed days later does not overlap everything between.
  public static let sessionIdleMs = 30 * 60_000.0

  /// Every file's records → one dataset: a response repeated in several files counts once, then hour buckets (local
  /// hours in `zone`) and stretches.
  public static func merge(_ results: [[StoredUsageRecord]], zone: TimeZone = .current) -> UsageDataset {
    let date = JSLocalDate(zone)
    var records: [StoredUsageRecord] = []
    var uniqueAt: [[UInt16]: Int] = [:]
    var unique: [StoredUsageRecord] = []
    for result in results {
      for r in result {
        if r.id.isEmpty {
          records.append(r)
          continue
        }
        let key = Array("\(r.agent.rawValue)\0\(r.id)".utf16)
        if let at = uniqueAt[key] {
          if r.split.output > unique[at].split.output { unique[at] = r }
        } else {
          uniqueAt[key] = unique.count
          unique.append(r)
        }
      }
    }
    records += unique
    var buckets: [UsageBucket] = []
    var bucketAt: [[UInt16]: Int] = [:]
    var times: [(agent: StatsAgent, id: String, at: [Double])] = []
    var timesAt: [[UInt16]: Int] = [:]
    var firstAt: [StatsAgent: Double] = [:]
    for r in records {
      let hour = date.hourStart(r.at)
      let key = Array("\(JSNumber.string(hour))\0\(r.agent.rawValue)\0\(r.model)\0\(r.project)".utf16)
      let i: Int
      if let at = bucketAt[key] {
        i = at
      } else {
        i = buckets.count
        bucketAt[key] = i
        buckets.append(
          UsageBucket(
            hour: hour, agent: r.agent, model: r.model, project: r.project, split: TokenSplit(), cost: 0, unpriced: 0))
      }
      buckets[i].split.input += r.split.input
      buckets[i].split.output += r.split.output
      buckets[i].split.cacheRead += r.split.cacheRead
      buckets[i].split.cacheWrite += r.split.cacheWrite
      if let cost = r.cost { buckets[i].cost += cost } else { buckets[i].unpriced += r.split.tokens }
      firstAt[r.agent] = min(firstAt[r.agent] ?? .infinity, r.at)
      let sk = Array("\(r.agent.rawValue)\0\(r.session)".utf16)
      if let at = timesAt[sk] {
        times[at].at.append(r.at)
      } else {
        timesAt[sk] = times.count
        times.append((r.agent, r.session, [r.at]))
      }
    }
    var sessions: [SessionSpan] = []
    for (agent, id, at) in times {
      let sorted = at.sorted()
      var start = sorted[0]
      var end = start
      for t in sorted {
        if t - end > sessionIdleMs {
          sessions.append(SessionSpan(agent: agent, id: id, start: start, end: end))
          start = t
        }
        end = t
      }
      sessions.append(SessionSpan(agent: agent, id: id, start: start, end: end))
    }
    return UsageDataset(buckets: buckets, sessions: sessions, firstAt: firstAt)
  }
}

/// Node's `path.basename` / `path.dirname` (POSIX) for the paths the sources take apart.
enum PosixPath {
  static func basename(_ path: String, ext: String? = nil) -> String {
    let base = UsageStats.trimTrailingSlashes(path).jsSplit("/").last ?? ""
    guard let ext, !ext.isEmpty, base != ext, base.jsEnds(with: ext) else { return base }
    return JSText.string(base.utf16.dropLast(ext.utf16.count))
  }

  static func dirname(_ path: String) -> String {
    let u = Array(path.utf16)
    guard !u.isEmpty else { return "." }
    let hasRoot = u[0] == 0x2F
    var end = -1
    var matchedSlash = true
    var i = u.count - 1
    while i >= 1 {
      if u[i] == 0x2F {
        if !matchedSlash {
          end = i
          break
        }
      } else {
        matchedSlash = false
      }
      i -= 1
    }
    if end == -1 { return hasRoot ? "/" : "." }
    if hasRoot && end == 1 { return "//" }
    return JSText.string(u[..<end])
  }
}
