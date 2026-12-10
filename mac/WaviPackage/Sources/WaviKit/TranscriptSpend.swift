// Token spend per session from the agents' own transcripts (PRD F11, Figma 18), the pure part of
// src/main/hooks/transcript-meter.ts (parseLines, spendSince, the price weights) and of src/main/hooks/codex-usage.ts
// (codexRolloutPath, codexRolloutOnPlan). WaviCore's TranscriptMeter and CodexUsageWatcher read the files.
// - Claude: `transcript_path` of every hook. Each assistant message carries `message.usage`; one message is written as
//   several lines, so it is counted once by `message.id` (its output count can grow).
// - Codex: its rollout. `event_msg / token_count` after each response (cumulative `total_token_usage`, this response's
//   `last_token_usage`).
// Tests/WaviKitTests/Vectors/transcript-meter.json holds the TS outputs.
import Foundation

/// What the lines read so far say (transcript-meter.ts `MeterState`).
public struct MeterState: Hashable, Sendable {
  public struct Spend: Hashable, Sendable {
    /// The minute bucket's start, epoch ms.
    public var at: Double
    public var tokens: Double
  }

  public var spend: [Spend] = []
  /// Claude: message id → output tokens already counted.
  public var counted: [String: Double] = [:]
  /// The ids of `counted`, oldest first (a JS Map's order).
  public var countedOrder: [String] = []
  /// Codex: the cumulative total of the last token_count counted.
  public var cumulative: Double = 0

  public init() {}
}

public enum TranscriptSpend {
  /// Spend is kept for the longest plan window (7 days) and a little more.
  public static let keepMs = 8 * 24 * 60 * 60_000.0
  /// Spend entries are merged per minute.
  public static let bucketMs = 60_000.0
  /// A first read of a long transcript starts this far from its end.
  public static let firstReadBytes = 24 * 1024 * 1024
  public static let chunkBytes = 4 * 1024 * 1024
  /// Ids of recent assistant messages, to count each once.
  static let maxIds = 512
  /// Read after these hooks, twice: the agent may still be appending the lines the hook follows.
  public static let readOn: Set<String> = [
    "SessionStart", "UserPromptSubmit", "Stop", "SubagentStop", "PreCompact", "PostToolUse",
  ]
  public static let readAfterMs = [250, 1_500]

  /// Input-token equivalents at the vendor's API prices: Claude cache write 1.25×, cache read 0.1×, output 5× input;
  /// Codex (GPT-5 family) cached input 0.1×, output 8×. An estimate within one vendor's own price list.
  public static let claudeWeight = (write: 1.25, read: 0.1, output: 5.0)
  public static let codexWeight = (cached: 0.1, output: 8.0)

  static func addSpend(_ state: inout MeterState, at: Double, tokens: Double) {
    guard tokens > 0 else { return }
    let bucket = (at / bucketMs).rounded(.down) * bucketMs
    if let last = state.spend.last, last.at == bucket {
      state.spend[state.spend.count - 1].tokens += tokens
    } else {
      state.spend.append(MeterState.Spend(at: bucket, tokens: tokens))
    }
  }

  static func claudeLine(_ state: inout MeterState, _ entry: OrderedJSON, now: Double) {
    guard let usage = UsageRecords.claudeUsage(entry) else { return }
    let at = UsageRecords.entryTime(entry, fallback: now)
    let id = usage.id
    if !id.isEmpty, let before = state.counted[id] {
      if usage.output > before {
        addSpend(&state, at: at, tokens: (usage.output - before) * claudeWeight.output)
        state.counted[id] = usage.output
      }
      return
    }
    addSpend(
      &state, at: at,
      tokens: JSCheck.round(
        usage.input + usage.cacheWrite * claudeWeight.write + usage.cacheRead * claudeWeight.read + usage.output
          * claudeWeight.output))
    if !id.isEmpty {
      state.counted[id] = usage.output
      state.countedOrder.append(id)
      if state.countedOrder.count > maxIds { state.counted[state.countedOrder.removeFirst()] = nil }
    }
  }

  static func codexLine(_ state: inout MeterState, _ entry: OrderedJSON, now: Double) {
    let at = UsageRecords.entryTime(entry, fallback: now)
    guard let count = UsageRecords.codexTokenCount(entry) else { return }
    // The same token_count is repeated (e.g. when rate limits update); only a larger running total is new spend.
    guard let last = count.last, count.runningTotal > state.cumulative else { return }
    state.cumulative = count.runningTotal
    let fresh = Swift.max(0, last.input - last.cached)
    addSpend(
      &state, at: at,
      tokens: JSCheck.round(fresh + last.cached * codexWeight.cached + last.output * codexWeight.output))
  }

  /// Applies complete JSONL lines to the state. Unparseable lines are skipped. `vendor` is Claude or Codex.
  public static func parseLines(_ vendor: CliAgent, _ state: inout MeterState, _ lines: [String], now: Double) {
    for line in lines where !line.isEmpty {
      guard let entry = OrderedJSON.parse(line), entry.object != nil else { continue }
      if vendor == .claude {
        claudeLine(&state, entry, now: now)
      } else {
        codexLine(&state, entry, now: now)
      }
    }
  }

  public static func spendSince(_ state: MeterState, since: Double) -> Double {
    state.spend.reduce(0) { $1.at + bucketMs > since ? $0 + $1.tokens : $0 }
  }

  /// Drops spend older than `cutoff`.
  public static func prune(_ state: inout MeterState, before cutoff: Double) {
    let drop = state.spend.prefix { $0.at < cutoff }.count
    if drop > 0 { state.spend.removeFirst(drop) }
  }

  // MARK: Codex rollouts (codex-usage.ts)

  /// A turn's last token_count sits near the end; tool output after it can be long.
  public static let codexTailBytes = 512 * 1024
  /// The rollout's first line is its `session_meta`; `model_provider` comes early.
  public static let codexHeadBytes = 8 * 1024
  /// When to read after a hook: Codex appends rollout lines from its own writer task, a moment after the event.
  public static let codexReadAfterMs = [300, 2_000]
  /// Hooks that come after a model response (SessionStart: a resumed conversation's last reading).
  public static let codexReadOn: Set<String> = ["SessionStart", "UserPromptSubmit", "PostToolUse", "Stop"]

  /// A rollout path from a hook payload, accepted only under `$CODEX_HOME/sessions` (or `archived_sessions`).
  public static func codexRolloutPath(_ raw: String?, dirs: AgentDataDirs) -> String? {
    guard let raw, NodePath.isAbsolute(raw), raw.utf8.reversed().starts(with: ".jsonl".utf8.reversed()),
      !raw.utf8.contains(0)
    else { return nil }
    let path = NodePath.normalize(raw)
    let roots = [NodePath.join(dirs.codexHome, "sessions"), NodePath.join(dirs.codexHome, "archived_sessions")]
    return roots.contains { path.utf8.starts(with: ($0 + "/").utf8) } ? path : nil
  }

  static let providerPattern = JSRegex("\"model_provider\"\\s*:\\s*\"([^\"\\\\]{1,100})\"")

  /// Whether a rollout's session runs on the ChatGPT plan: only the built-in `openai` provider does. Nil when the head
  /// names no provider.
  public static func codexRolloutOnPlan(_ head: String) -> Bool? {
    let firstLine = head.jsSplit("\n").first ?? ""
    guard firstLine.jsIncludes("\"session_meta\""), let match = providerPattern.exec(firstLine), let provider = match[1]
    else { return nil }
    return provider == "openai"
  }
}
