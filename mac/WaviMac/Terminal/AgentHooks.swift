// Agent hooks in the app (PRD §6.2, F3; src/main/hooks/ + src/renderer/status/bridge.ts): a session launched here gets
// Wavi's per-launch hooks (HookLauncher), the pty daemon relays each hook of a session this app streams, and the
// HookRelay turns it into an AgentEvent for the window's live status (StatusStore: rows, notifications, Dock badge).
// On the desktop nothing is held: for a CLI session a PermissionRequest or AskUserQuestion only marks it 等你处理, the
// hook is answered at once and the TUI's own dialog takes the answer (PRD F3), so there is no prompt bar for CLI
// sessions. Only while a paired phone is connected is a Claude terminal session's permission request held, so the phone
// can answer it (PRD F22, hooks/index.ts `holdsFor`); every signal also goes to the phone server (`remote`). What the
// terminal's process does (spawned, reattached with the hooks the daemon journaled meanwhile, exited) reaches the same
// status. Every agent launch also gets `wavi` (PRD F21, pty/index.ts `dispatchLaunchFor`): its session's WAVI_* variables,
// the wrapper's folder first on PATH and the system prompt or a leader's flags (`dispatch`, set by DispatchHub); the
// relay's dispatch events (Claude's inbox report, Pi's message requests) go to DispatchHub (`onDispatch`). Whether the
// status can follow the hooks (hooks-health.ts) comes from here too: the daemon's hook socket checked at connect and
// every 30 s (HookHealthMonitor), launches that had to go without hooks, and the start watchdog: a Claude session
// launched with hooks that sent nothing for 15 s is `hooksSilent` (hooks/index.ts `start-timeout`). Stale hook folders
// of Electron runs are swept once at connect (hook-dir.ts `sweepStaleHookDirs`).
import Foundation
import WaviCore
import WaviKit

@MainActor
final class AgentHooks {
  /// The window's live status; nil until the window is up. It keeps each session's status in the profile, so the next
  /// run of the app shows an agent it reattaches as it was (`keepsStatus`).
  var status: StatusStore? {
    didSet {
      status?.hooksHealth.server = serverHealth
      if keepsStatus { status?.keep(in: (AppProfile.dir as NSString).appendingPathComponent("session-status.json")) }
    }
  }
  /// False for a check's own hooks and store, which must not write the profile's status.
  private let keepsStatus: Bool

  init(keepsStatus: Bool = true) {
    self.keepsStatus = keepsStatus
  }
  /// The hook socket's health, kept for a status store that comes later.
  private var serverHealth = HooksHealth.healthy {
    didSet { status?.hooksHealth.server = serverHealth }
  }
  private var relay: HookRelay?
  private var launcher: HookLauncher?
  /// The conversation id a session's agent reports at its start (WorkspaceStore saves it for the next start).
  var onAgentSessionId: ((_ session: String, _ agentSessionId: String) -> Void)?
  /// A launch with hooks that hears nothing: `hooksSilent` for its session.
  private lazy var watchdog = StartWatchdog { [weak self] id in self?.status?.signal(id, .hooksSilent) }
  /// Whether the daemon connection was made (or failed): launches wait for it, since the hooks need its socket.
  private var settled = false
  /// The phone server's side of the hooks (hooks/index.ts `RemoteHookListener`): every signal, and whether a phone is
  /// connected now (then a Claude terminal session's permission request is held for it).
  var remote: ((HookSignal) -> Void)?
  var phonesConnected: () -> Bool = { false }
  /// GUI Claude sessions: their permissions are answered by the GUI's own card, never held for a phone.
  private var guiSessions: Set<String> = []
  /// What a launch adds for `wavi`; nil while dispatch is off. `gui`: a GUI session's launch (no leader flags).
  var dispatch: ((_ sessionId: String, _ agent: CliAgent, _ gui: Bool, _ continues: Bool) -> DispatchExtra?)?
  /// The relay's dispatch events; answered empty while nothing takes them.
  var onDispatch: ((RelayedHook, @escaping HookReply) -> Void)?
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// DispatchHub has started or given up: launches wait for it, so a session restored at launch gets `wavi` too.
  private var dispatchSettled = false
  private var dispatchWaiting: [CheckedContinuation<Void, Never>] = []
  /// The profile's key for the launch markers' tokens; nil when it could not be read or made (markers then go without).
  private lazy var markerKey: [UInt8]? = LaunchMarkerKey.load(profileDir: AppProfile.dir)

  /// What each open session's last launch was given: a signed marker, its Claude settings file.
  private lazy var launches = LaunchRecords(profileDir: AppProfile.dir)

  /// The token a session's launch script puts in its OSC 7771 marker; nil without a usable key.
  func markerToken(_ id: String) -> String? {
    markerKey.map { AgentLaunch.markerToken(key: $0, sessionId: id) }
  }

  /// Whether the session's last launch signed its marker (in this run of the app or an earlier one).
  func launchedSigned(_ id: String) -> Bool { launches.signed(id) }

  /// Records a launch about to start; a Claude launch also deletes merged settings copies no open session reads.
  func recordLaunch(_ id: String, signed: Bool, settings: String? = nil) {
    launches.launched(id, LaunchRecords.Record(signed: signed, settings: settings))
    if settings != nil { sweepSettings() }
  }

  private func sweepSettings() {
    guard let dir = launcher?.settingsDir else { return }
    let keep = launches.settingsInUse
    Task.detached { HookLauncher.sweepMergedSettings(dir: dir, keep: keep) }
  }

  /// DispatchHub.start is over (`dispatch` is set when it started).
  func dispatchStarted() {
    guard !dispatchSettled else { return }
    dispatchSettled = true
    for continuation in dispatchWaiting { continuation.resume() }
    dispatchWaiting = []
  }

  /// What a launch adds for `wavi`, once DispatchHub has started; nil while dispatch is off.
  func dispatchExtra(_ id: String, _ agent: CliAgent, gui: Bool, continues: Bool = false) async -> DispatchExtra? {
    if !dispatchSettled { await withCheckedContinuation { dispatchWaiting.append($0) } }
    return dispatch?(id, agent, gui, continues)
  }

  /// The daemon is connected (nil: it could not be): from now on its relayed hooks are taken and launches carry hooks.
  func connected(_ connection: DaemonConnection?) {
    if let connection {
      if let endpoint = connection.welcome?.hooks, let dir = HookResources.directory() {
        let relay = HookRelay(endpoint: endpoint, lang: status?.lang ?? .zh)
        relay.onSignal = { [weak self] in self?.receive($0) }
        relay.onDispatch = { [weak self] hook, reply in
          guard let take = self?.onDispatch else { return reply(200, "") }
          take(hook, reply)
        }
        relay.onReplayEnd = { [weak self] id in self?.status?.endHookReplay(id) }
        relay.holdPermissions = { [weak self] agent, id in self?.holdsPermission(agent, id) ?? false }
        connection.onHook = { [weak relay] hook, reply in
          guard let relay else { return reply(200, "") }
          relay.handle(hook, reply: reply)
        }
        self.relay = relay
        // A daemon started again after the last one died: the old one's socket check goes with it.
        self.launcher?.health.stop()
        let launcher = HookLauncher(endpoint: endpoint, profileDir: AppProfile.dir, hooksDir: dir, relay: relay)
        launcher.startWatchdog = watchdog
        launcher.health.onHealth = { [weak self] health in self?.serverHealth = health }
        self.launcher = launcher
        Task { await launcher.health.start() }
        launcher.warmClaudeFunction()
        let keep = (endpoint.socketPath as NSString).deletingLastPathComponent
        let profile = AppProfile.dir
        Task.detached { HookDirSweep.sweep(HookDirSweep.Options(profile: profile, keep: keep)) }
      } else {
        print("[hooks] no hook endpoint or hook scripts: agents start without hooks")
        serverHealth = .unavailable("no hook endpoint or hook scripts")
      }
    }
    settled = true
    for continuation in waiting { continuation.resume() }
    waiting = []
  }

  /// The launch of a CLI session (WorkspaceStore.prepareLaunch): an agent with its hooks, a terminal with the agent
  /// shims (an agent started in it by hand reports to it, PRD F11); without hooks when they are unavailable.
  func prepare(_ kind: AgentKind, _ id: String, _ cwd: String, _ options: AgentLaunchOptions = AgentLaunchOptions())
    async -> (argv: [String], env: [String: String])
  {
    if !settled { await withCheckedContinuation { waiting.append($0) } }
    // A launch starts the evidence over (controller.ts `onLaunched`); it is marked again if it goes without hooks.
    status?.hooksHealth.reset(id)
    // An agent's launch script signs its marker with the session's token, which only its environment carries.
    var options = options
    var markerEnv: [String: String] = [:]
    if kind != .shell, let token = markerToken(id) {
      options.tokenMarker = true
      markerEnv[AgentLaunch.markerTokenVariable] = token
    }
    // `wavi` for an agent: its flags after the hooks' own, its variables over theirs (pty/index.ts `spawnSession`).
    let extra: DispatchExtra? =
      if let agent = kind.agent {
        await dispatchExtra(
          id, agent, gui: false,
          continues: AgentLaunch.continuesConversation(agent, resume: options.resumeAgentSessionId))
      } else { nil }
    func withDispatch(_ options: AgentLaunchOptions) -> AgentLaunchOptions {
      guard let extra else { return options }
      var options = options
      if let prefix = extra.pathPrefix { options.pathPrefix = prefix }
      let args = (options.extraArgs ?? []) + extra.extraArgs
      options.extraArgs = args.isEmpty ? nil : args
      return options
    }
    let dispatchEnv = (extra?.env ?? [:]).merging(markerEnv) { $1 }
    let plain = PlainLaunch.prepare(kind, id, cwd, options: withDispatch(options))
    recordLaunch(id, signed: options.tokenMarker)
    guard let launcher else { return (plain.argv, plain.env.merging(dispatchEnv) { $1 }) }
    let realCwd = FileSystem.realOrSelf(cwd)
    if kind == .shell {
      let env = await launcher.prepareShell(
        sessionId: id, shell: PlainLaunch.loginShell, base: AppEnvironment.current(), cwd: realCwd)
      return (plain.argv, env ?? [:])
    }
    // An agent that starts after the repository's setup script waits for its end to count down (`armStartWatchdog`).
    switch await launcher.prepareAgent(kind, sessionId: id, cwd: realCwd, deferStartWatchdog: options.before != nil) {
    case .ready(let hooks):
      if let settings = hooks.settingsPath { recordLaunch(id, signed: options.tokenMarker, settings: settings) }
      let argv = PlainLaunch.prepare(kind, id, cwd, options: withDispatch(hooks.applied(to: options))).argv
      return (argv, hooks.env.merging(dispatchEnv) { $1 })
    case .unavailable(let detail):
      print("[hooks] \(id) starts without hooks:", detail)
      status?.hooksHealth.setUnavailable(id)
      return (plain.argv, plain.env.merging(dispatchEnv) { $1 })
    case .none:
      return (plain.argv, plain.env.merging(dispatchEnv) { $1 })
    }
  }

  /// The setup script before the agent ended: the agent's SessionStart countdown starts now.
  func armStartWatchdog(_ id: String) { launcher?.armStartWatchdog(id) }

  /// What became of a session's process.
  func lifecycle(_ id: String, _ event: DaemonTerminals.Lifecycle) {
    switch event {
    case .spawned:
      status?.signal(id, .launch)
    case .attached(let exited, let hooks):
      status?.signal(id, .reattached(exited: exited))
      // Still running: its hooks count again, starting with the ones it sent while no app streamed it.
      if !exited { relay?.adopt(id, missed: hooks) }
    case .exited(let exit):
      watchdog.disarm(id)
      relay?.detach(id)
      status?.signal(id, .ptyExit(code: exit.exitCode))
    case .failed:
      watchdog.disarm(id)
      relay?.detach(id)
      status?.signal(id, .launchFailed)
    }
  }

  /// The session was closed.
  func closed(_ id: String) {
    launches.forget(id)
    sweepSettings()
    watchdog.disarm(id)
    relay?.detach(id)
    guiSessions.remove(id)
  }

  // MARK: - The phone (PRD F22)

  /// Whether an answer from the phone would reach the agent (hooks/index.ts `promptHeld`).
  func isHeld(_ promptId: String) -> Bool { relay?.isHeld(promptId) ?? false }

  /// A permission answered on the phone; false when it is no longer pending (`respondFromRemote`).
  func respond(_ promptId: String, _ decision: PermissionDecision) -> Bool {
    relay?.respond(promptId, decision) ?? false
  }

  /// An AskUserQuestion answered on the phone (`answerFromRemote`).
  func answer(_ promptId: String, _ answers: [(String, String)]) -> Bool {
    relay?.answer(promptId, answers: answers) ?? false
  }

  /// The transcript a session's hooks named (`transcriptSource`).
  func transcriptSource(_ sessionId: String) -> (agent: CliAgent, path: String)? {
    relay?.transcriptSource(sessionId)
  }

  /// A GUI Claude's hooks (src/main/gui/index.ts `prepare`): its `--settings` file and variables, the session attached
  /// to the relay; nil when hooks are unavailable (its status then comes from the stream).
  func prepareGui(_ id: String, cwd: String) async -> AgentLaunchHooks? {
    if !settled { await withCheckedContinuation { waiting.append($0) } }
    guard let launcher, case .ready(let hooks) = await launcher.prepareAgent(.agent(.claude), sessionId: id, cwd: cwd)
    else { return nil }
    recordLaunch(id, signed: false, settings: hooks.settingsPath)
    guiSessions.insert(id)
    return hooks
  }

  /// A GUI Claude that kept running in the daemon (`adoptAgentSession`): its hooks count again, starting with the ones
  /// the daemon journaled while no app was attached.
  func adoptGui(_ id: String, _ hooks: [HookJournalEntry]) {
    // gui/index.ts `adopted` → setGuiSession: its permissions stay on the GUI's card, never held for a phone.
    guiSessions.insert(id)
    relay?.adopt(id, missed: hooks)
  }

  /// Whether a permission request of this session waits for a connected phone: a Claude terminal session's does; a
  /// GUI session's is answered by its own card.
  func holdsPermission(_ agent: HookAgent, _ id: String) -> Bool {
    agent == .claude && !guiSessions.contains(id) && phonesConnected()
  }

  /// Agent events reach the window and, with plan usage, the usage model (Usage/); prompts belong to GUI sessions
  /// (their unit).
  private func receive(_ signal: HookSignal) {
    UsageModel.shared.receive(signal)
    watchdog.observe(signal)
    remote?(signal)
    guard case .event(let envelope) = signal else { return }
    if case .sessionStart(let agentSessionId?) = envelope.event {
      onAgentSessionId?(envelope.sessionId, agentSessionId)
    }
    status?.handle(envelope.sessionId, envelope.event, at: envelope.at, replayed: envelope.replayed)
  }
}

/// What an agent launch adds for `wavi` (DispatchService's DispatchLaunch with a leader's flags first).
struct DispatchExtra {
  var env: [String: String]
  var pathPrefix: String?
  var extraArgs: [String]
}
