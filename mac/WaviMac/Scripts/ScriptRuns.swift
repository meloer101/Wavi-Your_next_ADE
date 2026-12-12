// A repository's `setup` and `run` scripts in terminals (PRD F4 · 脚本与端口), the port of src/renderer/scripts/
// setup-runs.ts and run-script.ts. Setup: after a new worktree is made with 准备 on, the script is approved (a sheet the
// first time, 144A) and the session's first terminal process runs it before the agent (ScriptLaunch.setupCommand as the
// launch's `before`, 144B); its OSC 7772 markers say how it went, a failure is said under the session (SetupStrip,
// 144C) and the agent starts once the user goes on. Run: the session toolbar's ▶ starts the worktree's `run` script in
// its own plain terminal session titled `run` (asking first, like setup), shows it while it runs elsewhere, and stops
// it (■) in the run session itself (144D / 144E); a run session never runs its script by itself after a relaunch.
// Nothing here is saved: a setup belongs to the one launch right after its worktree was made.
import AppKit
import Foundation
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class ScriptRuns {
  static let shared = ScriptRuns()

  enum SetupRun: Equatable {
    /// Approved; the next launch of the session's terminal runs it.
    case queued
    case running
    /// Ended with a non-zero code; the runner waits for ↵ before the agent starts.
    case failed(code: Int)
    /// Not run because `.tr/settings.toml` has a problem (its text).
    case skipped(reason: String)
  }

  /// What the Run button does now (run-script.ts `RunAction`).
  enum RunAction: Equatable {
    case start
    case show
    case stop
  }

  private(set) var setups: [String: SetupRun] = [:]
  /// Whether a run session's process runs (from a start, or a reattach to a live one, until its exit).
  private(set) var running: [String: Bool] = [:]
  /// `.tr/settings.toml` of a folder as last read, by the folder's path as the workspace has it.
  private(set) var infos: [String: RepoScriptsInfo] = [:]

  @ObservationIgnored private var markers: [String: OscScanner] = [:]
  /// Sessions whose setup runs or waits for ↵ (`setups` is `.running` or `.failed`): every terminal's output is checked
  /// against this first, without reading the observed dictionary.
  @ObservationIgnored private var underWay: Set<String> = []
  /// Run sessions whose next launch is the run script, until a launch request is made for it (`runStarted`).
  @ObservationIgnored private var pendingStarts: Set<String> = []
  @ObservationIgnored private var reading: Set<String> = []
  @ObservationIgnored private weak var store: WorkspaceStore?
  @ObservationIgnored private weak var terminals: Terminals?
  @ObservationIgnored private var activeObserver: NSObjectProtocol?

  /// The approval sheet (RepoScriptsService.approve's `confirm`): an alert on the main window.
  @ObservationIgnored var confirm: @MainActor (ScriptApprovalPrompt) async -> Bool = { prompt in
    await GitAlerts.confirm(
      message: prompt.message, detail: prompt.detail, confirm: prompt.confirmLabel, destructive: false,
      cancel: prompt.cancelLabel)
  }

  /// The marker's payload is `setup;<code>` or `setup-done`.
  static let markerPayload = 64

  /// WaviMacApp's wiring: the workspace (its RepoScriptsService and sessions) and the terminals.
  func connect(_ store: WorkspaceStore, _ terminals: Terminals) {
    self.store = store
    self.terminals = terminals
    // Read again when the app comes back to the front (run-script.ts `useRepoScripts` on window focus).
    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.refreshAll() }
    }
  }

  private var service: RepoScriptsService? { store?.repoScripts }

  private static func portBase() async -> Double { await SettingsFile.shared.store.settings().portBase }

  private static func real(_ path: String) -> String { (try? FileSystem.realPath(path)) ?? path }

  // MARK: - Setup

  /// After a new worktree was made with 准备 on (setup-runs.ts `prepareSetup`): approve the setup script, or say why it
  /// does not run. Returns once that is settled (the session's terminal waits for it); never throws.
  func prepareSetup(_ id: String, worktreePath: String) async {
    guard let service else { return }
    let dir = Self.real(worktreePath)
    do {
      let info = try await service.info(dir, portBase: await Self.portBase())
      infos[worktreePath] = info
      if let problem = info.problems.first, info.scripts.setup == nil {
        setup(id, .skipped(reason: problem))
        return
      }
      guard info.scripts.setup != nil else { return }
      let confirm = self.confirm
      let answer = try await service.approve(dir, .setup) { prompt in await confirm(prompt) }
      if answer == .approved { setup(id, .queued) }
    } catch {
      // The file could not be read (or read again for the approval): said under the session like a broken file.
      setup(id, .skipped(reason: (error as? ScriptNotRunnable)?.message ?? error.localizedDescription))
    }
  }

  /// Changes a session's setup state, keeping `underWay` in step.
  private func setup(_ id: String, _ run: SetupRun?) {
    if setups[id] != run { setups[id] = run }
    switch run {
    case .running, .failed: underWay.insert(id)
    default:
      underWay.remove(id)
      markers[id] = nil
    }
  }

  /// While the session's terminal launch is made (pty/index.ts `approvedScript`): the command that runs the approved
  /// setup script first, or nil when this launch runs none. The setup stays queued until `setupStarted` (a launch that
  /// is not made leaves it for the next one).
  func setupBefore(_ id: String, cwd: String) async -> String? {
    guard setups[id] == .queued, let service else { return nil }
    do {
      let script = try await service.approvedScript(Self.real(cwd), .setup)
      return ScriptLaunch.setupCommand(script, lang: AppLang.lang)
    } catch {
      // As a spawn the TS refuses (`forgetSetup`): the launch goes without it.
      print("[setup] \(id) starts without its setup script:", error)
      setup(id, nil)
      return nil
    }
  }

  /// The launch request carrying the setup is made (setup-runs.ts `takeSetup`, at the spawn): it is under way.
  func setupStarted(_ id: String) {
    if setups[id] == .queued { setup(id, .running) }
  }

  /// A session's output (Terminals routes every terminal's): the setup runner's markers, while a setup is under way.
  func output(_ id: String, _ text: String) {
    guard underWay.contains(id) else { return }
    let payloads = markers[id, default: OscScanner(code: ScriptLaunch.markerOsc, maxPayload: Self.markerPayload)]
      .feed(text)
    for payload in payloads {
      if let marker = ScriptLaunch.parseMarker(String(decoding: payload, as: UTF16.self)) { handle(id, marker) }
    }
  }

  /// setup-runs.ts `handleScriptMarker`: a failure stays until the runner goes on; anything else ends the setup, and
  /// the agent's start countdown begins (pty/index.ts arms the watchdog on `setup-done`).
  func handle(_ id: String, _ marker: ScriptLaunch.Marker) {
    if case .setupExit(let code) = marker, code != 0 {
      setup(id, .failed(code: code))
      return
    }
    setup(id, nil)
    if marker == .setupDone { terminals?.hooks.armStartWatchdog(id) }
  }

  /// The strip's button: the runner waits for ↵ (pressing ↵ in the terminal does the same).
  func continueAfterSetup(_ id: String) {
    guard case .ready(let daemon) = terminals?.phase else { return }
    daemon.terminal(id).write("\r")
    focusTerminalView(id)
  }

  /// 知道了 on a setup that was not run.
  func dismissSetupNote(_ id: String) { setup(id, nil) }

  // MARK: - Run

  /// The worktree's run session, if it has one (run-script.ts `runSessionOf`).
  func runSession(of worktreeId: String) -> String? {
    store?.file.sessions.first { $0.runScript && $0.worktreeId == worktreeId }?.id
  }

  func isRunning(_ id: String?) -> Bool { id.map { running[$0] ?? false } ?? false }

  /// run-script.ts `runAction`.
  static func action(running: Bool, runIsShown: Bool) -> RunAction {
    guard running else { return .start }
    return runIsShown ? .stop : .show
  }

  /// `.tr/settings.toml` of the folder as last read; the first ask reads it.
  func info(_ path: String) -> RepoScriptsInfo? {
    if infos[path] == nil { refresh(path) }
    return infos[path]
  }

  /// Reads the folder's `.tr/settings.toml` again (a new worktree's folder exists now, the app came to the front).
  func refresh(_ path: String) {
    guard let service, reading.insert(path).inserted else { return }
    Task {
      defer { reading.remove(path) }
      let info = try? await service.info(Self.real(path), portBase: await Self.portBase())
      if infos[path] != info { infos[path] = info }
    }
  }

  private func refreshAll() {
    for path in infos.keys { refresh(path) }
  }

  /// What the Run button does now (run-script.ts `pressRun`), for the worktree of the shown session; `show` selects a
  /// session in the window.
  func press(worktree: PersistedWorktree, _ action: RunAction, show: @escaping (String) -> Void) async {
    guard let store, let service else { return }
    let existing = runSession(of: worktree.id)
    switch action {
    case .stop:
      if let existing, case .ready(let daemon)? = terminals?.phase { daemon.terminal(existing).kill() }
    case .show:
      if let existing { show(existing) }
    case .start:
      let confirm = self.confirm
      let answer = try? await service.approve(Self.real(worktree.path), .run) { prompt in await confirm(prompt) }
      guard answer == .approved else { return }
      guard let id = existing ?? store.addRunSession(worktree.id) else { return }
      show(id)
      pendingStarts.insert(id)
      running[id] = true
      // A terminal that ran the script before keeps its scrollback and starts it again in place; a new one spawns when
      // its pane mounts it. The pane's own prepare (a Task started by `show`) runs after this restart has marked the
      // session as preparing, so it stops at that guard; a prepare already under way still sees the pending start,
      // which stays until a launch request is made (`runStarted`), and ▶ waits for it.
      await store.restart(id)
      for _ in 0..<50 where store.spawnRequest(id) == nil && pendingStarts.contains(id) {
        try? await Task.sleep(for: .milliseconds(100))
      }
      guard let request = store.spawnRequest(id) else {
        pendingStarts.remove(id)
        running[id] = false
        return
      }
      if case .ready(let daemon)? = terminals?.phase {
        _ = restartTerminalView(id, daemon.terminal(id), request)
      }
    }
  }

  /// The launch of a run session (pty/index.ts `hostLaunch` with `script: 'run'`): the run script in the login shell
  /// and nothing after it, with the folder's TR_PORT and no agent shims. Nil while it waits for the Run button: only a
  /// start from it, or a process the daemon still holds (it attaches), gets a launch.
  func runLaunch(_ id: String, cwd: String) async -> (argv: [String], env: [String: String])? {
    guard pendingStarts.contains(id) || terminals?.isHeld(id) == true, let service, let store else { return nil }
    guard let script = try? await service.approvedScript(Self.real(cwd), .run) else {
      if pendingStarts.remove(id) != nil { running[id] = false }
      return nil
    }
    return ([PlainLaunch.loginShell] + ScriptLaunch.runShellArgs(script), await store.portEnv(cwd))
  }

  /// The run session's launch request is made: its start is no longer pending.
  func runStarted(_ id: String) { pendingStarts.remove(id) }

  // MARK: - Processes

  /// What became of a terminal's process (Terminals routes every terminal's here).
  func lifecycle(_ id: String, _ event: DaemonTerminals.Lifecycle) {
    switch event {
    case .spawned:
      if store?.session(id)?.runScript == true { running[id] = true }
    case .attached(let exited, _):
      if store?.session(id)?.runScript == true { running[id] = !exited }
      if exited { forgetSetup(id) }
    case .exited, .failed:
      if running[id] != nil { running[id] = false }
      forgetSetup(id)
    }
  }

  /// The process is gone: nothing waits for its setup any more (setup-runs.ts `forgetSetup`).
  private func forgetSetup(_ id: String) {
    if setups[id] != nil || underWay.contains(id) { setup(id, nil) }
  }

  /// The session was closed.
  func closed(_ id: String) {
    forgetSetup(id)
    pendingStarts.remove(id)
    running[id] = nil
  }
}
