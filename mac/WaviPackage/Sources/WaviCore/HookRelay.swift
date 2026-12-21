// The hooks the pty daemon relays from the agents of attached sessions (PRD §6.2, §6.8), turned into app signals:
// AgentEvents, pending prompts and their resolutions. Port of src/main/hooks/bridge.ts `HookBridge` and the routing of
// index.ts `handleRelayedHook`. PermissionRequest and AskUserQuestion hooks are held until the app answers only while
// `holdPermissions` says so (PRD F3 / F22: since v1.2 the TUI answers and the hook returns at once; a connected phone
// holds Claude's); everything else is answered at once.
//
// After each hook the watchers of the agents' own files and of Claude's team look again (bridge.ts `options`): agent
// titles (AgentTitleWatcher), subagents (SubagentWatcher), workflow runs (WorkflowWatcher), the agent team (WaviKit
// TeamWatcher), Codex's rollout (CodexUsageWatcher: its context, plan usage and whether it is on the plan, applied as
// bridge.ts `applyReading`) and every Claude and Codex transcript's token spend (TranscriptMeter: `spend`,
// `sourceOf`); what they find comes out as AgentEvents like a hook's.
//
// The todo list follows the todo tools (todo-progress.ts `applyTodoTool`, WaviKit `Todos`), the turn's checks follow
// prompts, edits and Bash calls (bridge.ts `followChecks`, WaviKit `TurnChecks` and `CheckCommands`, a folder's
// package.json scripts through `scripts`) and a permission prompt carries what "allow always" would allow
// (permission-scope.ts, WaviKit `AllowAlwaysScope`).
import Foundation
import WaviKit

/// One hook the daemon relayed (`DaemonMessage.hook`). `receivedAt` (epoch ms) is set for hooks replayed from the
/// daemon's journal; live ones take the relay's clock.
public struct RelayedHook: Equatable, Sendable {
  public var sessionId: String
  public var event: String
  public var agent: String
  public var payload: JSONValue
  public var receivedAt: Double?

  public init(sessionId: String, event: String, agent: String, payload: JSONValue, receivedAt: Double? = nil) {
    self.sessionId = sessionId
    self.event = event
    self.agent = agent
    self.payload = payload
    self.receivedAt = receivedAt
  }
}

/// The answer to a relayed hook: an HTTP-like status (404 = not a session of ours, 400 = not an agent with hooks) and the
/// hook's stdout. Called exactly once.
public typealias HookReply = @MainActor (_ status: Int, _ body: String) -> Void

public struct PermissionPrompt: Hashable, Sendable {
  /// Unique per request; answer with `HookRelay.respond`.
  public var id: String
  public var sessionId: String
  public var tool: String
  public var input: [String: JSONValue]
  /// One-line summary, e.g. "运行 pnpm test src/auth".
  public var summary: String
  /// The agent offered a rule the user can persist ("总是允许").
  public var canAllowAlways: Bool
  /// What that rule would allow, when it can be described.
  public var allowAlways: AllowAlwaysScope? = nil
  public var createdAt: Double
}

public struct QuestionPrompt: Hashable, Sendable {
  public var id: String
  public var sessionId: String
  public var questions: [AgentQuestion]
  public var createdAt: Double
}

public enum PendingPrompt: Hashable, Sendable {
  case permission(PermissionPrompt)
  case question(QuestionPrompt)

  public var id: String {
    switch self {
    case .permission(let p): p.id
    case .question(let q): q.id
    }
  }

  public var sessionId: String {
    switch self {
    case .permission(let p): p.sessionId
    case .question(let q): q.sessionId
    }
  }
}

public struct PromptResolution: Hashable, Sendable {
  public enum By: String, Sendable {
    /// Answered in the app (or on the phone).
    case gui
    /// Answered in the TUI, or the turn moved on.
    case terminal
    /// Nobody answered in time; the TUI prompt takes over.
    case timeout
    case sessionEnded = "session-ended"
  }

  public var id: String
  public var sessionId: String
  public var by: By
}

public struct AgentEventEnvelope: Hashable, Sendable {
  public var sessionId: String
  public var agent: HookAgent
  public var event: AgentEvent
  /// The hook's time (a replayed journal entry's `at`, else the relay's clock).
  public var at: Double?
  /// True while replaying the daemon's journal on reattach.
  public var replayed: Bool

  public init(
    sessionId: String, agent: HookAgent, event: AgentEvent, at: Double? = nil, replayed: Bool = false
  ) {
    self.sessionId = sessionId
    self.agent = agent
    self.event = event
    self.at = at
    self.replayed = replayed
  }
}

/// What the relay tells the app (bridge.ts `BridgeEmitter`).
public enum HookSignal: Hashable, Sendable {
  case event(AgentEventEnvelope)
  case prompt(PendingPrompt)
  case resolved(PromptResolution)
  /// A question prompt became answerable outside the TUI: its PermissionRequest is now held (PRD F22).
  case held(promptId: String, sessionId: String)
  /// Plan usage from any session: account-level (PRD F11).
  case usage(VendorUsage)
}

@MainActor
public final class HookRelay {
  /// How long a hold waits for the app before the TUI takes over (`PERMISSION_TIMEOUT_MS`).
  public static let permissionTimeoutMs = 120_000
  /// Reported by resources/hooks/agent-shim.sh when the agent it started by hand has exited.
  static let agentExitEvent = "AgentExit"
  /// Reported by resources/hooks/tr-hook.sh right before Claude's SessionStart: `{"plan": boolean}`.
  static let agentBillingEvent = "AgentBilling"
  /// What Claude's SessionStart hook reports for dispatch (src/main/dispatch/broker.ts `DISPATCH_EVENTS`).
  public static let dispatchEvents: Set<String> = ["WaviInbox", "WaviMessages"]

  public var onSignal: ((HookSignal) -> Void)?
  /// Dispatch hooks (PRD F21); answered empty while unset.
  public var onDispatch: ((RelayedHook, @escaping HookReply) -> Void)?
  /// The journal replay of a reattached session ended (its events were all emitted).
  public var onReplayEnd: ((String) -> Void)?
  /// Whether to hold this session's PermissionRequest for an answer from the app. The desktop answers in the TUI
  /// (PRD F3); Electron holds Claude's while a paired phone is connected and never a GUI session's (PRD F22, F23).
  public var holdPermissions: (HookAgent, String) -> Bool = { _, _ in false }
  /// False when nobody could answer a prompt for this session (its window closed): it is then neither shown nor held.
  public var canDeliver: (String) -> Bool = { _ in true }
  /// The language of prompt summaries and of the team's action lines.
  public var lang: Lang
  /// GUI sessions (PRD F23): their stream-json carries their workflow runs, so the file watcher skips them.
  public var isGuiSession: (String) -> Bool = { _ in false }

  /// What the session last reported; only changes are emitted.
  private struct Meta {
    var context: ContextUsage?
    var todos: [TodoItem] = []
    /// False once the agent said it is off the vendor's plan (AgentEvent `billing`).
    var plan = true
    /// The checks of the current turn (PRD F9 / F4 “这一轮跑过哪些检查”).
    var checks = TurnChecks.empty
    var model: String?
    var effort: String?
    var permission: String?
  }

  private struct QuestionHold {
    var input: [String: JSONValue]
    var release: (String) -> Void
    var timer: HookTimer
  }

  private var sessions: Set<String> = []
  private var questions: [String: QuestionPrompt] = [:]
  /// By question prompt id.
  private var questionHolds: [String: QuestionHold] = [:]
  private var meta: [String: Meta] = [:]
  /// Which agent last spoke for a session (metrics replayed on reattach carry it).
  private var agents: [String: HookAgent] = [:]
  private var registry: PermissionHolds!
  private var titles: AgentTitleWatcher!
  private var subagents: SubagentWatcher!
  private var workflows: WorkflowWatcher!
  private var teams: TeamWatcher!
  private var rollouts: CodexUsageWatcher!
  private var meter: TranscriptMeter!
  private let scheduler: any HookScheduler
  private let timeoutMs: Int
  /// False behind a daemon that answers a relayed PermissionRequest before the hold ends (`relayOutlastsHold`).
  private let relayHolds: Bool
  private let rule: AutoCompactRule
  /// A folder's package.json scripts, so `npm run check` counts as what it runs.
  private let scripts: ScriptsLookup?
  private let now: () -> Double
  private let newId: () -> String

  /// `endpoint`: the daemon's hook socket (nil when the app serves hooks itself); `rule`: Claude's auto-compaction rule
  /// of the environment agents launch with; `dataDirs`: where Claude and Codex keep their files.
  public init(
    endpoint: HookEndpointInfo?, lang: Lang,
    rule: AutoCompactRule = SessionMeta.autoCompactRuleFromEnv(AppEnvironment.current()),
    dataDirs: AgentDataDirs = HookRelay.defaultDataDirs(),
    timeoutMs: Int = HookRelay.permissionTimeoutMs, scheduler: any HookScheduler = TaskHookScheduler(),
    scripts: ScriptsLookup? = PackageScriptsReader().lookup,
    now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 },
    newId: @escaping () -> String = { UUID().uuidString.lowercased() }
  ) {
    self.lang = lang
    self.rule = rule
    self.timeoutMs = timeoutMs
    self.scheduler = scheduler
    self.scripts = scripts
    self.now = now
    self.newId = newId
    relayHolds = HookEndpointInfo.relayOutlastsHold(endpoint, holdMs: HookRelay.permissionTimeoutMs)
    registry = PermissionHolds(scheduler: scheduler, timeoutMs: timeoutMs) { [weak self] in
      self?.onSignal?(.resolved($0))
    }
    titles = AgentTitleWatcher(dirs: dataDirs, scheduler: scheduler) { [weak self] sessionId, agent, title in
      self?.emit(sessionId, agent, .agentTitle(title: title))
    }
    let teams = TeamWatcher { [weak self] sessionId, agent, team in self?.emit(sessionId, agent, .team(team)) }
    self.teams = teams
    subagents = SubagentWatcher(
      dirs: dataDirs, scheduler: scheduler, now: now, isTeammate: { teams.isTeammate($0, $1) },
      emit: { [weak self] sessionId, agent, items in self?.emit(sessionId, agent, .subagents(items)) })
    workflows = WorkflowWatcher(
      dirs: dataDirs, scheduler: scheduler, now: now, skip: { [weak self] in self?.isGuiSession($0) ?? false },
      emit: { [weak self] sessionId, agent, runs in self?.emit(sessionId, agent, .workflows(runs)) })
    rollouts = CodexUsageWatcher(dirs: dataDirs, scheduler: scheduler, now: now) { [weak self] sessionId, reading in
      self?.applyReading(sessionId, .codex, reading)
    }
    meter = TranscriptMeter(dirs: dataDirs, scheduler: scheduler, now: now)
  }

  /// Claude's projects folders and Codex's home from the app's environment ($CLAUDE_CONFIG_DIR, $CODEX_HOME, $HOME).
  public nonisolated static func defaultDataDirs(
    environment: [String: String] = AppEnvironment.current()
  ) -> AgentDataDirs {
    let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    return GuiHistoryPaths.defaultAgentDataDirs(env: environment, home: home)
  }

  /// Waits for the file reads the watchers already started (tests).
  func watchersSettled() async {
    await titles.settled()
    await subagents.settled()
    await workflows.settled()
    await rollouts.settled()
  }

  private func emit(_ signal: HookSignal) { onSignal?(signal) }

  private func emit(
    _ sessionId: String, _ agent: HookAgent, _ event: AgentEvent, at: Double? = nil, replayed: Bool = false
  ) {
    emit(.event(AgentEventEnvelope(sessionId: sessionId, agent: agent, event: event, at: at, replayed: replayed)))
  }

  private func holds(_ agent: HookAgent, _ sessionId: String) -> Bool {
    relayHolds && holdPermissions(agent, sessionId)
  }

  // MARK: Sessions

  /// Only sessions the app spawned may report; a hook of any other is answered 404. A re-spawned id starts clean; a
  /// reattached one (`adopt`: the same process kept running in the daemon) keeps its readings and gets them again,
  /// and what it still waits on stays pending (its TUI dialog is still open).
  public func attach(_ sessionId: String, adopt: Bool = false) {
    let kept = adopt ? meta[sessionId] : nil
    let adoptedAgent = adopt ? agents[sessionId] : nil
    if !adopt { withdraw(sessionId) }
    forget(sessionId)
    sessions.insert(sessionId)
    guard let kept else { return }
    meta[sessionId] = kept
    let agent = adoptedAgent ?? .claude
    if let adoptedAgent { agents[sessionId] = adoptedAgent }
    // The replayed `billing` reaches the meter too (index.ts trackBilling sees every emitted event).
    if !kept.plan { meter.setPlan(sessionId, false) }
    if let context = kept.context { emit(sessionId, agent, .context(context)) }
    if !kept.todos.isEmpty { emit(sessionId, agent, .todos(kept.todos)) }
    if !kept.plan { emit(sessionId, agent, .billing(plan: false)) }
    if kept.checks.any { emit(sessionId, agent, .checks(kept.checks)) }
    if kept.model != nil || kept.effort != nil || kept.permission != nil {
      emit(sessionId, agent, .agentSettings(model: kept.model, effort: kept.effort, permission: kept.permission))
    }
  }

  /// A window reattached to an agent that kept running in the daemon (index.ts `adoptAgentSession`): what the daemon
  /// journaled while no app was attached brings the status up to date. Claude's inbox report goes to dispatch.
  public func adopt(_ sessionId: String, missed: [HookJournalEntry]) {
    attach(sessionId, adopt: true)
    for entry in missed {
      let hook = RelayedHook(
        sessionId: sessionId, event: entry.event, agent: entry.agent, payload: entry.payload, receivedAt: entry.at)
      if Self.dispatchEvents.contains(entry.event) {
        if entry.event == "WaviInbox" { onDispatch?(hook) { _, _ in } }
        continue
      }
      handle(hook) { _, _ in }
    }
    onReplayEnd?(sessionId)
  }

  /// The session's terminal ended (exit, kill, daemon gone): release every hold and withdraw its prompts.
  public func detach(_ sessionId: String) {
    withdraw(sessionId)
    forget(sessionId)
  }

  public func isAttached(_ sessionId: String) -> Bool { sessions.contains(sessionId) }

  private func withdraw(_ sessionId: String) {
    registry.resolveSession(sessionId, by: .sessionEnded)
    resolveQuestion(sessionId, by: .sessionEnded)
  }

  private func forget(_ sessionId: String) {
    titles.forget(sessionId)
    rollouts.forget(sessionId)
    meter.forget(sessionId)
    subagents.forget(sessionId)
    workflows.forget(sessionId)
    teams.forget(sessionId)
    meta[sessionId] = nil
    agents[sessionId] = nil
    sessions.remove(sessionId)
  }

  // MARK: Answers

  /// Answers a permission prompt. False for unknown / already-resolved ids.
  @discardableResult
  public func respond(_ promptId: String, _ decision: PermissionDecision) -> Bool {
    registry.respond(promptId, decision)
  }

  /// Answers an AskUserQuestion from outside the TUI (PRD F22): only while its PermissionRequest is held. `answers`
  /// maps each question's text to the chosen label (or what the user wrote), in question order; none at all is the
  /// phone's 跳过, which declines the call as Esc in the TUI does, and the agent goes on.
  @discardableResult
  public func answer(_ promptId: String, answers: [(String, String)]) -> Bool {
    guard let hold = questionHolds[promptId], let question = questions.values.first(where: { $0.id == promptId })
    else { return false }
    questionHolds[promptId] = nil
    hold.timer.cancel()
    questions[question.sessionId] = nil
    hold.release(answers.isEmpty ? PermissionBody.skipped : PermissionBody.answers(input: hold.input, answers: answers))
    emit(.resolved(PromptResolution(id: promptId, sessionId: question.sessionId, by: .gui)))
    return true
  }

  public func sessionOfPrompt(_ promptId: String) -> String? {
    registry.sessionOf(promptId) ?? questions.values.first { $0.id == promptId }?.sessionId
  }

  /// Whether the question can be answered from outside the TUI right now.
  public func questionHeld(_ promptId: String) -> Bool { questionHolds[promptId] != nil }

  /// Whether an answer from outside the TUI would reach the agent: the request behind the prompt is held.
  public func isHeld(_ promptId: String) -> Bool { registry.has(promptId) || questionHolds[promptId] != nil }

  public var pendingPermissions: Int { registry.count }

  private func releaseQuestionHold(_ promptId: String) {
    guard let hold = questionHolds.removeValue(forKey: promptId) else { return }
    hold.timer.cancel()
    hold.release("")
  }

  private func resolveQuestion(_ sessionId: String, by: PromptResolution.By) {
    guard let question = questions.removeValue(forKey: sessionId) else { return }
    releaseQuestionHold(question.id)
    emit(.resolved(PromptResolution(id: question.id, sessionId: sessionId, by: by)))
  }

  // MARK: Readings

  private func metaOf(_ sessionId: String) -> Meta { meta[sessionId] ?? Meta() }

  /// The statusLine runs every second or two while a turn runs: only a different reading is emitted.
  private func setContext(_ sessionId: String, _ agent: HookAgent, _ context: ContextUsage?) {
    var current = metaOf(sessionId)
    if current.context == context { return }
    current.context = context
    meta[sessionId] = current
    emit(sessionId, agent, .context(context))
  }

  /// Only a different list is emitted.
  private func setTodos(_ sessionId: String, _ agent: HookAgent, _ todos: [TodoItem]) {
    var current = metaOf(sessionId)
    if Todos.same(current.todos, todos) { return }
    current.todos = todos
    meta[sessionId] = current
    emit(sessionId, agent, .todos(todos))
  }

  /// Only a change is emitted; a new turn of a session that never edited or checked anything changes nothing on screen.
  private func setChecks(_ sessionId: String, _ agent: HookAgent, _ checks: TurnChecks) {
    var current = metaOf(sessionId)
    let silent = TurnChecks.same(current.checks, checks) || (!current.checks.any && !checks.any)
    current.checks = checks
    meta[sessionId] = current
    if silent { return }
    emit(sessionId, agent, .checks(checks))
  }

  private static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

  /// What this hook says about the turn's checks (bridge.ts `followChecks`): a new turn, an edit, a finished Bash call.
  /// Wavi's own messages (a hand-off) continue the user's turn.
  private func followChecks(_ sessionId: String, _ agent: HookAgent, at: Double, _ normalized: NormalizedHook) {
    var checks = metaOf(sessionId).checks
    if normalized.cleared { checks = TurnChecks(since: 0, edited: false, runs: [], known: checks.known) }
    let byWavi = normalized.events.contains {
      if case .promptSubmit(let prompt) = $0 { TurnChecks.isWaviPrompt(prompt) } else { false }
    }
    if normalized.newTurn && !byWavi { checks = checks.beginTurn(at: at) }
    for event in normalized.events {
      if case .toolEnd(let tool, _, let ok, _) = event, ok, Self.editTools.contains(tool) {
        checks = checks.recordEdit()
      }
    }
    if let call = normalized.bashCall {
      checks = checks.recordRuns(
        CheckCommands.checkRunsOf(call.command, call.result, at: at, dir: call.dir ?? "/", scripts: scripts))
    }
    setChecks(sessionId, agent, checks)
  }

  private func setPlan(_ sessionId: String, _ agent: HookAgent, _ plan: Bool) {
    meter.setPlan(sessionId, plan)
    var current = metaOf(sessionId)
    if current.plan == plan { return }
    current.plan = plan
    meta[sessionId] = current
    emit(sessionId, agent, .billing(plan: plan))
  }

  /// Only a change is emitted: the statusLine carries the same model and effort every second or two.
  private func setSettings(_ sessionId: String, _ agent: HookAgent, _ event: AgentEvent?) {
    guard case .agentSettings(let model, let effort, let permission)? = event else { return }
    var current = metaOf(sessionId)
    let same =
      (model == nil || model == current.model) && (effort == nil || effort == current.effort)
      && (permission == nil || permission == current.permission)
    if same { return }
    current.model = model ?? current.model
    current.effort = effort ?? current.effort
    current.permission = permission ?? current.permission
    meta[sessionId] = current
    emit(sessionId, agent, .agentSettings(model: model, effort: effort, permission: permission))
  }

  /// A reading taken outside a hook call (Codex's rollout, read after its hooks; bridge.ts `applyReading`).
  func applyReading(_ sessionId: String, _ agent: HookAgent, _ reading: MetaReading) {
    guard sessions.contains(sessionId) else { return }
    if let plan = reading.plan { setPlan(sessionId, agent, plan) }
    if let context = reading.context { setContext(sessionId, agent, context) }
    if let usage = reading.usage, metaOf(sessionId).plan { emit(.usage(usage)) }
  }

  /// Every session of `vendor` on its plan that spent tokens since `since`, read from its transcript (closed ones
  /// too; the TS IPC `agentUsageShares`).
  public func spend(_ vendor: CliAgent, since: Double) async -> [SessionSpend] {
    await meter.spend(vendor, since: since)
  }

  /// Where the session's conversation is written while it runs, once a hook has named it (index.ts
  /// `transcriptSource`, the phone's chat view).
  public func transcriptSource(_ sessionId: String) -> (agent: CliAgent, path: String)? {
    meter.sourceOf(sessionId)
  }

  // MARK: Hooks

  /// A hook the daemon relayed (index.ts `handleRelayedHook` → bridge.ts `handle`). `reply` is called once: at once,
  /// or when a held request is answered, times out or its session goes away.
  public func handle(_ hook: RelayedHook, reply: @escaping HookReply) {
    var answered = false
    let once: HookReply = { status, body in
      guard !answered else { return }
      answered = true
      reply(status, body)
    }
    if Self.dispatchEvents.contains(hook.event) {
      if let onDispatch { onDispatch(hook, once) } else { once(200, "") }
      return
    }
    guard CliAgent(rawValue: hook.agent)?.hasHooks == true, let agent = HookAgent(rawValue: hook.agent) else {
      once(400, "")
      return
    }
    guard sessions.contains(hook.sessionId) else {
      once(404, "")
      return
    }
    route(hook, agent: agent) { once(200, $0) }
  }

  private func route(_ hook: RelayedHook, agent: HookAgent, release: @escaping (String) -> Void) {
    let sessionId = hook.sessionId
    titles.observe(sessionId, agent: agent, event: hook.event, payload: hook.payload)
    rollouts.observe(sessionId, agent: agent, event: hook.event, payload: hook.payload)
    meter.observe(sessionId, agent: agent, event: hook.event, payload: hook.payload)
    subagents.observe(sessionId, agent: agent, event: hook.event, payload: hook.payload)
    workflows.observe(sessionId, agent: agent, event: hook.event, payload: hook.payload)
    agents[sessionId] = agent
    let at = hook.receivedAt ?? now()
    let replayed = hook.receivedAt != nil
    teams.observe(sessionId, agent: agent, event: hook.event, payload: hook.payload, at: at, lang: lang)
    if hook.event == Self.agentExitEvent {
      // Sent by the shim after an agent started by hand ended (Codex has no SessionEnd of its own).
      setTodos(sessionId, agent, [])
      setContext(sessionId, agent, nil)
      setChecks(sessionId, agent, .empty)
      var current = metaOf(sessionId)
      current.plan = true
      meta[sessionId] = current
      meter.setPlan(sessionId, true)
      emit(sessionId, agent, .agentExit)
      return release("")
    }
    if hook.event == Self.agentBillingEvent {
      if case .bool(let plan)? = hook.payload["plan"] { setPlan(sessionId, agent, plan) }
      return release("")
    }
    let normalized = HookNormalize.normalizeHook(agent, hook.event, hook.payload, at: at, rule: rule, lang: lang)
    for event in normalized.events {
      if case .context(let context) = event {
        setContext(sessionId, agent, context)
      } else {
        emit(sessionId, agent, event, at: at, replayed: replayed)
      }
    }
    setSettings(sessionId, agent, HookNormalize.agentSettings(agent, hook.event, hook.payload))
    if normalized.cleared {
      setTodos(sessionId, agent, [])
      setContext(sessionId, agent, nil)
    }
    if let call = normalized.todoCall,
      let next = Todos.apply(
        metaOf(sessionId).todos, tool: call.tool, input: .object(call.input), response: call.response)
    {
      setTodos(sessionId, agent, next)
    }
    if let usage = normalized.usage, metaOf(sessionId).plan { emit(.usage(usage)) }
    let toolEnded = normalized.events.contains { if case .toolEnd = $0 { true } else { false } }
    if normalized.cleared || normalized.newTurn || normalized.bashCall != nil || toolEnded {
      followChecks(sessionId, agent, at: at, normalized)
    }

    // The user answered in the TUI (or the turn moved on): withdraw what is still shown.
    switch normalized.clears {
    case .all:
      registry.resolveSession(sessionId, by: .terminal)
      resolveQuestion(sessionId, by: .terminal)
    case .tool:
      let end = normalized.events.lazy.compactMap { event -> (String, [String: JSONValue])? in
        if case .toolEnd(let tool, let input, _, _) = event { return (tool, input) }
        return nil
      }.first
      if let (tool, input) = end {
        registry.resolveSession(sessionId, by: .terminal, tool: (tool, input))
        if tool == "AskUserQuestion" { resolveQuestion(sessionId, by: .terminal) }
      }
    case .none:
      break
    }

    if let asked = normalized.questions {
      resolveQuestion(sessionId, by: .terminal)
      let prompt = QuestionPrompt(id: newId(), sessionId: sessionId, questions: asked, createdAt: at)
      questions[sessionId] = prompt
      emit(.prompt(.question(prompt)))
    }

    if let input = normalized.questionHold, agent == .claude, holds(agent, sessionId),
      let question = questions[sessionId], questionHolds[question.id] == nil
    {
      // Nobody answered: the TUI's own question stays, as without a hold.
      let timer = scheduler.schedule(afterMs: timeoutMs) { [weak self] in self?.releaseQuestionHold(question.id) }
      questionHolds[question.id] = QuestionHold(input: input, release: release, timer: timer)
      emit(.held(promptId: question.id, sessionId: sessionId))
      return
    }

    if let draft = normalized.permission, canDeliver(sessionId) {
      let prompt = PermissionPrompt(
        id: newId(), sessionId: sessionId, tool: draft.tool, input: draft.input, summary: draft.summary,
        canAllowAlways: !draft.suggestions.isEmpty, allowAlways: AllowAlwaysScope.describe(draft.suggestions),
        createdAt: at)
      guard holds(agent, sessionId) else {
        // Announce only; an empty body leaves the decision to the TUI's own dialog right away.
        emit(.prompt(.permission(prompt)))
        return release("")
      }
      registry.add(.init(prompt: prompt, suggestions: draft.suggestions, agent: agent, release: release))
      emit(.prompt(.permission(prompt)))
      return
    }
    release("")
  }
}
