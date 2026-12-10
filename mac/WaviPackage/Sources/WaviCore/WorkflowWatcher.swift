// Claude's workflow runs in a terminal session (ultracode, PRD F25, Figma 74D), read from the run's own files after
// hooks: port of src/main/hooks/workflows.ts `WorkflowWatcher` (the readers are WaviKit's Workflows). A run starts with
// the Workflow call's PostToolUse (its result names the run id); while it goes,
// `subagents/workflows/<runId>/journal.jsonl` says which agents started and ended; when it ends,
// `workflows/<runId>.json` has the whole run. Files are only read, and only beside a transcript under Claude's
// projects folders. GUI sessions are skipped (`skip`): their stream-json carries the same rows live. Only Claude has
// workflows (measured on 2.1.322, PRD §6.20).
import Foundation
import WaviKit

@MainActor
public final class WorkflowWatcher {
  /// The snapshot holds every row: read whole, up to this much.
  nonisolated static let maxBytes = 8 * 1024 * 1024
  /// The journal holds every agent's result and only grows: it is read on from where the last read stopped, this much
  /// at a time, and only each line's few fields are kept.
  nonisolated static let journalChunk = 1024 * 1024
  /// Hooks of a running run's agents come many a second: its journal is read at most this often.
  static let readEveryMs: Double = 1_500
  /// A snapshot not written yet when the run's end is heard: read again this many times, this far apart.
  static let endRetries = 4
  static let endRetryMs = 1_500
  /// Runs kept per session (ended ones stay for the card until the conversation restarts).
  static let maxRuns = 10

  private final class Run {
    var run: WorkflowRun
    let phases: [WorkflowPhase]
    var ended = false
    var reading = false
    var readAt = -Double.infinity
    /// Snapshot re-reads left once the end was heard.
    var endRetries: Int
    /// The journal: bytes read so far (whole lines), and its lines cut to the fields the run needs.
    var offset = 0
    var lines: [String] = []
    /// A line longer than a chunk is being skipped (one agent's huge result): drop up to its end.
    var skipping = false

    init(run: WorkflowRun, phases: [WorkflowPhase], endRetries: Int) {
      self.run = run
      self.phases = phases
      self.endRetries = endRetries
    }
  }

  private final class Tracked {
    /// The session transcript (`<projects>/<slug>/<session>.jsonl`); its folder holds the runs.
    var transcript: String?
    /// In the order they were first heard of.
    var runs: [Run] = []
    var sent: [WorkflowRun]?

    func run(_ runId: String) -> Run? { runs.first { $0.run.runId?.jsEquals(runId) == true } }
  }

  /// What one pass over the journal read: the lines to keep and where the next pass starts.
  private struct JournalStep: Sendable {
    var lines: [String] = []
    var offset: Int
    var skipping: Bool
    /// False when the journal could not be read (not there yet).
    var ok = true
    /// The journal was shorter than the offset (cut or written anew): `lines` are all of it, from its start.
    var restarted = false
  }

  private var sessions: [String: Tracked] = [:]
  private let dirs: AgentDataDirs
  private let scheduler: any HookScheduler
  private let now: () -> Double
  private let skip: (String) -> Bool
  private let emit: (String, HookAgent, [WorkflowRun]) -> Void
  private let reads = PendingReads()

  public init(
    dirs: AgentDataDirs, scheduler: any HookScheduler, now: @escaping () -> Double,
    skip: @escaping (String) -> Bool = { _ in false }, emit: @escaping (String, HookAgent, [WorkflowRun]) -> Void
  ) {
    self.dirs = dirs
    self.scheduler = scheduler
    self.now = now
    self.skip = skip
    self.emit = emit
  }

  /// One hook call for an attached session.
  public func observe(_ sessionId: String, agent: HookAgent, event: String, payload: JSONValue) {
    guard agent == .claude, case .object = payload, !skip(sessionId) else { return }
    let tracked = sessions[sessionId] ?? Tracked()
    sessions[sessionId] = tracked
    if let transcript = GuiHistoryPaths.claudeTranscriptPath(payload["transcript_path"]?.string, dirs: dirs),
      !transcript.jsIncludes("/subagents/")
    {
      tracked.transcript = transcript
    }
    if event == "SessionStart" && payload["source"]?.string != "compact" {
      // A new, cleared or resumed conversation: its runs are another transcript's.
      if !tracked.runs.isEmpty {
        tracked.runs.removeAll()
        publish(sessionId, tracked)
      }
      return
    }
    if event == "PostToolUse", let launched = Workflows.launchedRun(payload) {
      if tracked.run(launched.runId) == nil {
        tracked.runs.removeFirst(max(0, tracked.runs.count - Self.maxRuns + 1))
        let run = WorkflowRun(
          key: launched.runId, runId: launched.runId, toolUseId: launched.toolUseId,
          name: launched.name ?? launched.runId, status: .running, phases: launched.phases, agents: [],
          startedAt: now())
        tracked.runs.append(Run(run: run, phases: launched.phases, endRetries: Self.endRetries))
        publish(sessionId, tracked)
      }
      return
    }
    // A workflow agent we have no run for (the PostToolUse was lost, or Wavi started after it): find its run.
    if payload["agent_type"]?.string == "workflow-subagent" && !tracked.runs.contains(where: { !$0.ended }) {
      reads.run { [weak self] in await self?.discover(sessionId, tracked) }
    }
    // The main thread's turn ended or it was woken by a finished task, or a subagent ended: a run may have ended.
    let maybeEnded =
      event == "Stop" || event == "SubagentStop"
      || (event == "UserPromptSubmit" && payload["source"]?.string == "system")
    for entry in tracked.runs where !entry.ended {
      if maybeEnded { entry.endRetries = Self.endRetries }
      if !entry.reading && (maybeEnded || now() - entry.readAt >= Self.readEveryMs) { read(sessionId, tracked, entry) }
    }
  }

  /// The session's terminal ended or was re-spawned: stop following it.
  public func forget(_ sessionId: String) {
    sessions[sessionId] = nil
  }

  /// Waits for the reads already started (tests).
  func settled() async { await reads.settled() }

  private func base(_ tracked: Tracked) -> String? {
    tracked.transcript.map { $0.jsSlice(0, -".jsonl".utf16.count) }
  }

  private func discover(_ sessionId: String, _ tracked: Tracked) async {
    guard let base = base(tracked) else { return }
    let names = await Self.list(NodePath.join(base, "subagents", "workflows"))
    let ids = names.filter { Workflows.isRunId($0) && tracked.run($0) == nil }
    guard !ids.isEmpty, sessions[sessionId] === tracked else { return }
    for runId in ids.suffix(Self.maxRuns) {
      let entry = Run(
        run: WorkflowRun(key: runId, runId: runId, name: runId, status: .running, phases: [], agents: []), phases: [],
        endRetries: 0)
      tracked.runs.append(entry)
      read(sessionId, tracked, entry)
    }
  }

  /// Marks the run as being read at once (hooks right after must not start a second read), then reads.
  private func read(_ sessionId: String, _ tracked: Tracked, _ entry: Run) {
    guard let base = base(tracked), let runId = entry.run.runId else { return }
    entry.reading = true
    entry.readAt = now()
    reads.run { [weak self] in await self?.finishRead(sessionId, tracked, entry, base, runId) }
  }

  private func finishRead(_ sessionId: String, _ tracked: Tracked, _ entry: Run, _ base: String, _ runId: String) async
  {
    var next = await Self.snapshot(NodePath.join(base, "workflows", "\(runId).json"))
    if next == nil {
      let step = await Self.readJournal(
        NodePath.join(base, "subagents", "workflows", runId, "journal.jsonl"), offset: entry.offset,
        skipping: entry.skipping)
      entry.lines = step.restarted ? step.lines : entry.lines + step.lines
      entry.offset = step.offset
      entry.skipping = step.skipping
      if step.ok {
        next = Workflows.runFromJournal(
          entry.lines.joined(separator: "\n"), runId: runId, name: entry.run.name, phases: entry.phases)
      }
    }
    entry.reading = false
    guard sessions[sessionId] === tracked, tracked.run(runId) === entry, var next else { return }
    if let toolUseId = entry.run.toolUseId { next.toolUseId = toolUseId }
    if next.startedAt == nil, let startedAt = entry.run.startedAt { next.startedAt = startedAt }
    entry.run = next
    entry.ended = !next.isLive
    publish(sessionId, tracked)
    // Its end was heard but the snapshot was not there yet: look again shortly.
    if !entry.ended && entry.endRetries > 0 {
      entry.endRetries -= 1
      _ = scheduler.schedule(afterMs: Self.endRetryMs) { [weak self] in
        guard let self, self.sessions[sessionId] === tracked, tracked.run(runId) === entry, !entry.ended,
          !entry.reading
        else { return }
        self.read(sessionId, tracked, entry)
      }
    }
  }

  private func publish(_ sessionId: String, _ tracked: Tracked) {
    let runs = tracked.runs.map(\.run)
    if let sent = tracked.sent, sent == runs { return }
    tracked.sent = runs
    emit(sessionId, .claude, runs)
  }

  @concurrent private static func list(_ dir: String) async -> [String] { AgentFiles.list(dir) }

  /// The snapshot, once Claude wrote it whole (one being written does not parse).
  @concurrent private static func snapshot(_ path: String) async -> WorkflowRun? {
    let text = AgentFiles.head(path, maxBytes: maxBytes)
    return text.isEmpty ? nil : OrderedJSON.parse(text).flatMap(Workflows.runFromSnapshot)
  }

  /// Reads the journal on from `offset`, a chunk at a time, keeping each whole line's few fields.
  @concurrent private static func readJournal(_ path: String, offset: Int, skipping: Bool) async -> JournalStep {
    var step = JournalStep(offset: offset, skipping: skipping)
    while true {
      guard let read = AgentFiles.chunk(path, offset: step.offset, maxBytes: journalChunk) else {
        step.ok = false
        return step
      }
      if read.size < step.offset {
        step = JournalStep(offset: 0, skipping: false)
        step.restarted = true
        continue
      }
      let chunk = read.bytes
      guard let end = chunk.lastIndex(of: 0x0A) else {
        // No whole line yet: a line being written, or one longer than a chunk (skipped to its end).
        if chunk.count == journalChunk {
          step.offset += chunk.count
          step.skipping = true
          continue
        }
        return step
      }
      var lines = chunk[..<end].split(separator: 0x0A, omittingEmptySubsequences: false)
      if step.skipping {
        lines.removeFirst()
        step.skipping = false
      }
      for line in lines {
        let text = String(decoding: line, as: UTF8.self)
        if !text.jsTrimmed.isEmpty, let kept = Workflows.compactJournalLine(text) { step.lines.append(kept) }
      }
      step.offset += end + 1
      if chunk.count < journalChunk { return step }
    }
  }
}
