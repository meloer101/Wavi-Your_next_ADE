// Pure per-session status reducer (PRD §3.1). Port of src/shared/session-state-machine.ts;
// Tests/WaviKitTests/Vectors/session-state-machine.json replays its scenarios step by step in both languages. No
// timers, no store: the caller feeds it signals, a clock (`now`, epoch ms) and the interface language. Hooks can drop
// events, so the reducer also knows how to self-heal.

/// Where the agent process is in its life (transient, not persisted).
public enum AgentPhase: String, Hashable, Sendable {
  case notStarted = "not-started"
  case starting, ready, blocked, exited
}

public enum AskKind: String, Hashable, Sendable {
  case permission, question
}

/// Something the agent waits on the user for: a permission dialog or a question for one tool call (`key` =
/// toolCallKey), or a Notification that names no call (`key` = ""). `agent` is the subagent that asked, "" for the main
/// thread.
public struct Ask: Hashable, Sendable {
  public var key: String
  public var agent: String
  public var label: String
  public var at: Double
  public var kind: AskKind?
}

/// What a session does apart from its asks: its status once the last ask is answered.
public struct Underneath: Hashable, Sendable {
  public var status: SessionStatus
  public var action: String?

  public init(status: SessionStatus, action: String? = nil) {
    self.status = status
    self.action = action
  }
}

public enum Signal: Equatable, Sendable {
  case event(AgentEvent)
  /// The PTY process is gone.
  case ptyExit(code: Int)
  /// Terminal title (OSC 0/2).
  case title(String)
  /// The program's own state on the terminal (OSC 7501).
  case programStatus(ProgramStatus)
  /// The session became visible with the window focused.
  case viewed
  case unviewed
  case tick
  /// The agent is (re)started in this session: fresh state, phase `starting`. No-op without a phase.
  case launch
  /// The PTY could not be started at all.
  case launchFailed
  /// The launch script's OSC marker: the agent process ended, or the CLI is not installed.
  case agentMarker(AgentMarker)
  /// The session's visible terminal text, fed while the screen can change the state.
  case screen(String)
  /// The hook watchdog reports silence after launch.
  case hooksSilent
  /// After an app restart the session's agent was still in the pty daemon: up, or its terminal ended meanwhile.
  case reattached(exited: Bool)
  /// A GUI session's agent is up (PRD F23).
  case opened
}

public struct SessionState: Hashable, Sendable {
  public var kind: AgentKind
  public var status: SessionStatus
  /// Shown in the sidebar / header; cleared when the turn stops.
  public var currentAction: String?
  /// Epoch ms of the last agent event; drives self-heal.
  public var lastEventAt: Double
  /// Epoch ms of the last sign of life; drives sorting.
  public var lastActivityAt: Double
  public var viewing: Bool
  /// The terminal title says the agent is idle (Claude: `✳` prefix).
  public var titleIdle = false
  /// The action of the latest tool call, kept so `needs_you` can say what is being asked.
  public var toolAction: String?
  /// The PTY has exited; nothing but a new launch changes the state.
  public var ended: Bool
  /// Nil = not tracked (shells).
  public var phase: AgentPhase?
  public var phaseSince: Double
  public var blocked: BlockedReason?
  /// Some hook event has arrived since the launch.
  public var hooksSeen = false
  /// The agent is up but its hooks never reported (Claude): status can only follow the terminal title.
  public var hooksSilent = false
  /// Since when a `needs_you` session's input footer has been back on screen.
  public var footerSince: Double?
  /// `running` was inferred from a busy title alone.
  public var titleRun = false
  /// The CLI reports its state with OSC 7501: that wins over its title.
  public var programStatus = false
  /// Codex only: `needs_you` was inferred from the `Action Required` title.
  public var titleAction = false
  /// One line of the agent's last reply; cleared when a new prompt starts a turn.
  public var lastReply: String?
  /// Epoch ms the last turn finished (Stop).
  public var finishedAt: Double?
  /// Epoch ms `status` last changed.
  public var statusSince: Double
  /// Epoch ms the current turn began.
  public var turnStartedAt: Double?
  /// Pending asks, oldest first; `needs_you` holds while any is left.
  public var asks: [Ask] = []
  /// While asks are pending: what the session goes back to once they are answered.
  public var under: Underneath?
  /// The TUI's title showed a dialog since the newest ask.
  public var dialogSeen = false
  /// The main turn ended but a Claude workflow run goes on behind it: what the session row says while it does.
  public var background: String?
  /// The latest live workflow run's line from the last `workflows` list.
  public var runLine: String?

  public struct Options: Hashable, Sendable {
    public var status: SessionStatus?
    public var currentAction: String?
    public var viewing: Bool?
    public var lastActivityAt: Double?
    public var phase: AgentPhase?
    public var lastReply: String?
    public var finishedAt: Double?
    public var statusSince: Double?

    public init(
      status: SessionStatus? = nil, currentAction: String? = nil, viewing: Bool? = nil, lastActivityAt: Double? = nil,
      phase: AgentPhase? = nil, lastReply: String? = nil, finishedAt: Double? = nil, statusSince: Double? = nil
    ) {
      self.status = status
      self.currentAction = currentAction
      self.viewing = viewing
      self.lastActivityAt = lastActivityAt
      self.phase = phase
      self.lastReply = lastReply
      self.finishedAt = finishedAt
      self.statusSince = statusSince
    }
  }

  public init(kind: AgentKind, now: Double, options: Options = Options()) {
    let status = options.status ?? .idle
    self.kind = kind
    self.status = kind == .shell && status != .exited ? .idle : status
    currentAction = options.currentAction
    lastEventAt = now
    lastActivityAt = options.lastActivityAt ?? now
    viewing = options.viewing ?? false
    toolAction = options.currentAction
    ended = status == .exited
    phase = kind != .shell ? options.phase : nil
    phaseSince = now
    lastReply = options.lastReply.flatMap { $0.isEmpty ? nil : $0 }
    finishedAt = options.finishedAt
    statusSince = options.statusSince ?? options.lastActivityAt ?? now
  }

  func with(_ change: (inout SessionState) -> Void) -> SessionState {
    var copy = self
    change(&copy)
    return copy
  }

  /// Back to running a turn with no asks.
  mutating func clearAsks() {
    asks = []
    under = nil
  }
}

public enum SessionStateMachine {
  /// Claude: `running` with an idle `✳` title and no hook event for this long is a turn that ended without a Stop.
  public static let claudeIdleHealMs = 6_000.0
  /// An agent that shows nothing recognisable for this long after launch is handed to the user anyway.
  public static let startupTimeoutMs = 6_000.0
  /// `needs_you` whose dialog is gone from the screen for this long goes back to idle.
  public static let needsYouHealMs = 2_000.0
  /// A busy title right after an event is the tail of that event, not new work.
  static let titleSettleMs = 2_000.0
  static let messageMaxChars = 80
  /// Codex: a turn whose title went idle and that has been silent this long is over (PRD §6.7).
  public static let codexIdleHealMs = 4_000.0
  /// An agent that starts another tool call this long after asking about one has had that ask settled.
  public static let askSettleMs = 1_500.0

  /// What the oldest pending ask waits for, when the session waits for one.
  public static func askKindOf(_ state: SessionState) -> AskKind? { state.asks.first?.kind }

  // MARK: Titles and text

  /// `/^✳/`
  static func idleTitle(_ title: String) -> Bool { title.utf16.first == 0x2733 }

  /// `/^[⠀-⣿◐◑◒◓]/`: Braille frames and the quarter-circle frames Claude Code 2.1.x animates.
  static func busyTitle(_ title: String) -> Bool {
    guard let first = title.utf16.first else { return false }
    return (0x2800...0x28FF).contains(first) || (0x25D0...0x25D3).contains(first)
  }

  /// `/^\[ [.!] \] Action Required/`
  static func codexActionTitle(_ title: String) -> Bool {
    let units = Array(title.utf16)
    guard units.count >= 6, units[0] == 0x5B, units[1] == 0x20, units[2] == 0x2E || units[2] == 0x21,
      units[3] == 0x20, units[4] == 0x5D
    else { return false }
    return Array(units[5...]).starts(with: " Action Required".utf16)
  }

  static func clip(_ text: String?) -> String? {
    guard let text, !text.isEmpty else { return nil }
    let flat = JSText.collapseWhitespace(text.utf16)
    if flat.isEmpty { return nil }
    return flat.count > messageMaxChars ? JSText.string(flat[..<messageMaxChars]) + "…" : JSText.string(flat)
  }

  /// `l.replace(/^\s*(?:#{1,6}\s+|[-*+]\s+|>\s*|\d+[.)]\s+)/, '')`: a Markdown heading, bullet, quote or number.
  static func dropMarker(_ line: [UInt16]) -> ArraySlice<UInt16> {
    var i = 0
    while i < line.count, JSText.isWhitespace(line[i]) { i += 1 }
    func spaces(from start: Int, min: Int) -> Int? {
      var j = start
      while j < line.count, JSText.isWhitespace(line[j]) { j += 1 }
      return j - start >= min ? j : nil
    }
    guard i < line.count else { return line[...] }
    let unit = line[i]
    var end: Int?
    if unit == 0x23 {
      var j = i
      while j < line.count, line[j] == 0x23 { j += 1 }
      if j - i <= 6 { end = spaces(from: j, min: 1) }
    } else if unit == 0x2D || unit == 0x2A || unit == 0x2B {
      end = spaces(from: i + 1, min: 1)
    } else if unit == 0x3E {
      end = spaces(from: i + 1, min: 0)
    } else if JSCheck.isDigit(unit) {
      var j = i
      while j < line.count, JSCheck.isDigit(line[j]) { j += 1 }
      if j < line.count, line[j] == 0x2E || line[j] == 0x29 { end = spaces(from: j + 1, min: 1) }
    }
    guard let end else { return line[...] }
    return line[end...]
  }

  /// The line of a reply worth showing in one row: its last non-empty line, without Markdown markers, whitespace
  /// collapsed and clipped.
  public static func replyLine(_ text: String?) -> String? {
    guard let text, !text.isEmpty else { return nil }
    let lines = text.utf16.split(separator: 0x0A, omittingEmptySubsequences: false).map { raw -> [UInt16] in
      let rest = dropMarker(Array(raw))
      var out: [UInt16] = []
      var i = rest.startIndex
      while i < rest.endIndex {
        let unit = rest[i]
        if (unit == 0x2A || unit == 0x5F) && i + 1 < rest.endIndex && rest[i + 1] == unit {
          i += 2
        } else if unit == 0x60 {
          i += 1
        } else {
          out.append(unit)
          i += 1
        }
      }
      return Array(JSText.trim(out[...]))
    }
    let rule: Set<UInt16> = [0x2D, 0x2A, 0x5F, 0x3D, 0x60, 0x7E]
    let line = lines.last { !$0.isEmpty && !($0.count >= 3 && $0.allSatisfy(rule.contains)) }
    return clip(line.map { JSText.string($0) })
  }

  // MARK: Asks

  static func confirmLabel(_ action: String?, _ lang: Lang) -> String {
    guard let action, !action.isEmpty else { return localized("等你确认", lang) }
    return localized("等你确认：\(action)", lang)
  }

  /// `needs_you` names the oldest ask (the one the TUI shows) and how many wait.
  static func askLabel(_ asks: [Ask], _ lang: Lang) -> String {
    guard let first = asks.first else { return localized("等你确认", lang) }
    guard asks.count > 1 else { return first.label }
    let label = first.label
    let count = asks.count
    return localized("\(label)（共 \(count) 项）", lang)
  }

  static func running(_ state: SessionState, _ now: Double, _ action: String?) -> SessionState {
    state.with {
      $0.status = .running
      $0.currentAction = action
      $0.toolAction = action
      $0.lastEventAt = now
      $0.lastActivityAt = now
      $0.clearAsks()
    }
  }

  /// What the session is doing apart from its asks.
  static func underneath(_ state: SessionState) -> Underneath {
    if state.status != .needsYou { return Underneath(status: state.status, action: state.currentAction) }
    return state.under ?? Underneath(status: .running, action: state.toolAction)
  }

  /// Adds an ask (once per call). A main-thread call that asks proves the main turn runs; a subagent's or an unnamed
  /// one keeps whatever the session was doing.
  static func addAsk(_ state: SessionState, _ ask: Ask, _ now: Double, _ lang: Lang) -> SessionState {
    let known = state.asks.contains { $0.agent == ask.agent && $0.key == ask.key }
    let asks = known ? state.asks : state.asks + [ask]
    let under =
      ask.key != "" && ask.agent == ""
      ? Underneath(status: .running, action: state.toolAction) : underneath(state)
    // Claude's title is `✳` while a dialog is up; one already idle may be that dialog's.
    let dialogSeen = known ? state.dialogSeen : state.kind == .agent(.claude) && state.titleIdle
    return state.with {
      $0.status = .needsYou
      $0.asks = asks
      $0.under = under
      $0.dialogSeen = dialogSeen
      $0.currentAction = askLabel(asks, lang)
      $0.lastEventAt = now
      $0.lastActivityAt = now
    }
  }

  /// A busy title after the dialog was seen: every ask was answered and the agent works again.
  static func dialogsAnswered(_ state: SessionState, _ now: Double) -> SessionState? {
    guard state.status == .needsYou, !state.asks.isEmpty, state.dialogSeen else { return nil }
    let under = state.under?.status == .running ? state.under?.action : nil
    return state.with {
      $0.status = .running
      $0.currentAction = under ?? state.toolAction
      $0.clearAsks()
      $0.dialogSeen = false
      $0.titleIdle = false
      $0.lastActivityAt = now
    }
  }

  /// The asks left after some were answered: still `needs_you`, or back to what the session does underneath.
  static func withAsks(_ state: SessionState, _ asks: [Ask], _ lang: Lang) -> SessionState {
    if !asks.isEmpty {
      return state.with {
        $0.status = .needsYou
        $0.asks = asks
        $0.currentAction = askLabel(asks, lang)
      }
    }
    if state.status != .needsYou { return state.asks.isEmpty ? state : state.with { $0.clearAsks() } }
    let under = underneath(state)
    return state.with {
      $0.status = under.status
      $0.currentAction = under.action
      $0.clearAsks()
    }
  }

  /// Nothing waits on the user and no turn runs: idle, or what a finished turn left underneath its asks.
  static func settledIdle(_ state: SessionState) -> SessionState {
    if let background = state.background {
      return state.with {
        $0.status = .running
        $0.currentAction = background
        $0.toolAction = nil
        $0.clearAsks()
      }
    }
    let under = state.status == .needsYou ? state.under : nil
    let status: SessionStatus =
      if let under, under.status == .doneUnread || under.status == .error { under.status } else { .idle }
    return state.with {
      $0.status = status
      $0.currentAction = status == .error ? under?.action : nil
      $0.toolAction = nil
      $0.clearAsks()
    }
  }

  /// Asks the agent's own calls no longer back: the oldest ask of this call, else (input rewritten) of this tool.
  static func answered(_ asks: [Ask], _ agent: String, _ tool: String, _ input: [String: JSONValue]) -> [Ask] {
    if asks.isEmpty { return asks }
    let key = ToolCall.toolCallKey(tool, input)
    let at =
      asks.firstIndex { $0.agent == agent && $0.key == key }
      ?? asks.firstIndex { $0.agent == agent && $0.key.jsStarts(with: "\(tool):") }
    var left = asks
    if let at { left.remove(at: at) }
    // A main-thread call also answers what a Notification asked without naming a call.
    return agent == "" ? left.filter { !($0.agent == "" && $0.key == "") } : left
  }

  // MARK: Events

  /// The state after an agent event; nil when the event leaves `state` itself (the TS returns the same object), which
  /// the caller tells apart from a copy that only looks the same.
  static func reduceEvent(_ state: SessionState, _ event: AgentEvent, _ now: Double, _ lang: Lang) -> SessionState? {
    let touched = state.with {
      $0.lastEventAt = now
      $0.lastActivityAt = now
    }
    switch event {
    case .sessionStart:
      // A fresh agent is idle; a restart after a failure clears the error. Compaction mid-turn stays running.
      guard state.status == .error || state.status == .exited else { return touched }
      return touched.with {
        $0.status = .idle
        $0.currentAction = nil
        $0.toolAction = nil
        $0.clearAsks()
      }

    case .promptSubmit:
      // A new turn: a dialog of the main thread cannot be up while a prompt is sent. A subagent's still may be.
      let asks = state.asks.filter { $0.agent != "" }
      if asks.isEmpty {
        return running(state, now, nil).with {
          $0.lastReply = nil
          $0.background = nil
        }
      }
      return touched.with {
        $0.status = .needsYou
        $0.asks = asks
        $0.currentAction = askLabel(asks, lang)
        $0.under = Underneath(status: .running)
        $0.toolAction = nil
        $0.lastReply = nil
        $0.background = nil
      }

    case .toolStart(let tool, let input, let agentId):
      let action = CurrentAction.line(tool: tool, input: input, lang: lang)
      let agent = agentId ?? ""
      // Its own earlier asks are settled now (see askSettleMs); an unnamed one by any main-thread call.
      let asks = state.asks.filter { $0.agent != agent || ($0.key != "" && now - $0.at < askSettleMs) }
      if tool == "AskUserQuestion" {
        let base = withAsks(state, asks, lang).with { $0.lastEventAt = now }
        let ask = Ask(key: ToolCall.toolCallKey(tool, input), agent: agent, label: action, at: now, kind: .question)
        return addAsk(base, ask, now, lang).with { $0.toolAction = action }
      }
      // A subagent's work says nothing about the main turn; only its asks count.
      if agent != "" { return asks.count == state.asks.count ? nil : withAsks(state, asks, lang) }
      if !asks.isEmpty {
        return touched.with {
          $0.asks = asks
          $0.status = .needsYou
          $0.currentAction = askLabel(asks, lang)
          $0.under = Underneath(status: .running, action: action)
          $0.toolAction = action
        }
      }
      return running(state, now, action)

    case .toolEnd(let tool, let input, _, let agentId):
      let agent = agentId ?? ""
      let asks = answered(state.asks, agent, tool, input)
      if agent != "" { return asks.count == state.asks.count ? nil : withAsks(state, asks, lang) }
      // Another ask still waits: needs_you stays, the main turn runs underneath.
      if !asks.isEmpty {
        return touched.with {
          $0.asks = asks
          $0.status = .needsYou
          $0.currentAction = askLabel(asks, lang)
          $0.under = Underneath(status: .running, action: state.toolAction)
        }
      }
      return running(state, now, state.toolAction)

    case .permissionRequest(let tool, let input, let agentId):
      let action = CurrentAction.line(tool: tool, input: input, lang: lang)
      let ask = Ask(
        key: ToolCall.toolCallKey(tool, input), agent: agentId ?? "", label: localized("等你确认：\(action)", lang),
        at: now, kind: .permission)
      return addAsk(state, ask, now, lang)

    case .subagentStop(let agentId):
      let asks = state.asks.filter { $0.agent != agentId }
      return asks.count == state.asks.count ? nil : withAsks(state, asks, lang)

    case .notification(let kind):
      if kind == .permission || kind == .question {
        // Its PermissionRequest (about 6 s earlier) already named what is asked.
        if !state.asks.isEmpty { return touched }
        let label =
          kind == .permission ? confirmLabel(state.toolAction, lang) : (state.toolAction ?? localized("等你回答", lang))
        let ask = Ask(key: "", agent: "", label: label, at: now, kind: kind == .permission ? .permission : .question)
        return addAsk(state, ask, now, lang)
      }
      // Claude sends idle_prompt only while its prompt is idle: no turn, no dialog up, no background agent.
      if kind == .idle && (state.status == .running || state.status == .needsYou) { return settledIdle(touched) }
      return touched

    case .stop(let message, let workflows):
      let finished = touched.with {
        $0.currentAction = nil
        $0.toolAction = nil
        $0.lastReply = replyLine(message)
        $0.finishedAt = now
      }
      let asks = state.asks.filter { $0.agent != "" }
      // A workflow run goes on behind the ended turn (PRD F25): still running until it ends.
      if let workflows, workflows != 0 {
        let background = state.background ?? state.runLine ?? "workflow"
        if !asks.isEmpty {
          return finished.with {
            $0.background = background
            $0.status = .needsYou
            $0.asks = asks
            $0.currentAction = askLabel(asks, lang)
            $0.under = Underneath(status: .running, action: background)
          }
        }
        return finished.with {
          $0.background = background
          $0.status = .running
          $0.currentAction = background
          $0.clearAsks()
        }
      }
      let status: SessionStatus = state.viewing ? .idle : .doneUnread
      // A background subagent may still wait on the user after the main turn ended.
      if !asks.isEmpty {
        return finished.with {
          $0.status = .needsYou
          $0.asks = asks
          $0.currentAction = askLabel(asks, lang)
          $0.under = Underneath(status: status)
          $0.background = nil
        }
      }
      return finished.with {
        $0.status = status
        $0.clearAsks()
        $0.background = nil
      }

    case .workflows(let runs):
      let live = runs.filter(\.isLive)
      let runLine = live.last.map(Workflows.workflowLine)
      guard state.background != nil else {
        return runLine == state.runLine ? nil : state.with { $0.runLine = runLine }
      }
      let base = state.with { $0.runLine = runLine }
      if let runLine {
        if runLine == state.background { return base }
        if state.status == .running {
          return base.with {
            $0.background = runLine
            $0.currentAction = runLine
          }
        }
        if state.status == .needsYou && state.under?.status == .running {
          return base.with {
            $0.background = runLine
            $0.under = Underneath(status: .running, action: runLine)
          }
        }
        return base.with { $0.background = runLine }
      }
      // The last run ended: the turn's work is done.
      let status: SessionStatus = state.viewing ? .idle : .doneUnread
      if state.status == .running {
        return base.with {
          $0.background = nil
          $0.status = status
          $0.currentAction = nil
          $0.toolAction = nil
          $0.finishedAt = now
          $0.lastActivityAt = now
        }
      }
      if state.status == .needsYou {
        return base.with {
          $0.background = nil
          $0.under = Underneath(status: status)
        }
      }
      return base.with { $0.background = nil }

    case .stopFailure(let message, _):
      let message = clip(message)
      let asks = state.asks.filter { $0.agent != "" }
      if !asks.isEmpty {
        return touched.with {
          $0.status = .needsYou
          $0.asks = asks
          $0.currentAction = askLabel(asks, lang)
          $0.under = Underneath(status: .error, action: message)
          $0.toolAction = nil
        }
      }
      return touched.with {
        $0.status = .error
        $0.currentAction = message
        $0.toolAction = nil
        $0.clearAsks()
      }

    case .sessionEnd(let reason):
      // /clear and /resume end the old conversation and start another a moment later.
      if reason == "clear" || reason == "resume" {
        return touched.with {
          $0.status = .idle
          $0.currentAction = nil
          $0.toolAction = nil
          $0.clearAsks()
          $0.background = nil
        }
      }
      // Only the PTY exiting is final: a SessionStart after this revives the session.
      return touched.with {
        $0.status = .exited
        $0.currentAction = nil
        $0.toolAction = nil
        $0.clearAsks()
        $0.background = nil
        if state.phase != nil {
          $0.phase = .exited
          $0.phaseSince = now
          $0.blocked = nil
        }
      }

    case .agentTitle, .context, .todos, .checks, .agentExit, .billing, .subagents, .team, .agentSettings, .crons:
      // A name or a metric, not activity: it can arrive well after the turn ended.
      return nil
    }
  }

  // MARK: Lifecycle and screen

  static func launched(_ state: SessionState, _ now: Double) -> SessionState {
    guard state.phase != nil else { return state }
    return state.with {
      $0.status = .idle
      $0.currentAction = nil
      $0.toolAction = nil
      $0.ended = false
      $0.phase = .starting
      $0.phaseSince = now
      $0.blocked = nil
      $0.hooksSeen = false
      $0.hooksSilent = false
      $0.footerSince = nil
      $0.titleIdle = false
      $0.titleRun = false
      $0.titleAction = false
      $0.lastEventAt = now
      $0.lastActivityAt = now
      $0.clearAsks()
    }
  }

  static func ready(_ state: SessionState, _ now: Double) -> SessionState {
    state.with {
      $0.phase = .ready
      $0.phaseSince = now
      $0.blocked = nil
    }
  }

  static func blockedBy(_ state: SessionState, _ reason: BlockedReason, _ now: Double, _ lang: Lang) -> SessionState {
    if state.phase == .blocked && state.blocked == reason { return state }
    return state.with {
      $0.phase = .blocked
      $0.phaseSince = now
      $0.blocked = reason
      $0.status = .needsYou
      $0.currentAction = StartupScreen.blockedAction(reason, lang: lang)
      $0.lastActivityAt = now
    }
  }

  /// The agent's screen while it starts, is blocked by a first-run dialog, or waits on a dialog the TUI may have
  /// answered.
  static func reduceScreen(_ state: SessionState, _ text: String, _ now: Double, _ lang: Lang) -> SessionState {
    let reading = StartupScreen.readScreen(state.kind, text)
    let claude = state.kind == .agent(.claude)

    if state.phase == .starting || state.phase == .blocked {
      if let reason = StartupScreen.blockedReasonOf(reading) { return blockedBy(state, reason, now, lang) }
      let settled =
        state.phase == .blocked
        ? state.with {
          $0.status = .idle
          $0.currentAction = nil
          $0.lastActivityAt = now
        } : state
      if reading.agentUi { return ready(settled, now) }
      if state.phase == .blocked {
        return settled.with {
          $0.phase = .starting
          $0.phaseSince = now
          $0.blocked = nil
        }
      }
      // Nothing recognisable after a while: it is the user's terminal, so hand it over.
      if !reading.blank && now - state.phaseSince >= startupTimeoutMs {
        return ready(settled, now).with { $0.hooksSilent = claude && !state.hooksSeen }
      }
      return state
    }

    guard state.phase == .ready || state.phase == nil else { return state }
    var next = state
    // A dialog no hook announced: the title went idle mid-turn and the screen shows the dialog.
    if claude && state.titleIdle && reading.askDialog
      && (state.status == .running
        || (state.hooksSilent && (state.status == .idle || state.status == .doneUnread)))
    {
      let ask = Ask(key: "", agent: "", label: confirmLabel(state.toolAction, lang), at: now, kind: .permission)
      return addAsk(state, ask, now, lang)
    }
    // Claude is up and its hooks stayed silent: status follows the title only.
    if claude && state.phase == .ready && !state.hooksSeen && !state.hooksSilent
      && now - state.phaseSince >= startupTimeoutMs
    {
      next.hooksSilent = true
    }
    // Claude: the dialog behind `needs_you` was answered in the TUI; only the input footer coming back proves it.
    if claude && next.status == .needsYou && next.titleIdle && !next.titleAction {
      if reading.idleFooter {
        guard let since = next.footerSince else { return next.with { $0.footerSince = now } }
        if now - since >= needsYouHealMs && now - next.lastEventAt >= needsYouHealMs {
          return settledIdle(next).with { $0.footerSince = nil }
        }
      } else if next.footerSince != nil {
        return next.with { $0.footerSince = nil }
      }
    }
    return next
  }

  // MARK: Titles

  /// A finished-looking Codex turn (idle title, silent) that hooks never closed: back to idle.
  static func healCodex(_ state: SessionState, _ now: Double) -> SessionState {
    guard state.titleIdle else { return state }
    let active = state.status == .running || state.status == .needsYou
    guard active, now - state.lastEventAt >= codexIdleHealMs else { return state }
    return settledIdle(state).with {
      $0.titleRun = false
      $0.titleAction = false
    }
  }

  /// Codex title rules (PRD §6.7): braille spinner = busy, `Action Required` = its own dialog is up, any other title =
  /// idle. Hooks stay authoritative; the title only fills their gaps.
  static func reduceCodexTitle(_ state: SessionState, _ title: String, _ now: Double, _ lang: Lang) -> SessionState {
    if codexActionTitle(title) {
      if state.status == .needsYou && !state.asks.isEmpty && !state.dialogSeen {
        return state.with {
          $0.titleIdle = false
          $0.dialogSeen = true
        }
      }
      if state.status == .needsYou || state.status == .exited {
        return state.titleIdle ? state.with { $0.titleIdle = false } : state
      }
      if state.status == .error { return state }
      return state.with {
        $0.titleIdle = false
        $0.status = .needsYou
        $0.currentAction = confirmLabel(state.toolAction, lang)
        $0.under = underneath(state)
        $0.titleAction = true
        $0.titleRun = false
        $0.lastActivityAt = now
      }
    }

    if busyTitle(title) {
      if let answered = dialogsAnswered(state, now) { return answered }
      // The dialog was answered (in the TUI): the turn goes on.
      if state.titleAction && state.status == .needsYou {
        return state.with {
          $0.titleIdle = false
          $0.status = .running
          $0.currentAction = state.toolAction
          $0.titleAction = false
          $0.lastActivityAt = now
          $0.clearAsks()
        }
      }
      if state.status == .idle && now - state.lastEventAt > titleSettleMs {
        return state.with {
          $0.titleIdle = false
          $0.status = .running
          $0.titleRun = true
          $0.lastActivityAt = now
        }
      }
      return state.titleIdle ? state.with { $0.titleIdle = false } : state
    }

    let idle = state.with { $0.titleIdle = true }
    if idle.titleRun && idle.status == .running {
      return idle.with {
        $0.status = .idle
        $0.currentAction = nil
        $0.toolAction = nil
        $0.titleRun = false
      }
    }
    if idle.titleAction && idle.status == .needsYou { return settledIdle(idle).with { $0.titleAction = false } }
    return healCodex(idle, now)
  }

  /// Every CLI but Claude and Codex (an estimate): a spinner first in the title is a turn running, its going away ends
  /// it. A CLI that reports OSC 7501 is not second-guessed by its title.
  static func reduceOtherTitle(_ state: SessionState, _ title: String, _ now: Double) -> SessionState {
    if state.programStatus { return state }
    if busyTitle(title) {
      if (state.status == .idle || state.status == .doneUnread) && now - state.lastEventAt > titleSettleMs {
        return state.with {
          $0.titleIdle = false
          $0.status = .running
          $0.titleRun = true
          $0.lastActivityAt = now
          $0.lastReply = nil
        }
      }
      return state.titleIdle ? state.with { $0.titleIdle = false } : state
    }
    let idle = state.with { $0.titleIdle = true }
    if idle.titleRun && idle.status == .running {
      return idle.with {
        $0.status = idle.viewing ? .idle : .doneUnread
        $0.currentAction = nil
        $0.toolAction = nil
        $0.titleRun = false
        $0.finishedAt = now
        $0.lastActivityAt = now
      }
    }
    return idle
  }

  /// OSC 7501: the CLI says what it is doing. Hook events stay authoritative for the CLIs that have both.
  static func reduceProgramStatus(_ state: SessionState, _ status: ProgramStatus, _ now: Double, _ lang: Lang)
    -> SessionState
  {
    let marked = state.with { $0.programStatus = true }
    let up = marked.phase == .starting || marked.phase == .blocked ? ready(marked, now) : marked
    if state.hooksSeen && now - state.lastEventAt < titleSettleMs { return up }
    switch status.state {
    case .working:
      if up.status == .running && up.asks.isEmpty { return up }
      return up.with {
        $0.status = .running
        $0.currentAction = status.message ?? up.toolAction
        $0.clearAsks()
        $0.titleRun = false
        $0.lastActivityAt = now
        if up.status != .needsYou { $0.lastReply = nil }
      }
    case .blocked:
      let label =
        status.message
        ?? (status.kind == .question
          ? localized("等你回答", lang)
          : status.kind == .auth ? localized("等你登录", lang) : confirmLabel(up.toolAction, lang))
      if up.status == .needsYou && up.currentAction == label { return up }
      return up.with {
        $0.status = .needsYou
        $0.currentAction = label
        $0.under = up.status == .needsYou ? up.under : underneath(up)
        $0.lastActivityAt = now
      }
    case .done:
      return up.with {
        $0.status = up.viewing ? .idle : .doneUnread
        $0.currentAction = nil
        $0.toolAction = nil
        $0.clearAsks()
        $0.titleRun = false
        $0.finishedAt = now
        $0.lastActivityAt = now
      }
    case .error:
      return up.with {
        $0.status = .error
        $0.currentAction = status.message ?? localized("出错了", lang)
        $0.clearAsks()
        $0.titleRun = false
        $0.lastActivityAt = now
      }
    case .idle, .clear:
      if up.status == .idle || up.status == .doneUnread || up.status == .error { return up }
      return up.with {
        $0.status = .idle
        $0.currentAction = nil
        $0.toolAction = nil
        $0.clearAsks()
        $0.titleRun = false
      }
    }
  }

  // MARK: Reduce

  /// Next state for a signal at time `now` (epoch ms), with its text in `lang`.
  public static func reduce(_ state: SessionState, _ signal: Signal, now: Double, lang: Lang) -> SessionState {
    let next = reduceSignal(state, signal, now, lang)
    if next.status == state.status { return next }
    // Answering a question resumes the same turn; anything else entering `running` starts a new one.
    return next.with {
      $0.statusSince = now
      if next.status == .running && state.status != .needsYou { $0.turnStartedAt = now }
    }
  }

  static func crashLabel(_ code: Int, _ lang: Lang) -> String { localized("进程异常退出，退出码 \(code)", lang) }

  static func reduceSignal(_ state: SessionState, _ signal: Signal, _ now: Double, _ lang: Lang) -> SessionState {
    if signal == .launch { return launched(state, now) }
    if state.ended { return state }
    let agent = state.kind != .shell
    let busyStates: Set<SessionStatus> = [.running, .needsYou, .error]

    switch signal {
    case .event(let event):
      guard agent else { return state }
      // Nothing is running yet; a stale event must not start a session that has not been started.
      if state.phase == .notStarted { return state }
      // After the agent exited only a SessionStart (a new agent in the same shell) means anything.
      if state.phase == .exited {
        guard case .sessionStart = event else { return state }
      }
      let waking = state.phase == .starting || state.phase == .blocked || state.phase == .exited
      var base = state
      if waking {
        base = ready(state, now)
        if state.phase != .starting && state.status != .error {
          base.status = .idle
          base.currentAction = nil
          base.clearAsks()
        }
      }
      // A subagent's call that changed nothing leaves the session untouched.
      guard let reduced = reduceEvent(base, event, now, lang) ?? (waking ? base : nil) else { return state }
      return reduced.with {
        $0.hooksSeen = true
        $0.hooksSilent = false
        $0.footerSince = nil
        // A hook event is authoritative: whatever the title alone had inferred is settled now.
        if state.titleRun || state.titleAction {
          $0.titleRun = false
          $0.titleAction = false
        }
      }

    case .launchFailed:
      guard state.phase != nil else { return state }
      return state.with {
        $0.status = .exited
        $0.currentAction = nil
        $0.toolAction = nil
        $0.phase = .exited
        $0.phaseSince = now
        $0.blocked = nil
        $0.clearAsks()
      }

    case .agentMarker(let marker):
      guard agent, state.phase != nil else { return state }
      var code: Int?
      if case .exit(let c) = marker, c != 0,
        busyStates.contains(state.status) || state.phase == .starting || state.phase == .blocked
      {
        code = c
      }
      return state.with {
        $0.status = code != nil ? .error : .exited
        $0.currentAction = code.map { crashLabel($0, lang) }
        $0.toolAction = nil
        $0.phase = .exited
        $0.phaseSince = now
        $0.blocked = nil
        $0.lastActivityAt = now
        $0.clearAsks()
      }

    case .screen(let text):
      return agent ? reduceScreen(state, text, now, lang) : state

    case .reattached(let exited):
      guard state.phase == .notStarted else { return state }
      if exited {
        return state.with {
          $0.status = .exited
          $0.currentAction = nil
          $0.toolAction = nil
          $0.ended = true
          $0.phase = .exited
          $0.phaseSince = now
          $0.blocked = nil
          $0.clearAsks()
        }
      }
      // Its hooks reported in the run that launched it; a quiet idle agent is not a silent-hooks one.
      return state.with {
        $0.phase = .ready
        $0.phaseSince = now
        $0.hooksSeen = true
      }

    case .opened:
      guard state.phase == .starting || state.phase == .blocked || state.phase == .notStarted else { return state }
      return ready(state, now).with { $0.hooksSeen = true }

    case .hooksSilent:
      guard state.kind == .agent(.claude), state.phase == .ready, !state.hooksSeen, !state.hooksSilent else {
        return state
      }
      return state.with { $0.hooksSilent = true }

    case .ptyExit(let code):
      let crashed = code != 0 && agent && busyStates.contains(state.status)
      return state.with {
        $0.status = crashed ? .error : .exited
        $0.currentAction = crashed ? crashLabel(code, lang) : nil
        $0.toolAction = nil
        $0.lastActivityAt = now
        $0.ended = true
        $0.clearAsks()
        if state.phase != nil {
          $0.phase = .exited
          $0.phaseSince = now
          $0.blocked = nil
        }
      }

    case .title(let title):
      guard agent else { return state }
      // Before the agent is up (or after it left) titles come from the shell around it.
      if state.phase == .notStarted || state.phase == .exited { return state }
      if state.phase == .starting || state.phase == .blocked {
        // Claude's own title (`✳` idle, a spinner frame busy) proves its UI is up.
        if state.kind == .agent(.claude) && state.phase == .starting && (idleTitle(title) || busyTitle(title)) {
          return ready(state, now).with { $0.titleIdle = idleTitle(title) }
        }
        return state
      }
      if state.kind == .agent(.codex) { return reduceCodexTitle(state, title, now, lang) }
      if state.kind != .agent(.claude) { return reduceOtherTitle(state, title, now) }
      let titleIdle = idleTitle(title)
      if busyTitle(title) {
        if let answered = dialogsAnswered(state, now) { return answered }
      } else if titleIdle && !state.asks.isEmpty && !state.dialogSeen {
        return state.with {
          $0.titleIdle = titleIdle
          $0.dialogSeen = true
        }
      }
      // Lowest-priority signal for "working": only when hooks have been quiet and we think we are idle.
      if busyTitle(title) && state.status == .idle && now - state.lastEventAt > titleSettleMs {
        return state.with {
          $0.titleIdle = false
          $0.status = .running
          $0.lastActivityAt = now
        }
      }
      return titleIdle == state.titleIdle ? state : state.with { $0.titleIdle = titleIdle }

    case .programStatus(let status):
      guard agent, !state.ended, state.phase != .notStarted, state.phase != .exited else { return state }
      return reduceProgramStatus(state, status, now, lang)

    case .viewed:
      // A reply the user now sees is read, also one waiting underneath a background agent's ask.
      return state.with {
        if state.status == .doneUnread {
          $0.status = .idle
        } else if state.under?.status == .doneUnread {
          $0.under = Underneath(status: .idle)
        }
        $0.viewing = true
      }

    case .unviewed:
      return state.with { $0.viewing = false }

    case .tick:
      if state.kind == .agent(.codex) {
        let healed = healCodex(state, now)
        if healed != state { return healed }
      }
      // Only Claude's `✳` title is known to mean idle. A workflow behind the ended turn keeps it running.
      if state.kind == .agent(.claude) && state.status == .running && state.background == nil && state.titleIdle
        && now - state.lastEventAt >= claudeIdleHealMs
      {
        return state.with {
          $0.status = .idle
          $0.currentAction = nil
          $0.toolAction = nil
          $0.clearAsks()
        }
      }
      return state

    case .launch:
      return launched(state, now)
    }
  }

  /// A tick can heal the session: a running turn (Claude's idle-title heal), a Codex wait (Esc on its own dialog).
  public static func healsOnTick(_ state: SessionState) -> Bool {
    state.status == .running || (state.kind == .agent(.codex) && state.status == .needsYou)
  }

  /// Whether the session needs the 1 s tick: a tick can heal it, or its screen can change its state.
  public static func ticksFast(_ state: SessionState) -> Bool { healsOnTick(state) || watchesScreen(state) }

  /// Whether the session's terminal screen can change its state right now.
  public static func watchesScreen(_ state: SessionState) -> Bool {
    if state.phase == .starting || state.phase == .blocked { return true }
    guard state.kind == .agent(.claude) else { return false }
    if state.phase == .ready && !state.hooksSeen && !state.hooksSilent { return true }
    guard state.titleIdle else { return false }
    if state.status == .needsYou || state.status == .running { return true }
    return state.hooksSilent && (state.status == .idle || state.status == .doneUnread)
  }
}
