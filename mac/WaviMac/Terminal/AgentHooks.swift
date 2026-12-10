// Agent hooks in the app (PRD §6.2, F3; src/main/hooks/ + src/renderer/status/bridge.ts): a session launched here gets
// Wavi's per-launch hooks (HookLauncher), the pty daemon relays each hook of a session this app streams, and the
// HookRelay turns it into an AgentEvent for the window's live status (StatusStore: rows, notifications, Dock badge).
// On the desktop nothing is held: for a CLI session a PermissionRequest or AskUserQuestion only marks it 等你处理, the
// hook is answered at once and the TUI's own dialog takes the answer (PRD F3), so there is no prompt bar for CLI
// sessions. Only while a paired phone is connected is a Claude terminal session's permission request held, so the phone
// can answer it (PRD F22, hooks/index.ts `holdsFor`); every signal also goes to the phone server (`remote`). What the
// terminal's process does (spawned, reattached with the hooks the daemon journaled meanwhile, exited) reaches the same
// status.
import Foundation
import WaviCore
import WaviKit

@MainActor
final class AgentHooks {
  /// The window's live status; nil until the window is up.
  var status: StatusStore?
  private var relay: HookRelay?
  private var launcher: HookLauncher?
  /// Whether the daemon connection was made (or failed): launches wait for it, since the hooks need its socket.
  private var settled = false
  /// The phone server's side of the hooks (hooks/index.ts `RemoteHookListener`): every signal, and whether a phone is
  /// connected now (then a Claude terminal session's permission request is held for it).
  var remote: ((HookSignal) -> Void)?
  var phonesConnected: () -> Bool = { false }
  /// GUI Claude sessions: their permissions are answered by the GUI's own card, never held for a phone.
  private var guiSessions: Set<String> = []
  private var waiting: [CheckedContinuation<Void, Never>] = []

  /// The daemon is connected (nil: it could not be): from now on its relayed hooks are taken and launches carry hooks.
  func connected(_ connection: DaemonConnection?) {
    if let connection {
      if let endpoint = connection.welcome?.hooks, let dir = HookResources.directory() {
        let relay = HookRelay(endpoint: endpoint, lang: status?.lang ?? .zh)
        relay.onSignal = { [weak self] in self?.receive($0) }
        relay.holdPermissions = { [weak self] agent, id in
          guard let self else { return false }
          return agent == .claude && !self.guiSessions.contains(id) && self.phonesConnected()
        }
        connection.onHook = { [weak relay] hook, reply in
          guard let relay else { return reply(200, "") }
          relay.handle(hook, reply: reply)
        }
        self.relay = relay
        launcher = HookLauncher(endpoint: endpoint, profileDir: AppProfile.dir, hooksDir: dir, relay: relay)
      } else {
        print("[hooks] no hook endpoint or hook scripts: agents start without hooks")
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
    let plain = PlainLaunch.prepare(kind, id, cwd, options: options)
    guard let launcher else { return plain }
    let realCwd = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
    if kind == .shell {
      let env = await launcher.prepareShell(
        sessionId: id, shell: PlainLaunch.loginShell, base: AppEnvironment.current(), cwd: realCwd)
      return (plain.argv, env ?? [:])
    }
    switch await launcher.prepareAgent(kind, sessionId: id, cwd: realCwd) {
    case .ready(let hooks):
      return (PlainLaunch.prepare(kind, id, cwd, options: hooks.applied(to: options)).argv, hooks.env)
    case .unavailable(let detail):
      print("[hooks] \(id) starts without hooks:", detail)
      return plain
    case .none:
      return plain
    }
  }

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
      relay?.detach(id)
      status?.signal(id, .ptyExit(code: exit.exitCode))
    case .failed:
      relay?.detach(id)
      status?.signal(id, .launchFailed)
    }
  }

  /// The session was closed.
  func closed(_ id: String) {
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
    guiSessions.insert(id)
    return hooks
  }

  /// A GUI Claude that kept running in the daemon (`adoptAgentSession`): its hooks count again, starting with the ones
  /// the daemon journaled while no app was attached.
  func adoptGui(_ id: String, _ hooks: [HookJournalEntry]) { relay?.adopt(id, missed: hooks) }

  /// Agent events reach the window and, with plan usage, the usage model (Usage/); prompts belong to GUI sessions
  /// (their unit).
  private func receive(_ signal: HookSignal) {
    UsageModel.shared.receive(signal)
    remote?(signal)
    guard case .event(let envelope) = signal else { return }
    status?.handle(envelope.sessionId, envelope.event)
  }
}
