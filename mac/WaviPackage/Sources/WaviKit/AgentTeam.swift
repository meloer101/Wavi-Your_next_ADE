// Claude Code agent teams in a terminal session (PRD F21 · agent teams, §6.20, Figma 83″B): who is in the lead's team,
// when each of them worked, and who sent whom what. Port of src/shared/agent-team.ts (the rules) and
// src/main/hooks/teams.ts (Claude's payloads → TeamHooks, and the per-session watcher). Nothing is read from disk: the
// hooks carry it all (measured on 2.1.325). Only Claude has agent teams; GUI sessions (claude -p) never spawn
// teammates. Vectors/agent-team.json holds the outputs of teamHooksOf, reduceTeam and TeamWatcher.

public enum TeamMemberState: String, Hashable, Sendable {
  case working, idle, asking

  /// A member's state drawn as a session's (status is never colour only: each glyph has its own shape).
  public var glyph: SessionStatus {
    switch self {
    case .working: .running
    case .asking: .needsYou
    case .idle: .idle
    }
  }
}

/// A stretch of one member's lane: working, or waiting on the user's answer. Open (`to` nil) while it lasts.
public struct TeamSpan: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable { case working, asking }
  public var from: Double
  public var to: Double?
  public var kind: Kind

  public init(from: Double, to: Double? = nil, kind: Kind) {
    self.from = from
    self.to = to
    self.kind = kind
  }
}

public struct TeamMember: Hashable, Sendable {
  /// The teammate's name (`coder`), or `AgentTeam.lead`.
  public var name: String
  /// Claude's `agent_id`; '' for the lead.
  public var agentId: String
  /// Display name of its model (`Sonnet 5.5`); the lead's is the session's own, absent here.
  public var model: String?
  public var state: TeamMemberState
  /// What it is doing now (current-action wording); nil while idle.
  public var action: String?
  public var spans: [TeamSpan]

  public init(
    name: String, agentId: String, model: String? = nil, state: TeamMemberState, action: String? = nil,
    spans: [TeamSpan]
  ) {
    self.name = name
    self.agentId = agentId
    self.model = model
    self.state = state
    self.action = action
    self.spans = spans
  }
}

public struct TeamMessage: Hashable, Sendable {
  /// A member's name or `AgentTeam.lead`.
  public var from: String
  public var to: String
  public var text: String
  public var at: Double

  public init(from: String, to: String, text: String, at: Double) {
    self.from = from
    self.to = to
    self.text = text
    self.at = at
  }
}

public struct TeamState: Hashable, Sendable {
  /// When the first teammate joined.
  public var startedAt: Double
  /// The lead first, then teammates in the order they joined.
  public var members: [TeamMember]
  public var messages: [TeamMessage]

  public init(startedAt: Double, members: [TeamMember], messages: [TeamMessage]) {
    self.startedAt = startedAt
    self.members = members
    self.messages = messages
  }
}

/// What one hook says about the team.
public enum TeamHook: Hashable, Sendable {
  /// A new, cleared or resumed conversation, or the agent quit: the team is gone.
  case reset
  /// `Agent` PostToolUse with `status: teammate_spawned`.
  case spawned(name: String, agentId: String, model: String?)
  /// SubagentStart: a teammate took up a message.
  case start(agentId: String)
  /// SubagentStop / TeammateIdle: its turn ended.
  case idle(agentId: String)
  /// PermissionRequest from a teammate: answered in the lead's TUI.
  case asking(agentId: String)
  /// A tool call of a teammate's, or of the lead's when `agentId` is ''.
  case action(agentId: String, action: String)
  /// The lead's turn started (UserPromptSubmit) or ended (Stop).
  case lead(working: Bool)
  /// SendMessage: `fromAgentId` '' is the lead.
  case message(fromAgentId: String, to: String, text: String)
}

/// Per state, how many teammates are in it (the strip's header, Figma 83′C); the lead is not counted.
public struct TeamCounts: Hashable, Sendable {
  public var working = 0
  public var asking = 0
  public var idle = 0
}

public enum AgentTeam {
  /// The lead's own lane: the session's main thread.
  public static let lead = "lead"
  /// What a teammate calls the lead in SendMessage.
  static let leadAliases: Set<[UInt16]> = ["lead".jsKey, "team-lead".jsKey]
  /// How far back lanes and messages are kept: the strip's time axis spans at most this (Figma 83″B).
  public static let windowMs: Double = 30 * 60_000
  /// Messages kept, newest last.
  public static let maxMessages = 50
  /// A message's text is cut to this many characters (UTF-16 units).
  public static let messageChars = 200

  static func sameName(_ a: String, _ b: String) -> Bool {
    a.jsEquals(b) || (leadAliases.contains(a.jsKey) && leadAliases.contains(b.jsKey))
  }

  static func closeOpen(_ spans: [TeamSpan], at: Double) -> [TeamSpan] {
    guard var last = spans.last, last.to == nil else { return spans }
    last.to = Swift.max(last.from, at)
    return spans.dropLast() + [last]
  }

  /// Moves a member to `state`, closing the lane's open stretch and opening the new one's; nil when nothing changes
  /// (the TS returns the same object).
  static func moveTo(_ member: TeamMember, _ state: TeamMemberState, at: Double, action: String? = nil) -> TeamMember? {
    if member.state == state {
      guard let action, member.action?.jsEquals(action) != true else { return nil }
      var next = member
      next.action = action
      return next
    }
    var spans = closeOpen(member.spans, at: at)
    if state != .idle { spans.append(TeamSpan(from: at, kind: state == .working ? .working : .asking)) }
    var next = member
    next.state = state
    next.spans = spans
    if state == .idle {
      next.action = nil
    } else if let action {
      next.action = action
    }
    return next
  }

  /// Drops what fell out of the window; an open stretch always stays.
  static func prune(_ team: TeamState, at: Double) -> TeamState {
    let since = at - windowMs
    var next = team
    next.members = team.members.map { m in
      var kept = m
      kept.spans = m.spans.filter { $0.to == nil || $0.to! >= since }
      return kept
    }
    let kept = team.messages.filter { $0.at >= since }
    next.messages = kept.count > maxMessages ? Array(kept.suffix(maxMessages)) : kept
    return next
  }

  /// The team after one hook (the same value when nothing changed). No team (nil) until a teammate is spawned; hooks
  /// about agents that are not teammates (plain subagents) change nothing.
  public static func reduce(_ team: TeamState?, _ hook: TeamHook, at: Double) -> TeamState? {
    step(team, hook, at: at).team
  }

  /// `reduce`, and whether the TS would return another object (`changed`): what its watcher compares by identity.
  static func step(_ team: TeamState?, _ hook: TeamHook, at: Double) -> (team: TeamState?, changed: Bool) {
    if case .reset = hook { return (nil, team != nil) }
    if case .spawned(let name, let agentId, let model) = hook {
      // The spawn is the lead's own Agent call: it is mid-turn when its team forms.
      let first = TeamMember(name: lead, agentId: "", state: .idle, spans: [])
      var base =
        team ?? TeamState(startedAt: at, members: [moveTo(first, .working, at: at) ?? first], messages: [])
      if base.members.contains(where: { $0.agentId.jsEquals(agentId) }) { return (team, false) }
      base.members.append(TeamMember(name: name, agentId: agentId, model: model, state: .idle, spans: []))
      return (base, true)
    }
    guard let team else { return (nil, false) }
    func update(_ agentId: String, _ change: (TeamMember) -> TeamMember?) -> (TeamState?, Bool) {
      var changed = false
      var next = team
      next.members = team.members.map { m in
        guard m.agentId.jsEquals(agentId), let moved = change(m) else { return m }
        changed = true
        return moved
      }
      return changed ? (prune(next, at: at), true) : (team, false)
    }
    switch hook {
    case .reset, .spawned:
      return (team, false)
    case .start(let agentId):
      return update(agentId) { moveTo($0, .working, at: at) }
    case .idle(let agentId):
      return update(agentId) { moveTo($0, .idle, at: at) }
    case .asking(let agentId):
      return update(agentId) { moveTo($0, .asking, at: at) }
    case .action(let agentId, let action):
      // A tool call after an answered ask means the member is back at work.
      return update(agentId) { moveTo($0, .working, at: at, action: action) }
    case .lead(let working):
      return update("") { moveTo($0, working ? .working : .idle, at: at) }
    case .message(let fromAgentId, let to, let text):
      let from =
        fromAgentId.isEmpty ? lead : team.members.first(where: { $0.agentId.jsEquals(fromAgentId) })?.name
      guard let from, let to = team.members.first(where: { sameName($0.name, to) })?.name else { return (team, false) }
      var next = team
      next.messages.append(TeamMessage(from: from, to: to, text: text.jsTruncated(messageChars), at: at))
      return (prune(next, at: at), true)
    }
  }

  /// Whether an `agent_id` is one of the team's teammates (their hooks are not a plain subagent's).
  public static func isTeammate(_ team: TeamState?, _ agentId: String) -> Bool {
    !agentId.isEmpty && team?.members.contains(where: { $0.agentId.jsEquals(agentId) }) == true
  }

  /// A member's second line (Figma 83″B / 82′F): what it waits on you for, what it is doing, or 空闲.
  public static func memberLine(_ member: TeamMember, lang: Lang) -> String {
    switch member.state {
    case .asking:
      guard let action = member.action, !action.isEmpty else { return localized("等你确认", lang) }
      return localized("等你确认：\(action)", lang)
    case .working: return member.action ?? localized("在干活", lang)
    case .idle: return localized("空闲", lang)
    }
  }

  public static func counts(_ team: TeamState) -> TeamCounts {
    var counts = TeamCounts()
    for m in team.members where !m.agentId.isEmpty {
      switch m.state {
      case .working: counts.working += 1
      case .asking: counts.asking += 1
      case .idle: counts.idle += 1
      }
    }
    return counts
  }

  /// teams.ts `str`: a string that is not blank.
  private static func str(_ value: JSONValue?) -> String? {
    guard let s = value?.string, !s.jsTrimmed.isEmpty else { return nil }
    return s
  }

  /// What one of the lead's hooks says about its team; [] when nothing (teams.ts `teamHooksOf`). `lang` words the
  /// current action.
  public static func hooks(event: String, payload: [String: JSONValue], lang: Lang) -> [TeamHook] {
    let agentId = Subagents.subagentId(of: .object(payload)) ?? ""
    let tool = str(payload["tool_name"])
    let input = payload["tool_input"]?.object ?? [:]
    switch event {
    case "SessionStart", "SessionEnd":
      return [.reset]
    case "UserPromptSubmit":
      return agentId.isEmpty ? [.lead(working: true)] : []
    case "Stop":
      return [.lead(working: false)]
    case "SubagentStart":
      return agentId.isEmpty ? [] : [.start(agentId: agentId)]
    case "SubagentStop":
      return agentId.isEmpty ? [] : [.idle(agentId: agentId)]
    // The idle notice goes to the lead, which runs a turn on it (ended by its Stop) with no UserPromptSubmit.
    case "TeammateIdle":
      return agentId.isEmpty ? [] : [.idle(agentId: agentId), .lead(working: true)]
    case "PermissionRequest":
      return agentId.isEmpty ? [] : [.asking(agentId: agentId)]
    case "PreToolUse":
      guard let tool else { return [] }
      if tool == "SendMessage" {
        // A protocol message (shutdown_request, …) is an object: its summary says what it is.
        guard let to = str(input["to"]) ?? str(input["recipient"]),
          let text = str(input["message"]) ?? str(input["summary"])
        else { return [] }
        return [.message(fromAgentId: agentId, to: to, text: text)]
      }
      return [.action(agentId: agentId, action: CurrentAction.line(tool: tool, input: input, lang: lang))]
    case "PostToolUse":
      if tool == "Agent", let response = payload["tool_response"]?.object,
        response["status"] == .string("teammate_spawned")
      {
        guard let name = str(response["name"]) ?? str(input["name"]),
          let id = str(response["agent_id"]) ?? str(response["agentId"])
        else { return [] }
        let model = Subagents.claudeModelLabel(response["resolvedModel"].nullishOr(response["model"])?.string)
        return [.spawned(name: name, agentId: id, model: model)]
      }
      // A teammate's call finishing after its ask was answered: back at work.
      guard !agentId.isEmpty, let tool else { return [] }
      return [.action(agentId: agentId, action: CurrentAction.line(tool: tool, input: input, lang: lang))]
    default:
      return []
    }
  }
}

/// Follows Claude's hooks per session and reports its team (nil once it is gone) through `emit`, only when it changed
/// (teams.ts `TeamWatcher`). The caller supplies each hook's time and the language of the action lines.
public final class TeamWatcher {
  /// Starts of agents not (yet) known as teammates kept per session: plain subagents' too, so a few only.
  static let earlyStarts = 16

  private var teams: [String: TeamState] = [:]
  /// A teammate's first SubagentStart can come just before the `teammate_spawned` PostToolUse that names it (1 ms
  /// apart, 2.1.325): held here by agent id, oldest first, and applied once the spawn arrives.
  private var early: [String: [(agentId: String, at: Double)]] = [:]
  private let emit: (String, HookAgent, TeamState?) -> Void

  public init(emit: @escaping (String, HookAgent, TeamState?) -> Void) { self.emit = emit }

  /// One hook call for an attached session; `at` is when it fired.
  public func observe(_ sessionId: String, agent: HookAgent, event: String, payload: JSONValue, at: Double, lang: Lang)
  {
    guard agent == .claude, let payload = payload.object else { return }
    // A workflow's agents are the run's (WorkflowWatcher), never teammates.
    if payload["agent_type"] == .string("workflow-subagent") { return }
    let before = teams[sessionId]
    // Every hook of every Claude session comes here: without a team, only a spawn or an early start matters.
    if before == nil && event != "PostToolUse" && event != "SubagentStart" && event != "SubagentStop" { return }
    var team = before
    var changed = false
    func apply(_ hook: TeamHook, _ at: Double) {
      let step = AgentTeam.step(team, hook, at: at)
      team = step.team
      changed = changed || step.changed
    }
    for hook in AgentTeam.hooks(event: event, payload: payload, lang: lang) {
      switch hook {
      case .reset: early[sessionId] = nil
      case .start(let agentId) where !AgentTeam.isTeammate(team, agentId):
        holdStart(sessionId, agentId, at)
        continue
      case .idle(let agentId): early[sessionId]?.removeAll { $0.agentId.jsEquals(agentId) }
      default: break
      }
      apply(hook, at)
      if case .spawned(_, let agentId, _) = hook,
        let index = early[sessionId]?.firstIndex(where: { $0.agentId.jsEquals(agentId) })
      {
        apply(.start(agentId: agentId), early[sessionId]!.remove(at: index).at)
      }
    }
    if !changed { return }
    teams[sessionId] = team
    emit(sessionId, agent, team)
  }

  /// Whether the session's team has this agent as a teammate (SubagentWatcher leaves it out).
  public func isTeammate(_ sessionId: String, _ agentId: String) -> Bool {
    AgentTeam.isTeammate(teams[sessionId], agentId)
  }

  /// The session's terminal ended or was re-spawned: stop following it.
  public func forget(_ sessionId: String) {
    teams[sessionId] = nil
    early[sessionId] = nil
  }

  private func holdStart(_ sessionId: String, _ agentId: String, _ at: Double) {
    var held = early[sessionId] ?? []
    held.removeAll { $0.agentId.jsEquals(agentId) }
    held.append((agentId, at))
    if held.count > Self.earlyStarts { held.removeFirst(held.count - Self.earlyStarts) }
    early[sessionId] = held
  }
}
