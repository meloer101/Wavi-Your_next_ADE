// Codex's context window use and plan usage (PRD F11, §6.7): port of src/main/hooks/codex-usage.ts
// `CodexUsageWatcher`. Codex has no statusLine; it writes a `token_count` event after every model response into its
// session rollout (`$CODEX_HOME/sessions/…/rollout-…-<thread>.jsonl`), the file every Codex hook payload names as
// `transcript_path`. After the hooks that follow a response its tail is read (WaviKit UsageDisplay
// `lastCodexTokenCount`), and once per rollout its head says whether the session runs on the ChatGPT plan
// (TranscriptSpend `codexRolloutOnPlan`). Only read, and only inside Codex's own sessions folders.
import Foundation
import WaviKit

@MainActor
public final class CodexUsageWatcher {
  public typealias Reader = @Sendable (_ path: String, _ maxBytes: Int) async -> String

  private final class Tracked {
    var rollout: String?
    /// The rollout whose model provider was read (or is being read): once per file is enough.
    var planOf: String?
    var timers: [HookTimer] = []
  }

  private var sessions: [String: Tracked] = [:]
  private let dirs: AgentDataDirs
  private let scheduler: any HookScheduler
  private let now: () -> Double
  private let readTail: Reader
  private let readHead: Reader
  private let emit: (String, MetaReading) -> Void
  private let reads = PendingReads()

  public init(
    dirs: AgentDataDirs, scheduler: any HookScheduler, now: @escaping () -> Double,
    readTail: @escaping Reader = CodexUsageWatcher.tail, readHead: @escaping Reader = CodexUsageWatcher.head,
    emit: @escaping (String, MetaReading) -> Void
  ) {
    self.dirs = dirs
    self.scheduler = scheduler
    self.now = now
    self.readTail = readTail
    self.readHead = readHead
    self.emit = emit
  }

  /// One hook call for an attached session.
  public func observe(_ sessionId: String, agent: HookAgent, event: String, payload: JSONValue) {
    guard agent == .codex, case .object = payload else { return }
    let tracked = sessions[sessionId] ?? Tracked()
    sessions[sessionId] = tracked
    if let rollout = TranscriptSpend.codexRolloutPath(payload["transcript_path"]?.string, dirs: dirs) {
      tracked.rollout = rollout
    }
    guard TranscriptSpend.codexReadOn.contains(event), tracked.rollout != nil else { return }
    for timer in tracked.timers { timer.cancel() }
    tracked.timers = TranscriptSpend.codexReadAfterMs.map { ms in
      scheduler.schedule(afterMs: ms) { [weak self] in
        self?.reads.run { [weak self] in await self?.check(sessionId, tracked) }
      }
    }
  }

  public func forget(_ sessionId: String) {
    guard let tracked = sessions.removeValue(forKey: sessionId) else { return }
    for timer in tracked.timers { timer.cancel() }
  }

  /// Waits for the reads already started (tests).
  func settled() async { await reads.settled() }

  private func check(_ sessionId: String, _ tracked: Tracked) async {
    guard let rollout = tracked.rollout else { return }
    var plan: Bool?
    if tracked.planOf != rollout {
      tracked.planOf = rollout
      let onPlan = TranscriptSpend.codexRolloutOnPlan(await readHead(rollout, TranscriptSpend.codexHeadBytes))
      // Not written yet: look again next time.
      if let onPlan { plan = onPlan } else if tracked.planOf == rollout { tracked.planOf = nil }
    }
    var reading = UsageDisplay.lastCodexTokenCount(await readTail(rollout, TranscriptSpend.codexTailBytes), at: now())
    // Forgotten or replaced while reading: the answer belongs to a process that is gone.
    guard sessions[sessionId] === tracked else { return }
    if let plan { reading.plan = plan }
    if reading.context == nil && reading.usage == nil && reading.plan == nil { return }
    emit(sessionId, reading)
  }

  @concurrent public static func tail(_ path: String, _ maxBytes: Int) async -> String {
    AgentFiles.tail(path, maxBytes: maxBytes)
  }

  @concurrent public static func head(_ path: String, _ maxBytes: Int) async -> String {
    AgentFiles.head(path, maxBytes: maxBytes)
  }
}
