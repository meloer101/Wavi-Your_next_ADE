// One GUI session (PRD F23): the agent's process (a GuiTransport), its protocol driver, the GuiState the chat draws
// (folded with `GuiState.apply`), the queue of messages sent while a turn runs, and status out. Port of the session
// half of src/main/gui/host.ts (`GuiSession`) and the parts of `GuiHost` one session needs, as one object the app
// observes: what the host did by replacing a session (a restart with another permission, a wake after the idle
// release, a new process after an exit) happens inside it, on a new run.
//
// With `deps.link` the agent runs in the pty daemon (PipeLink), so the session outlives the app: `start` reattaches to
// the process the daemon kept (its kept lines replayed through the driver, requests already answered skipped, the
// transcript filling in what the kept lines lost) before it starts a new one.
//
// Editing an earlier message and 回退 restart the agent before that message (Claude `--resume-session-at`, from
// `deps.resumePoint`), with the chat before it kept; `branches` reads the edited messages' earlier versions.
//
// Not ported (the app observes this object instead of the TS owner window and IPC): the owner claim / release.
import Foundation
import Observation
import WaviKit

/// The process for a launch (hooks, dispatch, argv): what the app's `prepare` hands the session.
public struct PreparedLaunch: Sendable {
  /// An absolute path (AgentProcess runs no shell).
  public var command: String
  public var args: [String]
  /// The process's whole environment.
  public var env: [String: String]
  /// The binary, named in failure reasons.
  public var binary: String
  /// Claude's hooks will not reach this app: its status is derived from the stream, as for the agents without hooks.
  public var synthStatus: Bool

  public init(command: String, args: [String], env: [String: String], binary: String, synthStatus: Bool = false) {
    self.command = command
    self.args = args
    self.env = env
    self.binary = binary
    self.synthStatus = synthStatus
  }
}

/// A `prepare` that cannot launch the agent throws this; its reason is shown to the user.
public struct GuiLaunchFailure: Error, Sendable {
  public var reason: String

  public init(_ reason: String) { self.reason = reason }
}

/// What a GuiSession gets from the app (`GuiHostDeps` of host.ts, per session).
@MainActor
public struct GuiSessionDeps {
  /// The process for a launch; throws GuiLaunchFailure (or any error, shown by its description).
  public var prepare: @MainActor (_ launch: GuiLaunch, _ resume: String?) async throws -> PreparedLaunch
  /// The protocol driver (Claude, Codex, ACP, Pi) with the session's scheduler. A driver holds its DriverIO weakly (the
  /// session keeps it); an ACP driver's label is the agent's name.
  public var makeDriver: @MainActor (GuiProtocol, DriverIO, DriverOptions, @escaping RpcScheduler) -> GuiDriver
  /// Starts the process; AgentProcess by default. Not used with `link`.
  public var makeTransport: @MainActor (PreparedLaunch, _ cwd: String, GuiTransportHandlers) throws -> GuiTransport
  /// The pty daemon's pipe sessions (`DaemonTerminals.pipes`), asked at each use; nil runs the agent as the app's child.
  /// With a durable link the app quits without `end`: the agent goes on in the daemon and the next `start` reattaches.
  public var link: (@MainActor () -> PipeLink)?
  /// Reattached to a process that kept running: its hooks reach this app again; `hooks` are what the daemon journaled
  /// while no app was attached, oldest first (for Claude's status to catch up).
  public var adopted: (@MainActor (_ hooks: [HookJournalEntry]) -> Void)?
  /// Status for the session: everything for the agents without hooks (and a Claude whose hooks do not reach the app),
  /// start and exit for Claude (PRD §3.1); the agent's own title, context and workflow runs.
  public var status: @MainActor ([AgentEvent]) -> Void
  /// What the session waits on now (PRD F22 v1.220 ①): its whole open set, each time it changes.
  public var prompts: (@MainActor ([GuiPrompt]) -> Void)?
  /// The process ended or was stopped.
  public var ended: (@MainActor () -> Void)?
  /// An idle agent is about to be killed and the session goes on: hooks should stop reaching it first.
  public var released: (@MainActor () -> Void)?
  /// The earlier conversation `agentSessionId` names, from the agent's transcript; nil when there is none.
  public var history: (@MainActor (_ agent: CliAgent, _ cwd: String, _ agentSessionId: String) async -> [ChatItem]?)?
  /// An edit of the prompt `messageId` (Claude): the message to resume up to (`--resume-session-at`), a new
  /// conversation when it is the first message, `.unknown` when the transcript has no such prompt (also when nil).
  public var resumePoint:
    (
      @MainActor (_ agent: CliAgent, _ cwd: String, _ agentSessionId: String, _ messageId: String) async
        -> ClaudeResumePoint
    )?
  /// Figma 90G′: the edited messages and their earlier versions, from the transcript (Claude).
  public var branches: (@MainActor (_ agent: CliAgent, _ cwd: String, _ agentSessionId: String) async -> [GuiBranch])?
  public var image: @MainActor (String) async -> ImageBlock?
  /// Keeps a message's inline pictures as files (Figma 71A).
  public var keepImage: KeepImage?
  public var clientVersion: String
  public var lang: Lang
  /// How long the agent may sit idle before it is released (PRD v1.288).
  public var idleReleaseMs: Int
  /// The published `state` changes at most this often.
  public var batchMs: Int
  /// Timers (idle release, batches, the wait for a released process).
  public var schedule: RpcScheduler
  /// Epoch milliseconds (a turn's start).
  public var now: @MainActor () -> Double

  public init(
    prepare: @escaping @MainActor (GuiLaunch, String?) async throws -> PreparedLaunch,
    makeDriver: @escaping @MainActor (GuiProtocol, DriverIO, DriverOptions, @escaping RpcScheduler) -> GuiDriver,
    status: @escaping @MainActor ([AgentEvent]) -> Void,
    clientVersion: String, lang: Lang,
    makeTransport: @escaping @MainActor (PreparedLaunch, String, GuiTransportHandlers) throws -> GuiTransport =
      GuiSessionDeps.spawn,
    link: (@MainActor () -> PipeLink)? = nil, adopted: (@MainActor ([HookJournalEntry]) -> Void)? = nil,
    prompts: (@MainActor ([GuiPrompt]) -> Void)? = nil, ended: (@MainActor () -> Void)? = nil,
    released: (@MainActor () -> Void)? = nil,
    history: (@MainActor (CliAgent, String, String) async -> [ChatItem]?)? = nil,
    resumePoint: (@MainActor (CliAgent, String, String, String) async -> ClaudeResumePoint)? = nil,
    branches: (@MainActor (CliAgent, String, String) async -> [GuiBranch])? = nil,
    image: @escaping @MainActor (String) async -> ImageBlock? = { _ in nil }, keepImage: KeepImage? = nil,
    idleReleaseMs: Int = GuiSession.idleReleaseMs, batchMs: Int = 16,
    schedule: @escaping RpcScheduler = GuiSessionDeps.mainScheduler,
    now: @escaping @MainActor () -> Double = { Date().timeIntervalSince1970 * 1000 }
  ) {
    self.prepare = prepare
    self.makeDriver = makeDriver
    self.makeTransport = makeTransport
    self.link = link
    self.adopted = adopted
    self.status = status
    self.prompts = prompts
    self.ended = ended
    self.released = released
    self.history = history
    self.resumePoint = resumePoint
    self.branches = branches
    self.image = image
    self.keepImage = keepImage
    self.clientVersion = clientVersion
    self.lang = lang
    self.idleReleaseMs = idleReleaseMs
    self.batchMs = batchMs
    self.schedule = schedule
    self.now = now
  }

  /// The default transport: the agent as a child of the app.
  public static func spawn(_ prepared: PreparedLaunch, cwd: String, handlers: GuiTransportHandlers) throws
    -> GuiTransport
  {
    try AgentProcess(
      executable: prepared.command, args: prepared.args, env: prepared.env, cwd: cwd, handlers: handlers)
  }
}

extension GuiSessionDeps {
  /// One-shot timers on the main queue.
  public static let mainScheduler: RpcScheduler = { ms, fire in
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + .milliseconds(max(0, ms)))
    timer.setEventHandler {
      timer.cancel()
      MainActor.assumeIsolated { fire() }
    }
    timer.resume()
    return { timer.cancel() }
  }
}

@MainActor
@Observable
public final class GuiSession {
  /// PRD F23: an agent idle this long is released (its process killed); the session stays and wakes on the next action.
  public static let idleReleaseMs = 60 * 60 * 1000
  /// A wake waits this long at most for the released process to exit.
  static let processGoneCapMs = 15_000

  public enum Phase: Hashable, Sendable {
    /// `start` not called yet.
    case new
    /// The process runs; its handshake is not done.
    case starting
    case ready
    /// Released after sitting idle: the process is gone, the chat stays, the next send or picker change wakes it.
    case released
    /// The process could not start, died, or the session was stopped; `start` continues the conversation anew.
    case ended
  }

  /// The launch the current process runs (a restart changes its permission, model, effort).
  public private(set) var launch: GuiLaunch
  /// What the chat draws, published at most every `batchMs`.
  public private(set) var state = GuiState()
  public private(set) var phase: Phase = .new
  /// The agent's conversation id (Claude session id, Codex thread id, ACP session id).
  public private(set) var agentSessionId: String?
  /// The agent's latest name for the conversation (PRD F2).
  public private(set) var title: String?
  /// The latest context reading; nil before one or when the agent says it does not know.
  public private(set) var context: ContextUsage?
  /// Claude's workflow runs (PRD F25), the latest list.
  public private(set) var workflows: [WorkflowRun]?

  /// The agent process could not start or died; shown above the composer.
  public var failure: String? { state.failure }
  public var running: Bool { phase == .ready }

  @ObservationIgnored private let deps: GuiSessionDeps
  @ObservationIgnored private let proto: GuiProtocol
  /// The state as events arrive; `state` is it as of the last batch.
  @ObservationIgnored private var model = GuiState()
  @ObservationIgnored private var dirty = false
  @ObservationIgnored private var flushCancel: (@MainActor () -> Void)?
  @ObservationIgnored fileprivate var run: Run?
  /// `stop` was called: a wake in progress starts nothing.
  @ObservationIgnored private var closed = false
  @ObservationIgnored private var dormant = false
  /// The model `pickEarly` holds for the agent.
  public private(set) var earlyModel: String?
  @ObservationIgnored private var contextSeen = false
  /// The agent said it replays nothing (`noReplay`): so for every run of it, one that fails before saying so included.
  @ObservationIgnored private var replaysNothing = false
  /// The prompts last handed to `deps.prompts`.
  @ObservationIgnored private var reportedPrompts: [GuiPrompt] = []
  /// A wake in progress, so two actions on one released session start one agent.
  @ObservationIgnored private var wakeTask: Task<Wake, Never>?
  /// A `start` in progress, so two calls reattach or start one agent.
  @ObservationIgnored private var startTask: Task<GuiOpenResult, Never>?
  /// Status is not sent while a reattached session's kept lines are folded in (`resumeStatus` sends it afterwards).
  private var muted: Bool { run?.muted == true }

  public init(launch: GuiLaunch, deps: GuiSessionDeps) {
    self.launch = launch
    self.deps = deps
    proto = launch.agent.gui?.guiProtocol ?? .acp
    agentSessionId = launch.resumeAgentSessionId
  }

  // MARK: - Actions

  /// Starts the agent on a new conversation or on `launch.resumeAgentSessionId`'s, or reattaches to the process the
  /// pty daemon kept for this session (also one that ended while no app was attached: its kept lines are the
  /// conversation). A session whose process ended starts a new one that continues the same conversation; a running or
  /// released one answers its state.
  public func start() async -> GuiOpenResult {
    if let startTask { return await startTask.value }
    let task = Task { [weak self] () -> GuiOpenResult in
      guard let self else { return .failed(reason: "") }
      let result = await self.startNow()
      self.startTask = nil
      return result
    }
    startTask = task
    return await task.value
  }

  private func startNow() async -> GuiOpenResult {
    if let run, !run.exited { return .ok(snapshot(), exited: false) }
    closed = false
    if let id = agentSessionId { launch.resumeAgentSessionId = id }
    // An agent that replays nothing and has no transcript Wavi reads (DeepSeek Harness): what was drawn is all there is.
    let kept = proto == .acp && replaysNothing && agentSessionId != nil ? model.items : nil
    if run != nil { reset() }
    if let link = deps.link?(), let reattached = await reattach(link) { return reattached }
    return await spawn(resume: agentSessionId, kept: kept)
  }

  public func send(_ text: String, attachments: [String] = []) async -> GuiSendResult {
    if case .failed(let reason) = await awake() { return .failed(reason: reason) }
    guard let run else { return .failed(reason: GuiHostText.closed(deps.lang)) }
    if run.exited { return .failed(reason: model.failure ?? GuiHostText.exited(deps.lang)) }
    // Still starting (a new chat, or one woken after its idle release) with nothing ahead of it: the message is the next
    // turn, not one queued behind a turn (排队), so it waits for the agent and goes out as soon as it is up.
    if !run.ready && !model.busy && model.queued.isEmpty {
      let up = await whenReady(run)
      await run.picked?.value
      // The picks restarted the agent (Pi): the message goes to the new one.
      if up, self.run !== run, !closed { return await send(text, attachments: attachments) }
      if !up || run.exited { return .failed(reason: model.failure ?? GuiHostText.exited(deps.lang)) }
    }
    if !run.ready || model.busy || !model.queued.isEmpty {
      enqueue(text, attachments, run)
      return .ok(queued: true)
    }
    return await sendNow(text, attachments, run)
      ? .ok(queued: false) : .failed(reason: GuiHostText.sendFailed(deps.lang))
  }

  /// Changes a message waiting in the queue; an empty text takes it out.
  public func editQueued(_ queuedId: String, text: String) -> Bool {
    guard let run, model.queued.contains(where: { $0.id == queuedId }) else { return false }
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      run.attachments[queuedId] = nil
      emit([.queued(model.queued.filter { $0.id != queuedId })], run)
    } else {
      emit([.queued(model.queued.map { $0.id == queuedId ? GuiQueued(id: $0.id, text: text) : $0 })], run)
    }
    return true
  }

  public func answer(_ answer: GuiAnswer) -> Bool {
    guard let run, !run.exited else { return false }
    return run.driver?.answer(answer) ?? false
  }

  public func interrupt() -> Bool {
    guard let run, !run.exited else { return false }
    return run.driver?.interrupt() ?? false
  }

  /// Stops one of the agent's background tasks (a workflow run's 停止, PRD F25).
  public func stopTask(_ taskId: String) async -> Bool {
    guard let run, !run.exited else { return false }
    return await run.driver?.stopTask(taskId) ?? false
  }

  /// Puts back (or with `dryRun` counts) the files the agent changed since the message `messageId` (Figma 90G). A
  /// released agent is woken to put them back, not to count them.
  public func rewindFiles(_ messageId: String, dryRun: Bool) async -> RewindFilesResult {
    let cant = RewindFilesResult.failed(reason: GuiHostText.cantRewind(deps.lang))
    if dormant {
      if dryRun { return cant }
      guard case .ok = await awake(), let run else { return cant }
      _ = await whenReady(run)
    }
    guard let run, !run.exited, let driver = run.driver,
      let result = await driver.rewindFiles(messageId, dryRun: dryRun)
    else {
      return cant
    }
    return result
  }

  /// Asks again from the earlier prompt `messageId` (PRD F23 编辑, Figma 54C): the agent restarts on the conversation
  /// before it (Claude `--resume-session-at`; a new conversation for the first message) and `text` goes as its first
  /// message. Files the agent changed stay as they are.
  public func edit(_ messageId: String, text: String) async -> GuiOpenResult {
    await restartBefore(messageId, text: text)
  }

  /// Figma 90G: what 回退 to before the prompt `messageId` can do — the conversation (an agent that can edit) and how
  /// many files the code would get back (a dry run of the agent's file checkpoint). A released agent is not woken.
  public func rewindInfo(_ messageId: String) async -> GuiRewindInfo {
    guard let run, !run.exited, !closed else { return GuiRewindInfo(conversation: false, files: nil) }
    let known = userIndex(messageId) != nil
    let conversation = known && GuiChat.guiCanEdit(launch.agent.rawValue)
    if !known || dormant || !GuiChat.guiCanRewindFiles(launch.agent.rawValue) {
      return GuiRewindInfo(conversation: conversation, files: nil)
    }
    guard case .ok(let files) = await rewindFiles(messageId, dryRun: true) else {
      return GuiRewindInfo(conversation: conversation, files: nil)
    }
    return GuiRewindInfo(conversation: conversation, files: files)
  }

  /// Figma 90G: back to before the prompt `messageId`. The code first (the agent puts back the files it changed since),
  /// then the conversation, restarted as an edit is but with nothing sent; the app puts the prompt back in the
  /// composer. Not while a turn runs or something waits on the user.
  public func rewind(_ messageId: String, scope: GuiRewindScope) async -> GuiOpenResult {
    // Putting the files back is the agent's work; the conversation alone restarts the agent anyway.
    if scope != .conversation, dormant {
      if case .failed(let reason) = await awake() { return .failed(reason: reason) }
      if let run { _ = await whenReady(run) }
    }
    guard let run, !run.exited, !closed else { return .failed(reason: GuiHostText.cantRewind(deps.lang)) }
    if !canRestart { return .failed(reason: GuiHostText.stopFirst(deps.lang)) }
    // Both: the conversation side is checked first, so files are never put back for a conversation that cannot follow.
    if scope == .both, let blocked = await restartBlocked(messageId) { return .failed(reason: blocked) }
    if scope != .conversation, case .failed(let reason) = await rewindFiles(messageId, dryRun: false) {
      return .failed(reason: reason)
    }
    if scope == .code { return .ok(snapshot(), exited: false) }
    let restarted = await restartBefore(messageId, text: nil)
    // The code went back already: say so with why the conversation did not.
    if case .failed(let reason) = restarted, scope != .conversation {
      return .failed(reason: GuiHostText.codeRewound(reason, deps.lang))
    }
    return restarted
  }

  /// Figma 90G′: the conversation's edited messages with their earlier versions; none while there is no transcript.
  public func branches() async -> [GuiBranch] {
    guard let id = agentSessionId, let read = deps.branches, GuiChat.guiCanEdit(launch.agent.rawValue) else {
      return []
    }
    let found = await read(launch.agent, launch.cwd, id)
    // Only messages the chat still has (the transcript may be ahead of or behind what is drawn).
    let ids = Set(model.items.compactMap { item -> String? in if case .user(let u) = item { u.id } else { nil } })
    return found.filter { ids.contains($0.messageId) }
  }

  /// Sets a picker (model, effort, permission, 计划, 快速); wakes a released agent first.
  public func setConfig(_ optionId: String, value: String) async -> Bool {
    let wasDormant = dormant
    guard case .ok = await awake(), let run else { return false }
    // A woken agent takes pickers once its handshake is done.
    if wasDormant, !(await whenReady(run)) { return false }
    return await setConfigNow(optionId, value, run)
  }

  /// A model picked before the agent has listed its models: set once it is up, ahead of its first message. The last one
  /// picked counts; `earlyModel` is nil again once the agent took or refused it.
  public func pickEarly(model: String) { earlyModel = model }

  /// Ends the session: its process is killed and nothing more comes from it. `start` may begin a new process later.
  public func stop() {
    closed = true
    if let run { stopRun(run, replaced: false) }
    flush()
    phase = .ended
  }

  /// `stop`, then waits (at most 15 s) until the process is gone: for the app's quit.
  public func end() async {
    let run = self.run
    stop()
    if let run {
      await processGone(run)
      return
    }
    // Never started in this app run: the daemon may still hold its agent from an earlier one (the pipe host lists it;
    // a `kill` of a terminal's id would end the terminal).
    guard let link = deps.link?() else { return }
    let id = launch.sessionId
    let listed = await link.list()
    if self.run == nil, closed, listed.contains(where: { $0.id == id }) { link.kill(id) }
  }

  /// Publishes what is waiting for the next batch now.
  public func flush() {
    flushCancel?()
    flushCancel = nil
    guard dirty else { return }
    dirty = false
    state = model
  }

  // MARK: - Starting

  /// The state to draw now; what was waiting to be sent is in it.
  private func snapshot() -> GuiState {
    flush()
    return model
  }

  /// A new run starts from an empty chat (the `kept` items or the history come after).
  private func reset() {
    model = GuiState()
    dirty = true
  }

  private func spawn(resume rawResume: String?, kept: [ChatItem]?) async -> GuiOpenResult {
    let resume = rawResume.flatMap { $0.isEmpty ? nil : $0 }
    let run = Run(binary: launch.agent.rawValue)
    self.run = run
    phase = .starting
    run.driver = makeDriver(run, resume: resume)
    // Claude, Codex and Pi do not replay a resumed conversation over the protocol: it comes from the transcript.
    if let kept {
      emit([.reset(kept)], run)
    } else if let resume, proto != .acp, let history = deps.history {
      let items = await history(launch.agent, launch.cwd, resume)
      if self.run === run, let items, !items.isEmpty { emit([.reset(items)], run) }
    }
    let prepared: PreparedLaunch
    do {
      prepared = try await deps.prepare(launch, resume)
    } catch {
      run.exited = true
      settleReady(run)
      if self.run === run { phase = .ended }
      return .failed(reason: (error as? GuiLaunchFailure)?.reason ?? String(describing: error))
    }
    run.binary = prepared.binary
    run.hookless = prepared.synthStatus
    if run.stopped || self.run !== run { return .failed(reason: GuiHostText.closed(deps.lang)) }
    if let link = deps.link?() {
      // As host.ts sends it: the launch env also as `env`, which the daemon lays over the base it strips
      // (buildPtyEnv drops CLAUDE_CODE_ENTRYPOINT and the outer Claude session's variables from the base only).
      let request = HostPipeSpawnRequest(
        id: launch.sessionId, cwd: launch.cwd, agent: launch.agent.rawValue, command: prepared.command,
        args: prepared.args, env: prepared.env, baseEnv: prepared.env)
      let started = await link.spawn(request, handlers: pipeHandlers(run))
      if case .ok = started, run.stopped || self.run !== run {
        link.kill(launch.sessionId)
        return .failed(reason: GuiHostText.closed(deps.lang))
      }
      switch started {
      case .failed(let message): return startFailed(prepared.binary, message, run)
      case .ok(let pid): run.transport = pipeTransport(link, pid: pid, run)
      }
    } else {
      do {
        run.transport = try deps.makeTransport(prepared, launch.cwd, handlers(run))
      } catch {
        return startFailed(prepared.binary, String(describing: error), run)
      }
    }
    run.driver?.start()
    return .ok(snapshot(), exited: false)
  }

  private func startFailed(_ binary: String, _ message: String, _ run: Run) -> GuiOpenResult {
    run.exited = true
    settleReady(run)
    reportEnded(run)
    phase = .ended
    return .failed(reason: GuiHostText.startFailed(binary, message, deps.lang))
  }

  /// Reattaches to the process the pipe host still holds for this session; nil when it holds none.
  private func reattach(_ link: PipeLink) async -> GuiOpenResult? {
    let id = launch.sessionId
    guard await link.list().contains(where: { $0.id == id }), self.run == nil || self.run?.exited == true else {
      return nil
    }
    let run = Run(binary: launch.agent.rawValue)
    self.run = run
    phase = .starting
    // Live lines that arrive before the kept ones are read wait here: what the agent writes during one attach and one
    // transcript read (at most `GuiHistory.readBytes`), not a wait on anything that can last.
    run.early = []
    guard let attach = await link.attach(id, handlers: pipeHandlers(run)) else {
      if self.run === run { self.run = nil }
      return nil
    }
    run.transport = pipeTransport(link, pid: attach.pid, run)
    if run.stopped || self.run !== run {
      if attach.exit == nil { run.transport?.kill() }
      return .failed(reason: GuiHostText.closed(deps.lang))
    }
    run.driver = makeDriver(run, resume: agentSessionId, answered: Set(attach.answered))
    if attach.exit == nil { deps.adopted?(attach.hooks) }
    run.reattached = true
    run.muted = true
    defer { run.muted = false }
    run.replay = []
    for line in attach.lines {
      if let message = Self.message(line) { run.driver?.line(message, replay: true) }
    }
    let replayed = run.replay ?? []
    run.replay = nil
    // What the kept lines no longer hold (truncated, or a conversation resumed before) comes from the transcript.
    let conversation = agentSessionId ?? launch.resumeAgentSessionId
    var history: [ChatItem]?
    if attach.truncated || launch.resumeAgentSessionId != nil, proto != .acp, let conversation, let read = deps.history
    {
      history = await read(launch.agent, launch.cwd, conversation)
      // Stopped (or started anew) while the transcript was read.
      if run.stopped || self.run !== run { return .failed(reason: GuiHostText.closed(deps.lang)) }
    }
    let top = replayed.map(\.index).max() ?? -1
    if let history, history.count > top {
      // The newest transcript items are the ones the kept lines describe: later changes to them land there.
      let offset = history.count - (top + 1)
      emit([.reset(history)], run)
      for i in stride(from: 0, through: top, by: 1) { run.indexes[i] = offset + i }
    } else {
      emit([.items(replayed)], run)
    }
    run.seq = attach.seq
    let early = run.early ?? []
    run.early = nil
    for (line, seq) in early { take(line, seq: seq, run) }
    run.muted = false
    resumeStatus(run)
    if let exit = attach.exit { onExit(exit, run) } else { run.driver?.replayed() }
    return .ok(snapshot(), exited: run.exited)
  }

  /// After a replay: what the session is doing now, as one fresh set of status events.
  private func resumeStatus(_ run: Run) {
    let tracker = GuiStatusTracker()
    _ = tracker.events([.items(model.items.enumerated().map { GuiItemChange(index: $0.offset, item: $0.element) })])
    run.tracker = tracker
    // Claude's hooks carry no context under -p: it comes from here for every protocol.
    if contextSeen { status([.context(context)]) }
    if let workflows { status([.workflows(workflows)]) }
    guard synthStatus(run) else { return }
    var out: [AgentEvent] = []
    if model.busy {
      let user = model.items.last { if case .user = $0 { true } else { false } }
      if case .user(let u)? = user { out += tracker.sent(u.text) } else { out += tracker.sent("") }
      for case .tool(let item) in model.items where item.state == .running {
        out.append(.toolStart(tool: item.name, input: GuiStatus.toolInputOf(item.name, item.arg), agentId: nil))
      }
    }
    out += tracker.events(model.prompts.map { .prompt($0) })
    if let title { out.append(.agentTitle(title: title)) }
    status(out)
  }

  private func makeDriver(_ run: Run, resume: String?, answered: Set<String>? = nil) -> GuiDriver {
    let options = DriverOptions(
      cwd: launch.cwd, resume: resume, model: launch.model.flatMap { $0.isEmpty ? nil : $0 },
      clientVersion: deps.clientVersion, answered: answered?.isEmpty == false ? answered : nil,
      permission: launch.permission, plan: launch.plan,
      launchPermission: GuiAgents.launchPermissionOf(launch.agent), keepImage: deps.keepImage, lang: deps.lang)
    // Drivers hold their IO weakly: the run keeps it.
    let io = RunIO(session: self, run: run)
    run.io = io
    return deps.makeDriver(proto, io, options, deps.schedule)
  }

  private func handlers(_ run: Run) -> GuiTransportHandlers {
    GuiTransportHandlers(
      line: { [weak self, weak run] line in
        guard let self, let run, self.run === run else { return }
        self.take(line, seq: nil, run)
      },
      exit: exitHandler(run))
  }

  private func pipeHandlers(_ run: Run) -> PipeHandlers {
    PipeHandlers(
      line: { [weak self, weak run] line, seq in
        guard let self, let run, self.run === run else { return }
        if run.early != nil {
          run.early?.append((line, seq))
          return
        }
        self.take(line, seq: seq, run)
      },
      exit: exitHandler(run))
  }

  private func exitHandler(_ run: Run) -> @MainActor (GuiProcessExit) -> Void {
    { [weak self, weak run] exit in
      guard let run else { return }
      run.processGone()
      guard let self, self.run === run else { return }
      self.onExit(exit, run)
    }
  }

  private func pipeTransport(_ link: PipeLink, pid: Int, _ run: Run) -> PipeTransport {
    PipeTransport(link: link, id: launch.sessionId, pid: pid, schedule: deps.schedule, onGone: exitHandler(run))
  }

  /// A stdout line as a message; a login shell's rc files may print to stdout before the agent starts.
  private static func message(_ line: String) -> JSONObject? {
    guard line.utf8.first == UInt8(ascii: "{"), case .object(let message)? = OrderedJSON.parse(line) else { return nil }
    return message
  }

  /// `seq`: the line's number from the pipe host; a line at or before the last one handled was replayed already.
  private func take(_ line: String, seq: Int?, _ run: Run) {
    if let seq {
      if seq <= run.seq { return }
      run.seq = seq
    }
    guard let message = Self.message(line) else { return }
    if !run.exited && !dormant { run.driver?.line(message, replay: false) }
  }

  // MARK: - Driver IO

  fileprivate func write(_ message: JSONObject, _ run: Run) -> Bool {
    // `stopped`: a driver's `closed()` fails its pending requests inline, and their callbacks must not reach a run being
    // stopped (in the TS they resume a microtask later, once it is marked exited).
    guard !run.exited, !run.stopped, let transport = run.transport else { return false }
    return transport.write(OrderedJSON.object(message).stringify())
  }

  fileprivate func agentSession(_ id: String, _ run: Run) {
    agentSessionId = id
    if run.replay == nil && (run.ready || proto == .claudeStream) { started(run) }
  }

  fileprivate func turnEnd(_ outcome: TurnOutcome, _ run: Run) {
    // An interrupted Claude turn sends no Stop hook (Claude 2.1.335 under -p): its end comes from here too.
    guard !run.exited, synthStatus(run) || outcome.interrupted == true else { return }
    status(run.tracker.turnEnd(failed: outcome.failed, message: outcome.message))
  }

  fileprivate func workflowsChanged(_ runs: [WorkflowRun]) {
    workflows = runs
    status([.workflows(runs)])
  }

  fileprivate func noReplay(_ run: Run) {
    run.replays = false
    replaysNothing = true
  }

  /// `backgroundWork()` may have changed: the idle timer is looked at again.
  fileprivate func backgroundChanged(_ run: Run) { updateIdle(run) }

  /// The agent named the conversation: the session's title (PRD F2).
  fileprivate func named(_ raw: String) {
    guard let title = AgentTitle.clean(raw), title != self.title else { return }
    self.title = title
    status([.agentTitle(title: title)])
  }

  fileprivate func measured(_ context: ContextUsage?) {
    if contextSeen && context == self.context { return }
    contextSeen = true
    self.context = context
    status([.context(context)])
  }

  fileprivate func image(_ path: String) async -> ImageBlock? { await deps.image(path) }

  private func started(_ run: Run) {
    if let seen = run.statusSessionId, seen == agentSessionId { return }
    run.statusSessionId = agentSessionId
    status(run.tracker.started(agentSessionId))
  }

  fileprivate func becomeReady(_ run: Run) {
    if run.ready || run.exited || run.stopped { return }
    run.ready = true
    settleReady(run)
    phase = .ready
    updateIdle(run)
    started(run)
    // A reattached agent has its picks already.
    if run.reattached, earlyModel == nil {
      sendInitial(run)
      return
    }
    // The agent's last picks go first, so the first message already runs with them.
    run.picked = Task { [weak self] in
      await self?.applyPicks(run)
      self?.sendInitial(run)
    }
  }

  private func sendInitial(_ run: Run) {
    if run.exited { return }
    if let prompt = launch.initialPrompt, !prompt.isEmpty, !run.initialSent, !run.reattached {
      run.initialSent = true
      if !model.busy && model.queued.isEmpty { sendDetached(prompt, [], run) } else { enqueue(prompt, [], run) }
    }
    pump(run)
  }

  /// Figma 65: the effort and 快速 last used with this agent (the launch carries them). Applied once its pickers are in,
  /// before the first message is sent; a value the current model does not offer is left alone.
  private func applyPicks(_ run: Run) async {
    // The model first: the efforts are the model's.
    while let model = earlyModel {
      if let option = self.model.config.first(where: { $0.category == .model }), option.current != model {
        _ = await setConfigNow(option.id, model, run)
      }
      flush()
      if earlyModel == model { earlyModel = nil }
    }
    if run.reattached { return }
    if let effort = launch.effort, !effort.isEmpty,
      let option = model.config.first(where: { $0.category == .thoughtLevel }), option.current != effort,
      option.values.contains(where: { $0.value == effort })
    {
      _ = await setConfigNow(option.id, effort, run)
    }
    if let fast = launch.fast, let option = model.config.first(where: { $0.category == .fast }),
      option.current != (fast ? "on" : "off")
    {
      _ = await setConfigNow(option.id, fast ? "on" : "off", run)
    }
  }

  private func setConfigNow(_ optionId: String, _ value: String, _ run: Run) async -> Bool {
    guard !run.exited, let driver = run.driver else { return false }
    let ok = await driver.setConfig(optionId, value: value)
    restartIdle(run)
    return ok
  }

  private func synthStatus(_ run: Run) -> Bool { proto != .claudeStream || run.hookless }

  private func status(_ events: [AgentEvent]) {
    if !events.isEmpty && !muted { deps.status(events) }
  }

  // MARK: - Events

  /// Driver events: indexes mapped, folded into the state, queued for the next batch, status derived.
  fileprivate func emit(_ events: [GuiEvent], _ run: Run) {
    var out: [GuiEvent] = []
    for event in events {
      if case .items(let changes) = event, run.replay != nil {
        run.replay?.append(contentsOf: changes)
        continue
      }
      if case .items(let changes) = event {
        // One change at a time: a new index is the next free one only after the one before it landed.
        var mapped: [GuiItemChange] = []
        for c in changes {
          let change = GuiItemChange(index: indexOf(c.index, run), item: c.item)
          model.apply(.items([change]))
          mapped.append(change)
        }
        out.append(.items(mapped))
        continue
      }
      // Later driver items follow a history put in with `reset`.
      if case .reset = event { run.indexes.removeAll() }
      // A turn's start, once, here: every view of the session counts from it (Figma 91).
      var stamped = event
      if case .busy(true, nil) = event, !model.busy { stamped = .busy(true, at: deps.now()) }
      model.apply(stamped)
      out.append(stamped)
    }
    updateIdle(run)
    if out.isEmpty { return }
    reportPrompts()
    if synthStatus(run) { status(run.tracker.events(out)) }
    queueFlush()
    if out.contains(where: { if case .busy(false, _) = $0 { true } else { false } }) { pump(run) }
  }

  private func indexOf(_ driverIndex: Int, _ run: Run) -> Int {
    if let index = run.indexes[driverIndex] { return index }
    let index = model.items.count
    run.indexes[driverIndex] = index
    return index
  }

  /// The open prompts, when they changed.
  private func reportPrompts() {
    guard let prompts = deps.prompts, model.prompts != reportedPrompts else { return }
    reportedPrompts = model.prompts
    prompts(model.prompts)
  }

  private func queueFlush() {
    dirty = true
    guard flushCancel == nil else { return }
    flushCancel = deps.schedule(deps.batchMs) { [weak self] in
      self?.flushCancel = nil
      self?.flush()
    }
  }

  // MARK: - Turns and the queue

  private func sendNow(_ text: String, _ attachments: [String], _ run: Run) async -> Bool {
    beginTurn(text, run)
    return await deliver(text, attachments, run)
  }

  /// `sendNow` without waiting for the driver.
  private func sendDetached(_ text: String, _ attachments: [String], _ run: Run) {
    beginTurn(text, run)
    Task { [weak self] in _ = await self?.deliver(text, attachments, run) }
  }

  private func beginTurn(_ text: String, _ run: Run) {
    emit([.busy(true, at: nil)], run)
    if synthStatus(run) { status(run.tracker.sent(text)) }
  }

  private func deliver(_ text: String, _ attachments: [String], _ run: Run) async -> Bool {
    let ok = await run.driver?.send(text, attachments: attachments) ?? false
    if !ok && !run.exited && self.run === run { emit([.busy(false, at: nil)], run) }
    return ok
  }

  private func enqueue(_ text: String, _ attachments: [String], _ run: Run) {
    run.queuedSeq += 1
    let id = "q\(run.queuedSeq)"
    if !attachments.isEmpty { run.attachments[id] = attachments }
    emit([.queued(model.queued + [GuiQueued(id: id, text: text)])], run)
  }

  /// The next queued message, once the turn is over.
  private func pump(_ run: Run) {
    guard run.ready, !run.exited, !model.busy, let next = model.queued.first else { return }
    let attachments = run.attachments.removeValue(forKey: next.id) ?? []
    emit([.queued(Array(model.queued.dropFirst()))], run)
    sendDetached(next.text, attachments, run)
  }

  // MARK: - Readiness and idle release

  /// True once the agent's handshake is done; false when the run ended before.
  private func whenReady(_ run: Run) async -> Bool {
    if run.ready { return !run.exited }
    if run.exited { return false }
    return await withCheckedContinuation { run.readyWaiters.append($0) }
  }

  private func settleReady(_ run: Run) {
    let ok = run.ready && !run.exited
    let waiters = run.readyWaiters
    run.readyWaiters = []
    for waiter in waiters { waiter.resume(returning: ok) }
  }

  /// Nothing for the agent to do now: no turn, nothing waiting on the user or queued, no background task.
  private func isIdle(_ run: Run) -> Bool {
    run.ready && !run.exited && !run.stopped && !model.busy && model.prompts.isEmpty && model.queued.isEmpty
      && run.driver?.backgroundWork() != true
  }

  /// Arms the release timer when the session became idle, clears it when it stopped being so; a running timer is kept.
  private func updateIdle(_ run: Run) {
    guard isIdle(run) else {
      run.cancelIdle()
      return
    }
    guard run.idleCancel == nil else { return }
    run.idleCancel = deps.schedule(deps.idleReleaseMs) { [weak self, weak run] in
      guard let self, let run else { return }
      run.idleCancel = nil
      self.releaseIdle(run)
    }
  }

  /// The user did something with the agent: the idle period starts over.
  private func restartIdle(_ run: Run) {
    run.cancelIdle()
    updateIdle(run)
  }

  /// Kills the idle agent and keeps the session: its exit is ignored (`stopped`), nothing is reported as ended and no
  /// failure is shown, the state stays. The next send or picker change wakes it.
  private func releaseIdle(_ run: Run) {
    guard self.run === run, isIdle(run) else { return }
    dormant = true
    phase = .released
    run.stopped = true
    flush()
    run.closeDriver()
    deps.released?()
    run.transport?.kill()
  }

  /// Returns once the released agent's process is gone (at most `capMs`): `claude -p` runs its SessionEnd hook after
  /// SIGTERM and before it exits, so a wake that registers the session again earlier would see that hook end it.
  private func processGone(_ run: Run, capMs: Int = GuiSession.processGoneCapMs) async {
    guard run.transport != nil, !run.gone else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let id = run.addGoneWaiter(continuation)
      _ = deps.schedule(capMs) { [weak run] in run?.resumeGoneWaiter(id) }
    }
  }

  private enum Wake {
    case ok
    case failed(String)
  }

  /// Ready for an action that needs the agent: a released one (PRD F23) is first restarted on its conversation with
  /// the permission and 计划 it had. A failed wake is a failed start: the failure is in the chat and the session ended.
  private func awake() async -> Wake {
    guard dormant else { return .ok }
    if let wakeTask { return await wakeTask.value }
    let task = Task { [weak self] () -> Wake in
      guard let self else { return .failed("") }
      let result = await self.wake()
      self.wakeTask = nil
      return result
    }
    wakeTask = task
    return await task.value
  }

  private func wake() async -> Wake {
    guard let old = run else { return .failed(GuiHostText.closed(deps.lang)) }
    await processGone(old)
    // Closed while waiting for the old process: nothing to start.
    if closed || self.run !== old || !dormant { return .failed(GuiHostText.closed(deps.lang)) }
    // The conversation the chat holds goes on drawn; an ACP agent replays it over its protocol instead.
    let kept = proto == .acp && old.replays ? [] : model.items
    // The permission and 计划 the pickers show now, not the ones it was launched with.
    let picks = GuiChat.picksOf(model.config)
    var next = launch
    if let permission = picks.permission { next.permission = permission }
    if let plan = picks.plan { next.plan = plan }
    guard case .failed(let reason) = await restart(next, kept: kept, quiet: true) else { return .ok }
    if closed { return .failed(reason) }
    // The session stays, ended, so the chat shows why and a later `start` starts a new process.
    if let run { abort(reason, run) }
    return .failed(reason)
  }

  /// Restarts the agent on its conversation with another launch-argument permission or 计划 (Figma 56, Grok), or
  /// another model or thinking level (Pi): not while a turn runs or something waits. An ACP agent replays the
  /// conversation (`session/load`); Pi does not, so what is drawn stays.
  fileprivate func relaunch(_ change: RelaunchChange, _ run: Run) async -> Bool {
    guard !run.exited, agentSessionId != nil, !closed else { return false }
    guard !model.busy, model.prompts.isEmpty, model.queued.isEmpty else { return false }
    let kept = proto == .piRpc || !run.replays ? model.items : []
    var next = launch
    next.permission = change.permission
    next.plan = change.plan
    let result = await restart(next, kept: kept, quiet: false)
    guard case .failed(let reason) = result else { return true }
    if !closed, let current = self.run {
      // The chat was cleared for the replay (or kept, Pi): say why nothing more comes.
      emit([.failure(reason)], current)
      flush()
      phase = .ended
    }
    return false
  }

  /// Replaces the current run with one that starts the agent on the same conversation (the model, effort and 快速 now
  /// chosen; `next` otherwise). `quiet`: a wake, so the old run is not reported as ended.
  private func restart(_ next: GuiLaunch, kept: [ChatItem], quiet: Bool) async -> GuiOpenResult {
    guard let old = run else { return .failed(reason: GuiHostText.closed(deps.lang)) }
    var next = withCurrentPicks(next)
    if let id = agentSessionId { next.resumeAgentSessionId = id }
    // Pi restarts to take a model picked early, before the first message went: the new run sends it.
    if old.initialSent || old.reattached { next.initialPrompt = nil }
    next.resumeAt = nil
    stopRun(old, replaced: quiet)
    launch = next
    reset()
    return await spawn(resume: agentSessionId, kept: kept)
  }

  // MARK: - Editing

  /// Nothing runs or waits on the user, so the agent may restart elsewhere in its conversation.
  private var canRestart: Bool { !model.busy && model.prompts.isEmpty && model.queued.isEmpty }

  private func userIndex(_ messageId: String) -> Int? {
    model.items.firstIndex { if case .user(let u) = $0 { u.id == messageId } else { false } }
  }

  /// Where the conversation resumes to restart before `messageId`: a new conversation while it has no id yet.
  private func resumePoint(_ messageId: String) async -> ClaudeResumePoint {
    guard let id = agentSessionId else { return .newConversation }
    return await deps.resumePoint?(launch.agent, launch.cwd, id, messageId) ?? .unknown
  }

  /// Why the conversation cannot restart before `messageId` now (`restartBefore`'s checks); nil when it can.
  private func restartBlocked(_ messageId: String) async -> String? {
    guard let run, !run.exited, !closed, GuiChat.guiCanEdit(launch.agent.rawValue) else {
      return GuiHostText.cantEdit(deps.lang)
    }
    if !canRestart { return GuiHostText.stopFirst(deps.lang) }
    if userIndex(messageId) == nil { return GuiHostText.noMessage(deps.lang) }
    if case .unknown = await resumePoint(messageId) { return GuiHostText.notInTranscript(deps.lang) }
    return nil
  }

  /// Restarts the agent on the conversation before the prompt `messageId`, sending `text` first when there is one.
  private func restartBefore(_ messageId: String, text: String?) async -> GuiOpenResult {
    guard let old = run, !old.exited, !closed, GuiChat.guiCanEdit(launch.agent.rawValue) else {
      return .failed(reason: GuiHostText.cantEdit(deps.lang))
    }
    if !canRestart { return .failed(reason: GuiHostText.stopFirst(deps.lang)) }
    guard userIndex(messageId) != nil else { return .failed(reason: GuiHostText.noMessage(deps.lang)) }
    let at = await resumePoint(messageId)
    if case .unknown = at { return .failed(reason: GuiHostText.notInTranscript(deps.lang)) }
    // A turn started or the session changed while the transcript was read.
    guard self.run === old, !old.exited, !closed, canRestart, let index = userIndex(messageId) else {
      return .failed(reason: GuiHostText.stopFirst(deps.lang))
    }
    var next = withCurrentPicks(launch)
    next.initialPrompt = text
    next.resumeAgentSessionId = nil
    next.resumeAt = nil
    if case .message(let message) = at, let id = agentSessionId {
      next.resumeAgentSessionId = id
      next.resumeAt = message
    }
    let kept = Array(model.items[..<index])
    stopRun(old, replaced: false)
    // The shorter conversation's context is not known until its next reply.
    contextSeen = false
    measured(nil)
    launch = next
    agentSessionId = next.resumeAgentSessionId
    reset()
    return await spawn(resume: agentSessionId, kept: kept)
  }

  /// `launch` with the model, effort and 快速 the pickers show now.
  private func withCurrentPicks(_ launch: GuiLaunch) -> GuiLaunch {
    var next = launch
    func now(_ category: GuiConfigOption.Category) -> String? {
      model.config.first { $0.category == category }?.current.nilIfEmpty
    }
    if let model = now(.model) { next.model = model }
    if let effort = now(.thoughtLevel) { next.effort = effort }
    if let fast = now(.fast) { next.fast = fast == "on" }
    return next
  }

  // MARK: - Ending

  /// A wake could not start the agent: the same end a failed start has, with the failure shown above the composer.
  private func abort(_ reason: String, _ run: Run) {
    run.stopped = true
    run.exited = true
    reportEnded(run)
    settleReady(run)
    emit([.live(nil), .busy(false, at: nil), .failure(reason)], run)
    flush()
    phase = .ended
  }

  fileprivate func fail(_ reason: String, _ run: Run) {
    // A stopped run's driver fails its pending handshake on `closed()`: that is the stop, not a failed start.
    if run.exited || run.stopped { return }
    run.stopped = true
    run.transport?.kill()
    finish(reason, run)
  }

  private func onExit(_ exit: GuiProcessExit, _ run: Run) {
    if run.stopped || run.exited { return }
    finish(GuiLaunchCommand.exitReason(exit, binary: run.binary, lang: deps.lang), run)
  }

  private func finish(_ reason: String, _ run: Run) {
    run.exited = true
    settleReady(run)
    run.closeDriver()
    emit([.live(nil), .busy(false, at: nil), .failure(reason)], run)
    status(run.tracker.exit())
    flush()
    reportEnded(run)
    phase = .ended
  }

  /// Tells `deps.ended` once per run, however many ways it has of ending.
  private func reportEnded(_ run: Run) {
    if run.endedReported { return }
    run.endedReported = true
    deps.ended?()
  }

  /// `replaced`: a new run takes this one's place at once (a wake), so it is not reported as ended.
  private func stopRun(_ run: Run, replaced: Bool) {
    if run.stopped && !dormant { return }
    // A released agent's process and driver are gone already.
    let released = dormant
    dormant = false
    run.stopped = true
    run.cancelIdle()
    if !released {
      run.closeDriver()
      run.transport?.kill()
    }
    if !run.exited {
      run.exited = true
      settleReady(run)
      // Nothing waits on a session that is gone (a stop sends no events of its own).
      if deps.prompts != nil && !model.prompts.isEmpty {
        model.prompts = []
        dirty = true
        reportPrompts()
      }
      if !replaced { reportEnded(run) }
    }
  }
}

/// One process of a session and what belongs to it alone (a TS `GuiSession` instance's per-process fields).
@MainActor
private final class Run {
  /// Dropped once the process is gone, stopped or released (`closeDriver`).
  var driver: GuiDriver?
  /// The driver's IO, kept here: drivers hold it weakly.
  var io: RunIO?
  var transport: GuiTransport?
  var binary: String
  var exited = false
  /// Its exit is not a failure (stopped, released, failed by the driver).
  var stopped = false
  var ready = false
  var endedReported = false
  var readyWaiters: [CheckedContinuation<Bool, Never>] = []
  var tracker = GuiStatusTracker()
  /// The driver's item indexes → indexes in the state (history from a transcript sits before them).
  var indexes: [Int: Int] = [:]
  var attachments: [String: [String]] = [:]
  var queuedSeq = 0
  /// Settles once the launch's picks are applied after the handshake; a message sent while starting waits for it.
  var picked: Task<Void, Never>?
  var initialSent = false
  var statusSessionId: String?
  /// False once its agent continued the conversation without replaying it (`session/resume`).
  var replays = true
  /// A Claude process whose hooks do not reach the app (PreparedLaunch.synthStatus).
  var hookless = false
  /// Status waits while this run's kept lines are folded in.
  var muted = false
  /// Reattached to a process that kept running: its first message went long ago, its picks are applied.
  var reattached = false
  /// While the kept lines of a reattach are read back: the driver's item changes wait here.
  var replay: [GuiItemChange]?
  /// Live lines that arrive before the kept ones are read; and the last line number handled.
  var early: [(line: String, seq: Int)]?
  var seq = 0
  var idleCancel: (@MainActor () -> Void)?
  /// The process has exited.
  private(set) var gone = false
  private var goneWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
  private var nextWaiter = 0

  init(binary: String) { self.binary = binary }

  /// Tells the driver its process is gone and lets go of it.
  func closeDriver() {
    driver?.closed()
    driver = nil
  }

  func cancelIdle() {
    idleCancel?()
    idleCancel = nil
  }

  func addGoneWaiter(_ continuation: CheckedContinuation<Void, Never>) -> Int {
    nextWaiter += 1
    goneWaiters[nextWaiter] = continuation
    return nextWaiter
  }

  func resumeGoneWaiter(_ id: Int) { goneWaiters.removeValue(forKey: id)?.resume() }

  func processGone() {
    gone = true
    let waiters = goneWaiters.values
    goneWaiters = [:]
    for waiter in waiters { waiter.resume() }
  }
}

/// The DriverIO of one run: inert once another run took its place.
@MainActor
private final class RunIO: DriverIO {
  private weak var session: GuiSession?
  private weak var run: Run?

  init(session: GuiSession, run: Run) {
    self.session = session
    self.run = run
  }

  private var live: (GuiSession, Run)? {
    guard let session, let run, session.run === run else { return nil }
    return (session, run)
  }

  func write(_ message: JSONObject) -> Bool {
    guard let (session, run) = live else { return false }
    return session.write(message, run)
  }
  func emit(_ events: [GuiEvent]) {
    guard let (session, run) = live else { return }
    session.emit(events, run)
  }
  func ready() {
    guard let (session, run) = live else { return }
    session.becomeReady(run)
  }
  func agentSession(_ id: String) {
    guard let (session, run) = live else { return }
    session.agentSession(id, run)
  }
  func title(_ title: String) { live?.0.named(title) }
  func context(_ context: ContextUsage?) { live?.0.measured(context) }
  func workflows(_ runs: [WorkflowRun]) { live?.0.workflowsChanged(runs) }
  func noReplay() {
    guard let (session, run) = live else { return }
    session.noReplay(run)
  }
  func backgroundChanged() {
    guard let (session, run) = live else { return }
    session.backgroundChanged(run)
  }
  func turnEnd(_ outcome: TurnOutcome) {
    guard let (session, run) = live else { return }
    session.turnEnd(outcome, run)
  }
  func fail(_ reason: String) {
    guard let (session, run) = live else { return }
    session.fail(reason, run)
  }
  func image(_ path: String) async -> ImageBlock? { await session?.image(path) }
  func relaunch(_ change: RelaunchChange) async -> Bool {
    guard let (session, run) = live else { return false }
    return await session.relaunch(change, run)
  }
}

extension String {
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
