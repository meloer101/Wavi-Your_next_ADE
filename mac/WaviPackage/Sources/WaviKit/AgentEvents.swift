// Normalized agent signals (PRD §3, F2, F3). Port of src/shared/agent-events.ts and the types it takes from
// todo-progress.ts and permission-scope.ts; Tests/WaviKitTests/Vectors/agent-events.json holds cronLabel's outputs.
// HookNormalize turns raw hook payloads into these; the UI never sees raw hook JSON.

/// The CLIs whose hooks Wavi injects per launch (PRD §6.6, §6.7). OpenCode has no hooks: it reports through the
/// adapter path only.
public enum HookAgent: String, CaseIterable, Hashable, Sendable {
  case claude, codex, gemini, qwen, opencode, pi
}

public enum NotificationKind: String, Hashable, Sendable {
  case permission, question, idle, other
}

public enum AgentEvent: Hashable, Sendable {
  /// `agentSessionId` is the agent's conversation id (Claude / Codex `session_id`), for `--resume`.
  case sessionStart(agentSessionId: String?)
  case promptSubmit(prompt: String)
  /// PreToolUse. `agentId` is set when a subagent made the call; nil on the main thread.
  case toolStart(tool: String, input: [String: JSONValue], agentId: String?)
  /// PostToolUse / PostToolUseFailure.
  case toolEnd(tool: String, input: [String: JSONValue], ok: Bool, agentId: String?)
  /// PermissionRequest: the agent's own dialog for this call is up.
  case permissionRequest(tool: String, input: [String: JSONValue], agentId: String?)
  /// SubagentStop: nothing of that subagent can still wait on the user.
  case subagentStop(agentId: String)
  case notification(kind: NotificationKind)
  /// `message`: the turn's last reply, possibly cut; `workflows`: Claude workflow runs still going behind the turn.
  case stop(message: String?, workflows: Int?)
  /// The turn ended on an API error (Claude StopFailure); `reason` is Claude's error kind.
  case stopFailure(message: String?, reason: String?)
  case sessionEnd(reason: String?)
  case agentTitle(title: String)
  /// Nil after /clear.
  case context(ContextUsage?)
  case todos([TodoItem])
  /// turn-checks.ts `TurnChecks`, carried as JSON until that module is ported.
  case checks(JSONValue)
  case agentExit
  case billing(plan: Bool)
  case subagents([SubagentInfo])
  case crons([SessionCron])
  case workflows([WorkflowRun])
  /// agent-team.ts `TeamState`, carried as JSON until that module is ported; nil once the team is gone.
  case team(JSONValue?)
  case agentSettings(model: String?, effort: String?, permission: String?)
}

/// One of Claude's own session timers: its 5-field cron, whether it repeats, and the prompt it sends.
public struct SessionCron: Hashable, Sendable {
  public var schedule: String
  public var recurring: Bool
  public var prompt: String

  public init(schedule: String, recurring: Bool, prompt: String) {
    self.schedule = schedule
    self.recurring = recurring
    self.prompt = prompt
  }
}

/// A subagent the agent started inside its session: never a Wavi session (PRD F21 v1.109).
public struct SubagentInfo: Hashable, Sendable {
  public var id: String
  public var title: String
  public var model: String?

  public init(id: String, title: String, model: String? = nil) {
    self.id = id
    self.title = title
    self.model = model
  }
}

public enum TodoStatus: String, Hashable, Sendable {
  case pending
  case inProgress = "in_progress"
  case completed
}

public struct TodoItem: Hashable, Sendable {
  public var id: String
  public var text: String
  /// The present-tense form the TUI shows while the item runs.
  public var activeText: String?
  public var status: TodoStatus

  public init(id: String, text: String, activeText: String? = nil, status: TodoStatus) {
    self.id = id
    self.text = text
    self.activeText = activeText
    self.status = status
  }
}

public enum PermissionDecision: String, Hashable, Sendable {
  case allowOnce = "allow-once"
  case allowAlways = "allow-always"
  case deny
}

public struct QuestionOption: Hashable, Sendable {
  public var label: String
  public var description: String?

  public init(label: String, description: String? = nil) {
    self.label = label
    self.description = description
  }
}

/// One AskUserQuestion question, as the agent presents it (options in display order).
public struct AgentQuestion: Hashable, Sendable {
  public var header: String?
  public var question: String
  public var multiSelect: Bool
  public var options: [QuestionOption]

  public init(header: String? = nil, question: String, multiSelect: Bool, options: [QuestionOption]) {
    self.header = header
    self.question = question
    self.multiSelect = multiSelect
    self.options = options
  }
}

/// permission-scope.ts: a rule "总是允许" would add.
public struct PermissionRule: Hashable, Sendable {
  public var tool: String
  public var content: String?
}

/// permission-scope.ts: what "总是允许" would allow, and where the rule is kept.
public struct AllowAlwaysScope: Hashable, Sendable {
  public enum Scope: String, Hashable, Sendable { case session, project }
  public var scope: Scope
  public var rules: [PermissionRule]
  public var directories: [String]
}

/// Something the agent is blocked on that the UI can answer (prompt bar, sidebar).
public enum PendingPrompt: Hashable, Sendable {
  case permission(
    id: String, sessionId: String, tool: String, input: [String: JSONValue], summary: String, canAllowAlways: Bool,
    allowAlways: AllowAlwaysScope?, createdAt: Double)
  case question(id: String, sessionId: String, questions: [AgentQuestion], createdAt: Double)
}

public struct PromptResolution: Hashable, Sendable {
  /// gui = answered in our UI; terminal = answered in the TUI; timeout = fell back to the TUI prompt.
  public enum By: String, Hashable, Sendable {
    case gui, terminal, timeout
    case sessionEnded = "session-ended"
  }
  public var id: String
  public var sessionId: String
  public var by: By
}

public enum AgentEvents {
  /// A cron as Figma 67I′ reads it: every N minutes → `每 10 分钟`, every N hours → `每 2 小时`, `0 17 * * *` →
  /// `每天 17:00`; anything else as written.
  public static func cronLabel(_ cron: String, lang: Lang) -> String {
    let fields = JSText.trim(ArraySlice(cron.utf16)).split(whereSeparator: JSText.isWhitespace).map {
      JSText.string($0)
    }
    guard fields.count == 5 else { return cron }
    let (min, hour, dom, mon, dow) = (fields[0], fields[1], fields[2], fields[3], fields[4])
    let rest = dom == "*" && mon == "*" && dow == "*"
    func digits(_ s: String) -> Bool { !s.isEmpty && s.utf16.allSatisfy(JSCheck.isDigit) }
    /// `Number(...)` of the digits after `prefix`, as JavaScript prints it.
    func every(_ s: String, _ prefix: String) -> String? {
      guard s.jsStarts(with: prefix) else { return nil }
      let tail = s.jsDropFirst(prefix.utf16.count)
      return digits(tail) ? JSNumber.string(Double(tail)!) : nil
    }
    func pad2(_ s: String) -> String { s.utf16.count < 2 ? String(repeating: "0", count: 2 - s.utf16.count) + s : s }
    if rest && hour == "*", let n = every(min, "*/") { return localized("每 \(n) 分钟", lang) }
    if rest && hour == "*" && min == "*" { return localized("每分钟", lang) }
    if rest && digits(min), let n = every(hour, "*/") { return localized("每 \(n) 小时", lang) }
    if rest && digits(min) && hour == "*" { return localized("每小时", lang) }
    if rest && digits(min) && digits(hour) {
      let time = "\(pad2(hour)):\(pad2(min))"
      return localized("每天 \(time)", lang)
    }
    return cron
  }
}
