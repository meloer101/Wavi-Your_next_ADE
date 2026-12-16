// A session's live status as the app last saw it, kept in the profile (`session-status.json`) so that an agent the pty
// daemon kept running through a relaunch comes back as it was (运行中, 等你处理, 有新回复…) instead of 空闲 until its
// next hook or title. It is only ever put back on a reattach to a live process (`reattached(exited: false)`): a launch
// starts over, and a terminal the daemon saw end is 已退出 whatever was saved. The hooks the daemon journaled meanwhile
// and the title and screen heal it from there. Swift-only (the TS app kept no status across restarts). Pure.

public struct SavedSessionStatus: Codable, Hashable, Sendable {
  public struct SavedAsk: Codable, Hashable, Sendable {
    public var key: String
    public var agent: String
    public var label: String
    public var at: Double
    public var kind: String?
  }

  /// `SessionStatus` raw value.
  public var status: String
  public var action: String?
  public var toolAction: String?
  public var since: Double
  /// `AgentPhase` raw value: `ready`, or `exited` (the agent went back to the shell).
  public var phase: String
  public var turnStartedAt: Double?
  public var finishedAt: Double?
  public var background: String?
  public var asks: [SavedAsk]
  /// What the session goes back to once its asks are answered (`Underneath`).
  public var underStatus: String?
  public var underAction: String?
  public var hooksSeen: Bool
  /// Epoch ms it was saved.
  public var savedAt: Double

  /// What is worth keeping of a state: an agent session that is up and not plainly idle, or whose agent went back to
  /// the shell; nil for anything else (a shell, an agent not started yet, an idle one: a reattach makes it that anyway,
  /// a terminal that ended: nothing reattaches it).
  public static func of(_ state: SessionState, now: Double) -> SavedSessionStatus? {
    guard case .agent = state.kind, !state.ended, let phase = state.phase, phase == .ready || phase == .exited else {
      return nil
    }
    if state.status == .idle && phase != .exited { return nil }
    return SavedSessionStatus(
      status: state.status.rawValue, action: state.currentAction, toolAction: state.toolAction,
      since: state.statusSince, phase: phase.rawValue, turnStartedAt: state.turnStartedAt,
      finishedAt: state.finishedAt, background: state.background,
      asks: state.asks.map {
        SavedAsk(key: $0.key, agent: $0.agent, label: $0.label, at: $0.at, kind: $0.kind?.rawValue)
      },
      underStatus: state.under?.status.rawValue, underAction: state.under?.action, hooksSeen: state.hooksSeen,
      savedAt: now)
  }

  /// `state` (just reattached to its live process: phase ready) with this status back. The clock of the self-heals
  /// starts now; a reply the user is looking at is read.
  public func restore(into state: SessionState, now: Double) -> SessionState {
    guard state.phase == .ready, let status = SessionStatus(rawValue: status), let phase = AgentPhase(rawValue: phase),
      phase == .ready || phase == .exited, status != .exited || phase == .exited
    else { return state }
    var out = state
    out.status = status
    out.currentAction = action
    out.toolAction = toolAction
    out.statusSince = since
    out.turnStartedAt = turnStartedAt
    out.finishedAt = finishedAt
    out.background = background
    out.asks = asks.map {
      Ask(key: $0.key, agent: $0.agent, label: $0.label, at: $0.at, kind: $0.kind.flatMap(AskKind.init))
    }
    out.under = underStatus.flatMap(SessionStatus.init).map { Underneath(status: $0, action: underAction) }
    out.hooksSeen = hooksSeen || state.hooksSeen
    out.lastEventAt = now
    if phase == .exited {
      out.phase = .exited
      out.phaseSince = now
      out.asks = []
      out.under = nil
    }
    if out.viewing && out.status == .doneUnread { out.status = .idle }
    return out
  }
}
