// A Claude workflow run (ultracode, PRD F25, Figma 74). Port of src/shared/workflow-run.ts (the stream-json rows and
// scriptMeta are in WorkflowProgress.swift) and of the pure parts of src/main/hooks/workflows.ts (launchedRun, the
// journal line it keeps). Three sources describe the same run: stream-json `workflow_progress` rows (GUI sessions),
// `workflows/<runId>.json`, the snapshot Claude writes when the run ends, and `subagents/workflows/<runId>/journal.jsonl`
// (terminal sessions while the run goes). WaviCore's WorkflowWatcher reads the files after hooks.
// Vectors/session-state-machine.json and Vectors/workflows.json hold the outputs.

public enum WorkflowStatus: String, Hashable, Sendable {
  case running, paused, completed, failed, stopped
}

public enum WorkflowAgentState: String, Hashable, Sendable {
  case queued, running, done, error, stopped
}

public struct WorkflowAgent: Hashable, Sendable {
  /// Claude's `agent_id`; nil while queued.
  public var id: String?
  public var label: String
  /// Index into the run's `phases`.
  public var phase: Int
  public var state: WorkflowAgentState
  public var model: String?
  public var startedAt: Double?
  public var ms: Double?
  public var error: String?

  public init(
    id: String? = nil, label: String, phase: Int, state: WorkflowAgentState, model: String? = nil,
    startedAt: Double? = nil, ms: Double? = nil, error: String? = nil
  ) {
    self.id = id
    self.label = label
    self.phase = phase
    self.state = state
    self.model = model
    self.startedAt = startedAt
    self.ms = ms
    self.error = error
  }
}

public struct WorkflowPhase: Hashable, Sendable {
  public var title: String
  public var detail: String?

  public init(title: String, detail: String? = nil) {
    self.title = title
    self.detail = detail
  }
}

public struct WorkflowRun: Hashable, Sendable {
  /// The run id (`wf_…`), else the Workflow call's tool_use id until the run id is known.
  public var key: String
  public var runId: String?
  public var toolUseId: String?
  public var taskId: String?
  public var name: String
  public var status: WorkflowStatus
  public var phases: [WorkflowPhase]
  public var agents: [WorkflowAgent]
  public var tokens: Double?
  public var startedAt: Double?
  public var ms: Double?
  public var error: String?

  public init(
    key: String, runId: String? = nil, toolUseId: String? = nil, taskId: String? = nil, name: String,
    status: WorkflowStatus, phases: [WorkflowPhase], agents: [WorkflowAgent], tokens: Double? = nil,
    startedAt: Double? = nil, ms: Double? = nil, error: String? = nil
  ) {
    self.key = key
    self.runId = runId
    self.toolUseId = toolUseId
    self.taskId = taskId
    self.name = name
    self.status = status
    self.phases = phases
    self.agents = agents
    self.tokens = tokens
    self.startedAt = startedAt
    self.ms = ms
    self.error = error
  }

  /// A run is still going (the card has a 停止, the session stays 运行中).
  public var isLive: Bool { status == .running || status == .paused }
}

public struct WorkflowPhaseView: Hashable, Sendable {
  public enum State: String, Hashable, Sendable { case pending, running, done, error, stopped, paused }
  public var title: String
  /// Agents done, of all known in this phase (Claude's /workflows counts the same way: an error is not done).
  public var done: Int
  public var total: Int
  public var state: State
  /// First start to last end of its agents (phases can overlap and the script runs between them).
  public var ms: Double?
}

public struct WorkflowCounts: Hashable, Sendable {
  public var running = 0
  public var queued = 0
  public var done = 0
  public var failed = 0
}

/// How a run ended, as the card draws it: a completed run with an agent that errored reads 有失败 (Figma 74C).
public enum WorkflowOutcome: String, Hashable, Sendable {
  case running, paused, completed, failed, stopped
  case partlyFailed = "partly-failed"
}

/// The Workflow call's result (workflows.ts `launchedRun`).
public struct LaunchedWorkflow: Hashable, Sendable {
  public var runId: String
  public var name: String?
  public var toolUseId: String?
  public var phases: [WorkflowPhase]
}

public enum Workflows {
  /// Each phase as the card and the sidebar draw it. `now` gives a running phase's elapsed time.
  public static func phaseViews(_ run: WorkflowRun, now: Double) -> [WorkflowPhaseView] {
    run.phases.enumerated().map { index, phase in
      let agents = run.agents.filter { $0.phase == index }
      let done = agents.filter { $0.state == .done }.count
      let live = agents.contains { $0.state == .running || $0.state == .queued }
      let state: WorkflowPhaseView.State =
        if agents.isEmpty {
          .pending
        } else if live {
          run.status == .paused ? .paused : run.status == .stopped ? .stopped : .running
        } else if agents.contains(where: { $0.state == .error }) {
          .error
        } else if agents.contains(where: { $0.state == .stopped }) {
          .stopped
        } else {
          .done
        }
      let starts = agents.compactMap(\.startedAt)
      let ends = agents.compactMap { a -> Double? in
        guard let started = a.startedAt else { return nil }
        if let ms = a.ms { return started + ms }
        return live && run.status == .running ? now : started
      }
      let ms = starts.isEmpty ? nil : Swift.max(0, ends.max()! - starts.min()!)
      return WorkflowPhaseView(title: phase.title, done: done, total: agents.count, state: state, ms: ms)
    }
  }

  /// The phase a run is in: the first one with agents still going, else the last with any.
  public static func currentPhase(_ views: [WorkflowPhaseView]) -> WorkflowPhaseView? {
    views.first { $0.state == .running || $0.state == .paused } ?? views.last { $0.total > 0 }
  }

  /// 「workflow · 改写 2 / 6」: the session row's second line while a run goes on behind an ended turn.
  public static func workflowLine(_ run: WorkflowRun) -> String {
    guard let phase = currentPhase(phaseViews(run, now: 0)) else { return "workflow" }
    return "workflow · \(phase.title) \(phase.done) / \(phase.total)"
  }

  public static func counts(_ run: WorkflowRun) -> WorkflowCounts {
    var counts = WorkflowCounts()
    for a in run.agents {
      switch a.state {
      case .running: counts.running += 1
      case .queued: counts.queued += 1
      case .done: counts.done += 1
      case .error: counts.failed += 1
      case .stopped: break
      }
    }
    return counts
  }

  public static func outcome(_ run: WorkflowRun) -> WorkflowOutcome {
    switch run.status {
    case .completed: run.agents.contains { $0.state == .error } ? .partlyFailed : .completed
    case .running: .running
    case .paused: .paused
    case .failed: .failed
    case .stopped: .stopped
    }
  }

  /// 412k / 1.21M: a token count as the card shows it.
  public static func tokenLabel(_ tokens: Double) -> String {
    if tokens >= 1_000_000 {
      var fixed = toFixed2(tokens / 1_000_000)
      // `.replace(/\.?0+$/, '')`: toFixed(2) always has two decimals.
      while fixed.hasSuffix("0") { fixed.removeLast() }
      if fixed.hasSuffix(".") { fixed.removeLast() }
      return fixed + "M"
    }
    if tokens >= 1_000 { return JSNumber.string((tokens / 1_000).rounded(.toNearestOrAwayFromZero)) + "k" }
    return JSNumber.string(tokens)
  }

  /// `Number.prototype.toFixed(2)` of a non-negative finite number below 1e21: the exact binary value rounded half up.
  static func toFixed2(_ x: Double) -> String {
    // Enough decimals to print a double's exact value from 1 up: the digits past the second decide the rounding.
    let exact = String(format: "%.80f", x)
    let dot = exact.firstIndex(of: ".")!
    let whole = exact[..<dot]
    let fraction = Array(exact[exact.index(after: dot)...])
    var digits = Array(whole + fraction.prefix(2)).map { Int($0.asciiValue! - 48) }
    if fraction[2] >= "5" {
      var i = digits.count - 1
      while i >= 0 {
        if digits[i] == 9 {
          digits[i] = 0
          i -= 1
        } else {
          digits[i] += 1
          break
        }
      }
      if i < 0 { digits.insert(1, at: 0) }
    }
    let text = digits.map(String.init).joined()
    return "\(text.dropLast(2)).\(text.suffix(2))"
  }

  /// Claude's run id: `wf_` + letters, digits and dashes (2.1.322 `/^wf_[a-z0-9-]{6,}$/`; here at most 64).
  /// Anything else never becomes a path.
  public static func isRunId(_ id: String) -> Bool {
    id.jsStarts(with: "wf_")
      && JSCheck.matches(id.jsDropFirst(3), all: { JSCheck.isLowerOrDigit($0) || $0 == 0x2D }, min: 6, max: 64)
  }

  /// Claude's background task id (`w6k3u3ud4` on 2.1.322): checked before it goes into a control request.
  public static func isGuiTaskId(_ id: String) -> Bool {
    JSCheck.matches(id, all: JSCheck.alnum(or: "_-"), min: 1, max: 64)
  }

  /// `workflows/<runId>.json`, written when a run ends; nil when it is not one.
  public static func runFromSnapshot(_ raw: OrderedJSON?) -> WorkflowRun? {
    guard let raw = raw?.object, let runId = str(raw["runId"]), isRunId(runId) else { return nil }
    let (phases, agents) = workflowRows(raw["workflowProgress"]?.array ?? [], declared: declaredPhases(raw["phases"]))
    let status = workflowStatus(raw["status"])
    let error = status == .failed ? str(raw["error"]) ?? str(raw["summary"]) : nil
    return WorkflowRun(
      key: runId, runId: runId, name: (str(raw["workflowName"]) ?? runId).jsTruncated(labelChars), status: status,
      phases: phases, agents: agents, tokens: num(raw["totalTokens"]), startedAt: num(raw["startTime"]),
      ms: num(raw["durationMs"]), error: error?.jsTruncated(errorChars))
  }

  /// `journal.jsonl` while a run goes (terminal sessions): `started {key, agentId, label, phase}`, then `result` or
  /// `failed` per key. A queued agent has no line yet, so only the started ones are known. A key started again (a
  /// retry) is one agent, in its first place.
  public static func runFromJournal(
    _ text: String, runId: String, name: String? = nil, phases declared: [WorkflowPhase] = []
  )
    -> WorkflowRun
  {
    var phases = declared
    var order: [[UInt16]] = []
    var byKey: [[UInt16]: WorkflowAgent] = [:]
    for line in text.jsSplit("\n") where !line.jsTrimmed.isEmpty {
      // The line being written does not parse.
      guard let entry = OrderedJSON.parse(line)?.object, let key = str(entry["key"])?.jsKey else { continue }
      if entry["type"] == .string("started") {
        let known = byKey[key]
        if known == nil && byKey.count >= maxAgents { continue }
        let label = str(entry["label"]) ?? known?.label ?? "agent \(byKey.count + 1)"
        if known == nil { order.append(key) }
        byKey[key] = WorkflowAgent(
          id: str(entry["agentId"]), label: label.jsTruncated(labelChars),
          phase: phaseIndex(&phases, str(entry["phase"])),
          state: .running)
      } else if entry["type"] == .string("result") || entry["type"] == .string("failed") {
        byKey[key]?.state = entry["type"] == .string("result") ? .done : .error
      }
    }
    return WorkflowRun(
      key: runId, runId: runId, name: name ?? runId, status: .running, phases: phases, agents: order.map { byKey[$0]! })
  }

  /// A journal line with only what `runFromJournal` reads (a result's payload can be megabytes); nil when it is not an
  /// entry (workflows.ts `compactLine`).
  public static func compactJournalLine(_ line: String) -> String? {
    guard let entry = OrderedJSON.parse(line)?.object, entry["type"]?.string != nil else { return nil }
    let kept = ["type", "key", "agentId", "label", "phase"].compactMap { field in entry[field].map { (field, $0) } }
    return OrderedJSON.object(JSONObject(kept)).stringify()
  }

  /// The Workflow call's result (2.1.322 `toolUseResult`): `{ status: 'async_launched', runId, taskId, workflowName, … }`.
  public static func launchedRun(_ payload: JSONValue) -> LaunchedWorkflow? {
    guard payload["tool_name"]?.string == "Workflow", let response = payload["tool_response"]?.object,
      let runId = response["runId"].nonEmptyString, isRunId(runId)
    else { return nil }
    let input = payload["tool_input"]?.object ?? [:]
    let meta = input["script"]?.string.flatMap(scriptMeta)
    return LaunchedWorkflow(
      runId: runId, name: response["workflowName"].nonEmptyString ?? meta?.name ?? input["name"].nonEmptyString,
      toolUseId: payload["tool_use_id"].nonEmptyString, phases: meta?.phases ?? [])
  }
}
