// A Claude workflow run (ultracode, PRD F25, Figma 74). Port of the types of src/shared/workflow-run.ts and the part the
// status reducer reads (phaseViews without the times, currentPhase, workflowLine, isLiveRun);
// Tests/WaviKitTests/Vectors/session-state-machine.json holds their outputs. Reading runs from Claude's files is not
// ported yet.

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
  /// Agents done, of all known in this phase (an error is not done).
  public var done: Int
  public var total: Int
  public var state: State
}

public enum Workflows {
  /// Each phase as the card and the sidebar draw it.
  public static func phaseViews(_ run: WorkflowRun) -> [WorkflowPhaseView] {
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
      return WorkflowPhaseView(title: phase.title, done: done, total: agents.count, state: state)
    }
  }

  /// The phase a run is in: the first one with agents still going, else the last with any.
  public static func currentPhase(_ views: [WorkflowPhaseView]) -> WorkflowPhaseView? {
    views.first { $0.state == .running || $0.state == .paused } ?? views.last { $0.total > 0 }
  }

  /// 「workflow · 改写 2 / 6」: the session row's second line while a run goes on behind an ended turn.
  public static func workflowLine(_ run: WorkflowRun) -> String {
    guard let phase = currentPhase(phaseViews(run)) else { return "workflow" }
    return "workflow · \(phase.title) \(phase.done) / \(phase.total)"
  }
}
