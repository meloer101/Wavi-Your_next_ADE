// The subagents Claude Code starts inside its own session (PRD F21 v1.109, Figma 44B): shown under the session, never
// taken over. Port of src/main/hooks/subagents.ts `SubagentWatcher` (the parsers are WaviKit's Subagents). After the
// first hook that names an `agent_id`, `<transcript>/subagents/agent-<id>.meta.json` and the subagent's own transcript
// are read; the subagent is dropped at its SubagentStop. Files are only read, and only under Claude's projects folders
// (the hook payload's transcript path is checked). Only Claude: no other agent's subagents are on disk for the TS.
import Foundation
import WaviKit

@MainActor
public final class SubagentWatcher {
  private final class Sub {
    let id: String
    var title: String?
    var model: String?
    var foreground = false
    var reading = false
    var readAt = -Double.infinity
    /// Timed re-reads left (`Subagents.timedRetries`).
    var retries = Subagents.timedRetries

    init(id: String) { self.id = id }
  }

  private final class Tracked {
    var transcript: String?
    /// Running subagents, in the order they first spoke.
    var subs: [Sub] = []
    /// Stopped ones: a late hook of theirs does not bring them back.
    var ended: Set<[UInt16]> = []
    /// The list last sent (nil before the first): only changes are emitted, but a restarted session always hears once.
    var sent: [SubagentInfo]?
    /// The reads scheduled again, cancelled when the session is forgotten.
    var retries: [HookTimer] = []

    func sub(_ id: String) -> Sub? { subs.first { $0.id.jsEquals(id) } }
    func remove(_ id: String) { subs.removeAll { $0.id.jsEquals(id) } }
  }

  private var sessions: [String: Tracked] = [:]
  private let dirs: AgentDataDirs
  private let scheduler: any HookScheduler
  private let now: () -> Double
  private let isTeammate: (String, String) -> Bool
  private let emit: (String, HookAgent, [SubagentInfo]) -> Void
  private let reads = PendingReads()

  /// `isTeammate`: whether the session's team (TeamWatcher) has this agent as a teammate; then it is never listed.
  public init(
    dirs: AgentDataDirs, scheduler: any HookScheduler, now: @escaping () -> Double,
    isTeammate: @escaping (String, String) -> Bool = { _, _ in false },
    emit: @escaping (String, HookAgent, [SubagentInfo]) -> Void
  ) {
    self.dirs = dirs
    self.scheduler = scheduler
    self.now = now
    self.isTeammate = isTeammate
    self.emit = emit
  }

  /// One hook call for an attached session.
  public func observe(_ sessionId: String, agent: HookAgent, event: String, payload: JSONValue) {
    guard agent == .claude, case .object = payload else { return }
    let tracked = sessions[sessionId] ?? Tracked()
    sessions[sessionId] = tracked
    // Only the session's own transcript locates its subagents folder; a subagent's own one does not.
    if let transcript = GuiHistoryPaths.claudeTranscriptPath(payload["transcript_path"]?.string, dirs: dirs),
      !transcript.jsIncludes("/subagents/")
    {
      tracked.transcript = transcript
    }
    let id = Subagents.subagentId(of: payload)
    // A workflow's agents are the run's, listed under its row (WorkflowWatcher), not one row each (PRD F25).
    if payload["agent_type"]?.string == "workflow-subagent" { return }
    if event == "SessionStart" || event == "SessionEnd" {
      // A new, cleared or resumed conversation, or the agent quit: whatever ran belongs to a transcript no longer live.
      tracked.subs.removeAll()
      tracked.ended.removeAll()
      publish(sessionId, tracked)
      return
    }
    if event == "SubagentStop" {
      guard let id else { return }
      tracked.remove(id)
      tracked.ended.insert(id.jsKey)
      publish(sessionId, tracked)
      return
    }
    // A foreground subagent cannot outlive its turn: gone at the turn's end, or by the next prompt when the user
    // interrupted it (no Stop then).
    if (event == "Stop" || event == "UserPromptSubmit") && id == nil {
      tracked.subs.removeAll { $0.foreground }
      publish(sessionId, tracked)
      return
    }
    guard let id, !tracked.ended.contains(id.jsKey) else { return }
    let sub = tracked.sub(id) ?? Sub(id: id)
    if tracked.sub(id) == nil { tracked.subs.append(sub) }
    if (sub.title == nil || sub.model == nil) && !sub.reading && now() - sub.readAt >= Double(Subagents.retryMs) {
      readSub(sessionId, tracked, sub)
    }
  }

  /// The session's terminal ended or was re-spawned: stop following it.
  public func forget(_ sessionId: String) {
    for timer in sessions[sessionId]?.retries ?? [] { timer.cancel() }
    sessions[sessionId] = nil
  }

  /// Waits for the reads already started (tests).
  func settled() async { await reads.settled() }

  /// Marks the subagent as being read at once (a hook right after must not start a second read), then reads.
  private func readSub(_ sessionId: String, _ tracked: Tracked, _ sub: Sub) {
    guard let transcript = tracked.transcript else { return }
    sub.reading = true
    sub.readAt = now()
    reads.run { [weak self] in await self?.read(sessionId, tracked, sub, transcript) }
  }

  private func read(_ sessionId: String, _ tracked: Tracked, _ sub: Sub, _ transcript: String) async {
    let dir = NodePath.join(transcript.jsSlice(0, -".jsonl".utf16.count), "subagents")
    let meta = await Self.meta(NodePath.join(dir, "agent-\(sub.id).meta.json"))
    // A teammate ends each turn with a SubagentStop and starts the next with a SubagentStart (PRD §6.20): it is no
    // subagent, and never listed as one (its row is the team's).
    if let meta, meta.teammate {
      if tracked.sub(sub.id) === sub { tracked.remove(sub.id) }
      tracked.ended.insert(sub.id.jsKey)
      sub.reading = false
      return
    }
    if let meta {
      sub.foreground = meta.foreground
      sub.title = meta.title ?? sub.title
      sub.model = meta.model ?? sub.model
    }
    if sub.model == nil { sub.model = await Self.model(NodePath.join(dir, "agent-\(sub.id).jsonl")) }
    sub.reading = false
    // Forgotten, restarted or stopped while reading: the answer is about something no longer listed.
    guard sessions[sessionId] === tracked, tracked.sub(sub.id) === sub else { return }
    publish(sessionId, tracked)
    if (sub.title == nil || sub.model == nil) && sub.retries > 0 {
      sub.retries -= 1
      tracked.retries.append(
        scheduler.schedule(afterMs: Subagents.retryMs) { [weak self] in
          guard let self, self.sessions[sessionId] === tracked, tracked.sub(sub.id) === sub, !sub.reading else {
            return
          }
          self.readSub(sessionId, tracked, sub)
        })
    }
  }

  private func publish(_ sessionId: String, _ tracked: Tracked) {
    // Two sources say "teammate": its meta (readSub; there before the spawn names it) and the team's own list.
    let items = tracked.subs.compactMap { sub -> SubagentInfo? in
      guard let title = sub.title, !isTeammate(sessionId, sub.id) else { return nil }
      return SubagentInfo(id: sub.id, title: title, model: sub.model)
    }
    if let sent = tracked.sent, sent == items { return }
    tracked.sent = items
    emit(sessionId, .claude, items)
  }

  @concurrent private static func meta(_ path: String) async -> SubagentMeta? {
    Subagents.parseMeta(AgentFiles.head(path, maxBytes: Subagents.metaBytes))
  }

  @concurrent private static func model(_ path: String) async -> String? {
    Subagents.transcriptModel(AgentFiles.head(path, maxBytes: Subagents.headBytes))
  }
}
