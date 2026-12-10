// The agent's own session title (PRD F2, §6.6, §6.7), read back after hooks: port of src/main/hooks/agent-title.ts
// `AgentTitleWatcher` (the parsers are WaviKit's AgentTitle). Claude: the transcript named by the hook payload's
// `transcript_path`, confined to Claude's projects folders; Codex: $CODEX_HOME/session_index.jsonl by the hook's
// `session_id`. Gemini, Qwen, OpenCode and Pi keep no title file the TS reads: their hooks are followed but never read.
// Hooks schedule the looks (the TS timers, on the relay's HookScheduler); the reads run off the main actor.
import Foundation
import WaviKit

@MainActor
public final class AgentTitleWatcher {
  private final class Tracked {
    let agent: HookAgent
    /// Claude: the transcript.
    var transcript: String?
    /// Codex: the thread id (`session_id`).
    var threadId: String?
    var timers: [HookTimer] = []
    /// Last title sent for this session; only changes are emitted.
    var sent: String?

    init(agent: HookAgent) { self.agent = agent }
  }

  private var sessions: [String: Tracked] = [:]
  private let dirs: AgentDataDirs
  private let scheduler: any HookScheduler
  private let emit: (String, HookAgent, String) -> Void
  private let reads = PendingReads()

  public init(
    dirs: AgentDataDirs, scheduler: any HookScheduler, emit: @escaping (String, HookAgent, String) -> Void
  ) {
    self.dirs = dirs
    self.scheduler = scheduler
    self.emit = emit
  }

  /// One hook call for an attached session.
  public func observe(_ sessionId: String, agent: HookAgent, event: String, payload: JSONValue) {
    guard case .object = payload else { return }
    var tracked = sessions[sessionId]
    if tracked == nil || tracked?.agent != agent {
      if tracked != nil { forget(sessionId) }
      tracked = Tracked(agent: agent)
      sessions[sessionId] = tracked
    }
    guard let tracked else { return }
    switch agent {
    case .claude:
      if let transcript = GuiHistoryPaths.claudeTranscriptPath(payload["transcript_path"]?.string, dirs: dirs) {
        tracked.transcript = transcript
      }
      // A resumed conversation already has its title; a new one gets it shortly after the first prompt.
      let named = tracked.sent != nil
      switch event {
      case "SessionStart": schedule(sessionId, [0])
      case "Stop": schedule(sessionId, named ? [0] : AgentTitle.claudeUnnamedAfterStopMs)
      case "UserPromptSubmit":
        schedule(sessionId, named ? AgentTitle.claudeAfterPromptMs : AgentTitle.claudeUnnamedAfterPromptMs)
      default: break
      }
    case .codex:
      let id = payload["session_id"]?.string
      if AgentLaunch.isSafeAgentSessionId(id) { tracked.threadId = id }
      if event == "Stop" {
        schedule(sessionId, AgentTitle.codexAfterStopMs)
      } else if event == "SessionStart" || event == "UserPromptSubmit" {
        schedule(sessionId, [0])
      }
    case .gemini, .qwen, .opencode, .pi:
      break
    }
  }

  /// The session's terminal ended or was re-spawned: stop looking.
  public func forget(_ sessionId: String) {
    guard let tracked = sessions.removeValue(forKey: sessionId) else { return }
    for timer in tracked.timers { timer.cancel() }
  }

  /// Waits for the reads already started (tests).
  func settled() async { await reads.settled() }

  private func schedule(_ sessionId: String, _ delays: [Int]) {
    guard let tracked = sessions[sessionId] else { return }
    for timer in tracked.timers { timer.cancel() }
    tracked.timers = delays.map { ms in
      scheduler.schedule(afterMs: ms) { [weak self] in
        self?.reads.run { [weak self] in await self?.check(sessionId, tracked) }
      }
    }
  }

  private func check(_ sessionId: String, _ tracked: Tracked) async {
    var title: String?
    if tracked.agent == .claude, let transcript = tracked.transcript {
      title = await Self.claudeTitle(transcript)
    } else if tracked.agent == .codex, let threadId = tracked.threadId {
      title = await Self.codexTitle(PosixPath.join(dirs.codexHome, "session_index.jsonl"), threadId)
    }
    // Forgotten or replaced while reading: the answer belongs to a process that is gone.
    guard let title, sessions[sessionId] === tracked, tracked.sent?.jsEquals(title) != true else { return }
    tracked.sent = title
    emit(sessionId, tracked.agent, title)
  }

  @concurrent private static func claudeTitle(_ path: String) async -> String? {
    AgentTitle.parseClaudeTitle(AgentFiles.tail(path, maxBytes: AgentTitle.claudeTailBytes))
  }

  @concurrent private static func codexTitle(_ path: String, _ threadId: String) async -> String? {
    AgentTitle.parseCodexTitle(AgentFiles.tail(path, maxBytes: AgentTitle.codexTailBytes), threadId: threadId)
  }
}
