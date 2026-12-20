// Dispatch while no app is attached (docs/prd/2026-12-20-design-dispatch-in-daemon.md P2a): the daemon hosts
// WaviCore's DispatchEngine over the workspace as the app last saved it, answers `wavi` requests on the profile's
// request folders, turns journaled hooks and PTY exits into session states, and delivers a child's report into its
// dispatcher (Claude inbox, Codex queue, Pi inbox, or typing into its PTY). Starting sessions, the task board, the
// browser and scheduled tasks need the app: they answer that they do. When an app connects the daemon stops hosting,
// writes what the engine held to dispatch/daemon-state.json for the app to merge, and stops its request server.
import Foundation
import WaviCore
import WaviKit

enum DaemonDispatchOwner: Hashable, Sendable { case daemon }

/// What the daemon gives the dispatch host from its PTY side (the host, faked by tests).
@MainActor
struct DaemonDispatchIO {
  /// The session's visible text (escape sequences stripped).
  var screen: (String) -> String = { _ in "" }
  /// The session's visible screen rows (no scrollback, soft wraps not joined).
  var rows: (String) -> [String] = { _ in [] }
  /// The cursor's cell position on the visible screen, nil when unknown.
  var cursor: (String) -> (x: Int, y: Int)? = { _ in nil }
  /// Types bytes into the session's PTY; false when it is not running.
  var write: (String, String) -> Bool = { _, _ in false }
  /// Whether the session's PTY process runs now.
  var live: (String) -> Bool = { _ in false }
}

enum DaemonDispatchText {
  static let startNeedsApp =
    "Wavi is closed: starting a session needs the Wavi app open. Ask the user to open Wavi, then run it again."

  static func appNeeded(_ what: String) -> String {
    "Wavi is closed: \(what) needs the Wavi app open. Ask the user to open Wavi, then run it again."
  }
}

@MainActor
final class DaemonDispatchHost {
  private let userData: String
  private let io: DaemonDispatchIO
  private let directory: DaemonDispatchDirectory
  private var status: DaemonDispatchStatus?
  private var engine: DispatchEngine?
  private var service: DispatchService<DaemonDispatchOwner>?
  private let sendQueue = SendQueue()
  private(set) var hosting = false
  /// Called whenever dispatch work may have changed (a report queued, delivered or held): the daemon rechecks idle.
  var onActivity: () -> Void = {}

  private let statePath: String
  private let statusPath: String
  private let settingsPath: String
  /// Held items keep the daemon up for a day after the newest one; then they stay saved for the app.
  private static let heldGraceMs: Double = 24 * 60 * 60 * 1000
  private var heldSince: Double?
  private var lastHeld: [String: [HeldItem]] = [:]

  init(userData: String, io: DaemonDispatchIO) {
    self.userData = userData
    self.io = io
    statePath = DaemonDispatchState.path(userData: userData)
    statusPath = userData + "/session-status.json"
    settingsPath = userData + "/settings.json"
    directory = DaemonDispatchDirectory(
      path: userData + "/workspace.json", statePath: statePath, onPersist: {})
  }

  /// Starts hosting synchronously: reads workspace.json fresh (the app saves it before quitting), restores from it
  /// unless daemon-state.json is newer, and is ready for a hook or `wavi` request right after the app disconnects.
  func startImmediately() {
    guard !hosting else { return }
    directory.reload()
    let sessions = directory.sessions()
    let sessionIds = Set(sessions.map(\.id))
    let workspaceMs = DaemonDispatchDirectory.modificationMs(directory.path)
    let stateMs = DaemonDispatchDirectory.modificationMs(statePath)
    let useDaemonState = stateMs != nil && (workspaceMs == nil || stateMs! > workspaceMs!)
    let restored = useDaemonState ? DaemonDispatchState.read(path: statePath, sessions: sessionIds) : nil
    directory.restoredSaved = useDaemonState ? restored?.saved : directory.workspace?.dispatch
    directory.makeState = { DaemonDispatchState(saved: $0) }
    directory.onPersist = { [weak self] in self?.onActivity() }

    let status = DaemonDispatchStatus(
      kind: { [weak directory] id in directory?.session(id)?.kind },
      lang: { [weak self] in self?.currentLang ?? .en },
      now: { WallClock.milliseconds() }, statusPath: statusPath)
    status.loadSaved()
    status.seedCurrent(sessions)

    let cli = Self.cliCommand()
    let settingsPath = self.settingsPath
    let service = DispatchService<DaemonDispatchOwner>(
      options: DispatchService<DaemonDispatchOwner>.Options(
        userData: userData, cliCommand: cli ?? [], cliEnv: [],
        toolsOn: { Self.toolsOn(at: settingsPath) },
        loginPath: { await LoginPath.once() }, writeWrapper: cli != nil),
      ownerOf: { _ in .daemon },
      send: { [weak self] owner, request in
        Task { @MainActor in await self?.answer(owner: owner, request: request) }
      })
    let deliverer = DaemonDispatchDeliverer(
      directory: directory, io: io, queue: sendQueue,
      channel: { [weak service] raw in
        guard let service else { return .failed }
        return await service.deliver(raw, from: .daemon)
      },
      lang: { [weak self] in self?.currentLang ?? .en })
    let clock = DaemonClock()
    let engine = DispatchEngine(
      directory: directory, status: status, starter: DaemonDispatchStarter(), deliverer: deliverer,
      approver: DaemonDispatchApprover(), taskBoard: DaemonDispatchTaskBoard(),
      appCommands: DaemonDispatchAppCommands(), clock: clock,
      lang: { [weak self] in self?.currentLang ?? .en },
      toolsOn: { Self.toolsOn(at: settingsPath) },
      autoApprove: { false })

    status.onChange = { [weak engine] id, previous, next, signal in
      _ = engine?.changed(id, previous, next, signal)
    }
    directory.makeState = { [weak self, weak engine, weak service] saved in
      self?.noteHeld()
      var state = engine?.daemonState() ?? DaemonDispatchState(saved: saved)
      state.saved = saved
      state.piMessages = service?.piInbox.pending() ?? [:]
      state.heldSince = engine?.hasPendingHeld == true ? self?.heldSince : nil
      return state
    }

    self.status = status
    self.service = service
    self.engine = engine
    hosting = true
    engine.restore()
    if let restored {
      engine.restoreExtras(
        tells: restored.tells, handoffs: restored.handoffs, messages: restored.messages, hookAt: restored.hookAt,
        reportedChildren: restored.reportedChildren)
    }
    lastHeld = engine.held
    if engine.hasPendingHeld {
      let sourceMs = useDaemonState ? stateMs : workspaceMs
      heldSince = restored?.heldSince ?? sourceMs ?? WallClock.milliseconds()
    } else {
      heldSince = nil
    }
    do {
      try service.start()
    } catch {
      log("dispatch: could not start the request server: \(error)")
    }
    onActivity()
  }

  /// Stops hosting: the app's hello is about to be answered. Writes the engine's state for the app to merge, flushes
  /// the session statuses it kept, and stops answering `wavi` requests so the app's own server takes them.
  func stop() {
    guard hosting else { return }
    hosting = false
    noteHeld()
    if let engine {
      var state = engine.daemonState()
      state.piMessages = service?.piInbox.pending() ?? [:]
      state.heldSince = engine.hasPendingHeld ? heldSince : nil
      do {
        try state.write(to: statePath)
      } catch {
        log("dispatch: could not write daemon-state.json: \(error)")
      }
    } else {
      let empty = DaemonDispatchState(saved: nil)
      try? empty.write(to: statePath)
    }
    status?.saveNow()
    service?.stop()
    service = nil
    engine = nil
    status = nil
    lastHeld = [:]
    heldSince = nil
    directory.restoredSaved = nil
    directory.makeState = { DaemonDispatchState(saved: $0) }
    directory.onPersist = {}
    onActivity()
  }

  /// The daemon's idle exit waits while a report is queued, or while held items are less than a day old; after that
  /// the items stay persisted for the app and the daemon may exit.
  var keepsDaemonUp: Bool {
    guard hosting else { return false }
    if engine?.hasPendingReports == true { return true }
    guard engine?.hasPendingHeld == true else { return false }
    noteHeld()
    guard let heldSince else { return true }
    return WallClock.milliseconds() - heldSince < Self.heldGraceMs
  }

  private func noteHeld() {
    guard let engine else { return }
    let current = engine.held
    guard current != lastHeld else { return }
    lastHeld = current
    heldSince = current.isEmpty ? nil : WallClock.milliseconds()
  }

  // MARK: - Requests

  private func answer(owner: DaemonDispatchOwner, request: DispatchRequest) async {
    let service = self.service
    let engine = self.engine
    guard let service else { return }
    let result: WaviResult
    if let engine {
      directory.reloadIfChanged()
      result = await engine.answer(request)
    } else {
      result = .fail(.waviUnavailable, "Wavi is closed: the Wavi app took over dispatch.")
    }
    service.broker.answer(owner: owner, callId: request.callId, result: result)
    if hosting { onActivity() }
  }

  // MARK: - Hooks and process exits

  /// A hook the daemon got while no app streams the session. Returns the hook's answer when dispatch itself answers
  /// it (the Pi extension's `WaviMessages`); nil to let the daemon journal it and answer empty.
  func handleHook(_ request: HookRequest, payload: OrderedJSON, at: Double) -> String? {
    guard hosting, let service else { return nil }
    directory.reloadIfChanged()
    engine?.recordDaemonHook(request.sessionId, at: at)
    if request.event == "WaviInbox" {
      _ = service.hookEvent(request.event, agent: request.agent, sessionId: request.sessionId, payload: payload)
      return ""
    }
    if request.event == "WaviMessages" {
      return service.hookEvent(request.event, agent: request.agent, sessionId: request.sessionId, payload: payload)
    }
    if request.event.hasPrefix("Wavi") { return "" }
    guard let status else { return nil }
    status.handleHook(
      sessionId: request.sessionId, agent: request.agent, event: request.event, payload: payload, at: at)
    onActivity()
    return nil
  }

  /// A PTY or GUI pipe process ended while the daemon hosts dispatch.
  func ptyExited(_ id: String, code: Int) {
    guard hosting, let status else { return }
    status.handleExit(id, code: code, at: epochMs())
    onActivity()
  }

  // MARK: - Settings and language

  private var settings: AppSettings { Self.settings(at: settingsPath) }

  private nonisolated static func settings(at path: String) -> AppSettings {
    guard let text = try? AtomicFile.read(path), let raw = OrderedJSON.parse(text) else {
      return .defaults
    }
    return AppSettings.sanitize(raw)
  }

  private nonisolated static func toolsOn(at path: String) -> Bool {
    settings(at: path).dispatch.tools
  }

  private var currentLang: Lang {
    Lang.resolve(settings.appearance.language, preferred: AppLanguage.systemLanguages()())
  }

  /// `WaviCli` beside the daemon (the app embeds both in Contents/MacOS); nil in a test without one.
  private static func cliCommand() -> [String]? {
    let executable = (CommandLine.arguments.first ?? "") as NSString
    guard executable.length > 0 else { return nil }
    let candidate = (executable.deletingLastPathComponent as NSString).appendingPathComponent("WaviCli")
    return FileManager.default.isExecutableFile(atPath: candidate) ? [candidate] : nil
  }
}

// MARK: - Directory

/// workspace.json as src/main/workspace-file-store.ts keeps it, read-only for the daemon.
@MainActor
final class DaemonDispatchDirectory: DispatchDirectory {
  private struct Stamp: Equatable {
    var modifiedSec: Int64
    var modifiedNsec: Int64
    var size: Int64
  }

  let path: String
  private let statePath: String
  private var file: WorkspaceFile?
  private var stamp: Stamp?
  private var loaded = false
  var restoredSaved: SavedDispatch?
  /// Builds the full daemon state from the saved dispatch the engine just persisted (messages, Pi inbox, handled keys).
  var makeState: (SavedDispatch?) -> DaemonDispatchState = { DaemonDispatchState(saved: $0) }
  var onPersist: () -> Void = {}

  init(path: String, statePath: String, onPersist: @escaping () -> Void) {
    self.path = path
    self.statePath = statePath
    self.onPersist = onPersist
  }

  var workspace: WorkspaceFile? { file }

  /// Reads workspace.json synchronously.
  func reload() {
    file = WorkspaceFileStore.read(path: path)
    stamp = Self.stamp(of: path)
    loaded = true
  }

  /// Reads workspace.json when its modification time or size changed.
  func reloadIfChanged() {
    let current = Self.stamp(of: path)
    guard !loaded || current != stamp else { return }
    reload()
  }

  private static func stamp(of path: String) -> Stamp? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return Stamp(
      modifiedSec: Int64(info.st_mtimespec.tv_sec), modifiedNsec: Int64(info.st_mtimespec.tv_nsec),
      size: Int64(info.st_size))
  }

  static func modificationMs(_ path: String) -> Double? {
    guard let stamp = stamp(of: path) else { return nil }
    return Double(stamp.modifiedSec) * 1000 + Double(stamp.modifiedNsec) / 1_000_000
  }

  func session(_ id: String) -> PersistedSession? { file?.sessions.first { $0.id == id } }
  func worktree(of id: String) -> PersistedWorktree? {
    session(id).flatMap { session in file?.worktrees.first { $0.id == session.worktreeId } }
  }
  func sessions() -> [PersistedSession] { file?.sessions ?? [] }
  func projects() -> [Project] { file?.projects ?? [] }
  func worktrees() -> [PersistedWorktree] { file?.worktrees ?? [] }
  func leader(of project: String) -> String? { file?.leaderSessions[project] }

  func adoptSession(_ child: String, under parent: String, task: String) {
    // Needs the app: the daemon never writes workspace.json.
  }

  func savedDispatch() -> SavedDispatch? { restoredSaved }
  func saveDispatch(_ saved: SavedDispatch?) {
    restoredSaved = saved
    let state = makeState(saved)
    do {
      try state.write(to: statePath)
    } catch {
      log("dispatch: could not write daemon-state.json: \(error)")
    }
    onPersist()
  }
}

// MARK: - Status

/// SessionState per session from the hooks the daemon journals and PTY exits, starting from the app's saved
/// session-status.json; the status file is kept up to date so the app restores it when it connects. No title, OSC or
/// screen signals here: coarser than the app.
@MainActor
final class DaemonDispatchStatus: DispatchStatusSource {
  private let kind: (String) -> AgentKind?
  private let lang: () -> Lang
  private let now: () -> Double
  private let statusPath: String
  private var states: [String: SessionState] = [:]
  private var saved: [String: SavedSessionStatus] = [:]
  private var dirty = false
  var onChange: ((String, SessionState, SessionState, Signal) -> Void)?

  init(
    kind: @escaping (String) -> AgentKind?, lang: @escaping () -> Lang, now: @escaping () -> Double, statusPath: String
  ) {
    self.kind = kind
    self.lang = lang
    self.now = now
    self.statusPath = statusPath
  }

  func loadSaved() {
    guard let data = FileManager.default.contents(atPath: statusPath),
      let kept = try? JSONDecoder().decode([String: SavedSessionStatus].self, from: data)
    else { return }
    saved = kept
    dirty = false
  }

  func seedCurrent(_ sessions: [PersistedSession]) {
    let at = now()
    for session in sessions {
      _ = ensureState(session.id, agent: session.kind.agent?.rawValue, at: at)
    }
  }

  func state(_ id: String) -> SessionState? {
    if let state = states[id] { return state }
    return ensureState(id, agent: nil, at: now())
  }

  private func ensureState(_ id: String, agent: String?, at: Double) -> SessionState? {
    if let existing = states[id] { return existing }
    let resolved: AgentKind
    if let found = kind(id) {
      resolved = found
    } else if let agent, let cli = CliAgent(rawValue: agent) {
      resolved = .agent(cli)
    } else {
      return nil
    }
    guard resolved != .shell else { return nil }
    var base = SessionState(kind: resolved, now: at, options: SessionState.Options(phase: .ready))
    if let kept = saved[id] {
      base = kept.restore(into: base, now: at)
    }
    states[id] = base
    return base
  }

  func handleHook(sessionId: String, agent: String, event: String, payload: OrderedJSON, at: Double) {
    guard let hookAgent = HookAgent(rawValue: agent) else { return }
    let rule = SessionMeta.autoCompactRuleFromEnv(AppEnvironment.current())
    let normalized = HookNormalize.normalizeHook(
      hookAgent, event, JSONValue(payload), at: at, rule: rule, lang: lang())
    for item in normalized.events {
      apply(.event(item), to: sessionId, agent: agent, at: at)
    }
    if let settings = HookNormalize.agentSettings(hookAgent, event, JSONValue(payload)) {
      apply(.event(settings), to: sessionId, agent: agent, at: at)
    }
  }

  func handleExit(_ id: String, code: Int, at: Double) {
    apply(.ptyExit(code: code), to: id, agent: nil, at: at)
  }

  private func apply(_ signal: Signal, to id: String, agent: String?, at: Double) {
    guard var previous = ensureState(id, agent: agent, at: at) else { return }
    // A Stop that arrives while the saved state was idle (the app closed between turns and no PromptSubmit was
    // journaled) still ended a turn: the reducer sees it running first, so the dispatcher gets its report.
    if case .event(.stop) = signal, previous.phase != .exited, previous.phase != .notStarted,
      previous.status != .running, previous.status != .needsYou
    {
      let wake = Signal.event(.promptSubmit(prompt: ""))
      let woke = SessionStateMachine.reduce(previous, wake, now: at, lang: lang())
      if woke != previous {
        states[id] = woke
        onChange?(id, previous, woke, wake)
        previous = woke
      }
    }
    let next = SessionStateMachine.reduce(previous, signal, now: at, lang: lang())
    guard next != previous else { return }
    states[id] = next
    dirty = true
    onChange?(id, previous, next, signal)
    writeSaved()
  }

  func reopenFinish(_ id: String) {
    guard var state = states[id], state.status == .idle else { return }
    state.status = .doneUnread
    states[id] = state
    dirty = true
    writeSaved()
  }

  func saveNow() {
    guard dirty else { return }
    writeSaved()
  }

  private func writeSaved() {
    let at = now()
    var out = saved
    for (id, state) in states {
      if state.phase == .notStarted { continue }
      if let keep = SavedSessionStatus.of(state, now: at) {
        out[id] = keep
      } else {
        out[id] = nil
      }
    }
    saved = out
    dirty = false
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    do {
      guard let text = String(data: try encoder.encode(out), encoding: .utf8) else { return }
      try AtomicFile.writePrivate(text, to: statusPath)
    } catch {
      log("dispatch: could not write session-status.json: \(error)")
    }
  }
}

// MARK: - Starter, deliverer, approver, task board, app commands, clock

@MainActor
final class DaemonDispatchStarter: DispatchStarter {
  let gitRunner = GitRunner(lang: .en)

  var unavailable: WaviResult? { .fail(.notAllowed, DaemonDispatchText.startNeedsApp) }
  func installedAgents() -> Set<CliAgent> { [] }
  func isInstalled(_ binary: String) -> Bool { false }
  func newSessionInfo(root: String) async -> NewSessionInfo? { nil }
  func hasUncommitted(_ path: String) async -> Bool { false }
  func addChild(_ child: DispatchChildStart, failed: @escaping @MainActor () async -> Void) -> Bool { false }
}

@MainActor
final class DaemonDispatchDeliverer: DispatchDeliverer {
  private let directory: DaemonDispatchDirectory
  private let io: DaemonDispatchIO
  private let queue: SendQueue
  private let channel: (OrderedJSON) async -> DeliverResult
  private let lang: () -> Lang

  init(
    directory: DaemonDispatchDirectory, io: DaemonDispatchIO, queue: SendQueue,
    channel: @escaping (OrderedJSON) async -> DeliverResult, lang: @escaping () -> Lang
  ) {
    self.directory = directory
    self.io = io
    self.queue = queue
    self.channel = channel
    self.lang = lang
  }

  func typing(in session: String) -> (lastKeyAt: Double?, draft: Bool) {
    let rows = io.rows(session)
    let cursor = io.cursor(session)
    if rows.isEmpty { return (nil, daemonInputLineHasTextFallback(io.screen(session))) }
    return (nil, daemonInputLineIsDraft(rows: rows, cursor: cursor))
  }
  func lastSubmitIn(_ session: String) -> Double? { nil }

  private func sendIO(_ session: String) -> SendIO {
    let io = self.io
    return SendIO(
      write: { [io, session] data in _ = io.write(session, data) },
      readScreen: { [io, session] in io.screen(session) })
  }

  func submit(_ session: String, _ text: String, user: Bool) async -> String? {
    guard let found = directory.session(session), let agent = found.kind.agent else {
      return "That session is gone."
    }
    if found.gui { return DaemonDispatchText.appNeeded("a GUI session's chat") }
    guard io.live(session) else { return "The terminal is not running." }
    let kind = AgentKind.agent(agent)
    if let refusal = SendProtocol.refusal(kind, screen: io.screen(session)) {
      return refusal.text(lang())
    }
    let steps = SendProtocol.planSend(text, kind)
    guard !steps.isEmpty else { return nil }
    do {
      try await queue.send(session, steps, io: sendIO(session))
      return nil
    } catch SendError.timedOut {
      return "The terminal did not show the text, so Enter was not pressed."
    } catch {
      return "\(error)"
    }
  }

  func interrupt(_ session: String, gui: Bool) async {
    guard !gui, io.live(session) else { return }
    _ = try? await queue.send(session, [.write("\u{1b}")], io: sendIO(session))
  }

  func guiDeliver(_ session: String, _ text: String) async -> Bool? { nil }
  func channelDeliver(_ raw: OrderedJSON) async -> DeliverResult { await channel(raw) }
  func retriesDraft(_ session: String) -> Bool { true }
}

@MainActor
final class DaemonDispatchApprover: DispatchApprover {
  var isFocused: Bool { false }
  func notify(title: String, body: String, tag: String) {}
  func asksChanged() {}

  func text(_ key: DispatchUiText) -> String {
    switch key {
    case .handoffTitle(let title): "“\(title)” needs you in the browser"
    case .handoffButton: "Browser"
    case .confirmTitle(let session, let head): "\(session): \(head)"
    case .confirmBody: "Confirm in Wavi whether to start."
    case .resultTitle: "Dispatch result"
    case .fromLeader(let title): "From \(title)"
    case .tellTitle(let title): "\(title) needs your decision"
    }
  }
}

@MainActor
final class DaemonDispatchTaskBoard: DispatchTaskBoard {
  func refusal() -> WaviResult? { .fail(.notAllowed, DaemonDispatchText.appNeeded("the task board")) }
  func open() async {}
  func list() async -> [TaskCard] { [] }
  func add(_ draft: TaskDraft) async -> TaskCard? { nil }
  func update(_ id: String, _ patch: TaskPatch) async -> TaskCard? { nil }
  func claim(_ id: String) -> Bool { false }
  func release(_ id: String) {}
}

@MainActor
final class DaemonDispatchAppCommands: DispatchAppCommands {
  func browser(_ op: WaviBrowserOp, session: String, worktree: String, deadline: Double) async -> WaviResult {
    .fail(.notAllowed, DaemonDispatchText.appNeeded("wavi browser"))
  }

  func schedule(
    _ caller: DispatchPlace, _ request: DispatchRequest, text: String, when: WaviWhen, title: String?, agent: CliAgent?
  ) async -> WaviResult {
    .fail(.notAllowed, DaemonDispatchText.appNeeded("wavi schedule"))
  }

  func schedules(_ caller: DispatchPlace) async -> WaviResult {
    .fail(.notAllowed, DaemonDispatchText.appNeeded("wavi schedule"))
  }

  func unschedule(_ caller: DispatchPlace, id: String) async -> WaviResult {
    .fail(.notAllowed, DaemonDispatchText.appNeeded("wavi schedule"))
  }
}

@MainActor
final class DaemonClock: DispatchClock {
  var now: Double { WallClock.milliseconds() }
  func sleep(milliseconds: Int) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
  }
}

/// Whether the cursor sits on the prompt line past the marker plus its following space: text the user typed is a
/// draft, while an empty prompt or a dim placeholder (which leaves the cursor right after the marker) is not.
func daemonInputLineIsDraft(rows: [String], cursor: (x: Int, y: Int)?) -> Bool {
  guard let cursor else {
    return daemonInputLineHasTextFallback(rows.joined(separator: "\n"))
  }
  guard cursor.y >= 0, cursor.y < rows.count else { return false }
  if let marker = promptMarkerColumn(rows[cursor.y]) { return cursor.x > marker + 2 }
  // A draft of several lines: the cursor is on a continuation line under the prompt line, with no box edge or rule
  // between them.
  var y = cursor.y - 1
  while y >= 0, cursor.y - y <= 8 {
    if isInputRule(rows[y]) { return false }
    if promptMarkerColumn(rows[y]) != nil { return true }
    y -= 1
  }
  return false
}

/// A box edge or a rule around an agent's input (`╭──╮`, `╰──╯`, `────`).
private func isInputRule(_ row: String) -> Bool {
  let trimmed = row.trimmingCharacters(in: .whitespaces)
  return !trimmed.isEmpty && trimmed.unicodeScalars.allSatisfy { "─━╭╮╰╯-".unicodeScalars.contains($0) }
}

/// The cell column of an input prompt's marker on `row`, recognizing `❯`, `›`, `>` and the boxed `│ >` prompt; nil
/// when the row is not a prompt line.
private func promptMarkerColumn(_ row: String) -> Int? {
  let scalars = Array(row.unicodeScalars)
  var i = 0
  var column = 0
  while i < scalars.count, scalars[i] == " " {
    i += 1
    column += 1
  }
  if i < scalars.count, scalars[i] == "│" || scalars[i] == "|" {
    i += 1
    column += 1
    while i < scalars.count, scalars[i] == " " {
      i += 1
      column += 1
    }
  }
  guard i < scalars.count else { return nil }
  let marker = scalars[i]
  guard marker == "❯" || marker == "›" || marker == ">" else { return nil }
  return column
}

/// Fallback when the mirror has no cursor API: the last prompt row with text after the marker, ignoring Codex's
/// placeholder and Claude's suggestion.
func daemonInputLineHasTextFallback(_ screen: String) -> Bool {
  for rawLine in screen.components(separatedBy: "\n").reversed() {
    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let marker = promptMarkerColumn(line) else { continue }
    let scalars = Array(line.unicodeScalars)
    let rest = String(String.UnicodeScalarView(scalars[min(scalars.count, marker + 1)...]))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if rest.isEmpty { return false }
    if rest == "Ask Codex to do anything" || rest.hasPrefix("Try \"") { return false }
    return true
  }
  return false
}
