// The app's terminals (ROADMAP N3 unit 2): one connection to the pty daemon this app embeds (Contents/MacOS/WaviDaemon),
// started detached in the app's own profile (AppProfile: `~/Library/Application Support/<bundle id>/daemon`), never the
// installed Wavi's or `npm run dev`'s. Sessions outlive the app; a relaunch attaches to them and shows the daemon's
// screen (the last one, for a session whose process has ended). A daemon that dies is started again after a backoff
// (src/main/pty/index.ts `handleHostCrash`); the sessions it took with them keep their screen and wait for 全部恢复
// (N4 P2, Figma 140A).
import Foundation
import Observation
import SwiftTerm
import SwiftUI
import WaviCore
import WaviKit

@MainActor
@Observable
final class Terminals {
  enum Phase {
    case connecting
    case ready(DaemonTerminals)
    /// A localized reason, and the error's own text when there is one.
    case failed(reason: String, detail: String?)
  }

  private(set) var phase = Phase.connecting
  /// Connected to a daemon now.
  var isReady: Bool {
    if case .ready = phase { return true }
    return false
  }
  /// The workspace's sessions whose process died with the daemon (`pty:host-restarted`): their pane keeps the screen
  /// and offers 全部恢复 until they are started again or closed.
  private(set) var lost: Set<String> = []
  /// When the daemon died, within the last minute (CRASH_WINDOW_MS): a crash loop backs off.
  @ObservationIgnored private var crashes: [ContinuousClock.Instant] = []
  /// The agents' hooks and what the processes do, for the live status.
  @ObservationIgnored let hooks = AgentHooks()
  /// The right panel's 终端 shells (PRD F17), in the same daemon.
  @ObservationIgnored let panel = PanelTerminals()
  /// Why sessions' terminals are not running (the launch-issue bar).
  @ObservationIgnored let issues = LaunchIssues()
  /// What the terminals say about their agents (titles, OSC 7501, the launch script's markers, the screen) for the live
  /// status, and its timer.
  @ObservationIgnored private(set) lazy var signals = SessionSignals(hooks: hooks, issues: issues)
  /// `end` waits for these sessions' processes to go.
  @ObservationIgnored private var ending: [String: [CheckedContinuation<Void, Never>]] = [:]
  @ObservationIgnored private var endTimeouts: [String: Task<Void, Never>] = [:]
  /// The sessions the daemon held when the app connected: these attach, the others spawn.
  private var held: Set<String> = []
  /// Started with no pane (`startHeadless`); `released`: let go for the pane that now shows it.
  @ObservationIgnored private var headless: Set<String> = []
  /// The screens of the sessions started with no pane, kept by a terminal no view draws, so a send sees its echo
  /// (creation.ts `startEagerly` mounts a hidden xterm for the same reason).
  @ObservationIgnored private var mirrors: [String: HeadlessScreen] = [:]
  @ObservationIgnored private var released: Set<String> = []
  @ObservationIgnored private var connecting = false
  /// What runs once the daemon is connected again after it died (GuiSessions takes the new one).
  @ObservationIgnored var onReconnected: (() async -> Void)?
  /// A live upgrade was attempted in this run of the app (the daemon refused, or the connection is being swapped): it
  /// is never asked for twice in one run.
  @ObservationIgnored private var upgradeAttempted = false
  /// The app asked the daemon to upgrade and expects the disconnect that follows.
  @ObservationIgnored private var upgrading = false
  /// The daemon refused to start a session (WorkspaceStore drops its launch, so no pane starts it again by itself).
  @ObservationIgnored var onRefused: ((String) -> Void)?

  static var location: DaemonLocation { DaemonLocation(profile: AppProfile.dir) }

  func connect() async {
    guard case .connecting = phase, !connecting else { return }
    connecting = true
    defer { connecting = false }
    if crashes.isEmpty { TerminalSnapshots.prune() }
    guard let executable = Bundle.main.url(forAuxiliaryExecutable: "WaviDaemon")?.path else {
      hooks.connected(nil)
      phase = .failed(reason: String(ui: "app 里缺少终端服务 WaviDaemon，请重新安装 Wavi。"), detail: nil)
      return
    }
    do {
      let connection = try await DaemonLauncher.open(Self.location, executable: executable)
      let terminals = DaemonTerminals(connection: connection)
      held = Set(terminals.held.map(\.id))
      terminals.onLifecycle = { [weak self, hooks, panel, issues] id, event in
        hooks.lifecycle(id, event)
        panel.lifecycle(id, event)
        issues.lifecycle(id, event)
        ScriptRuns.shared.lifecycle(id, event)
        switch event {
        case .exited:
          self?.ended(id)
          // A paneless session's screen goes with its process (a restart makes a new one).
          self?.mirrors[id] = nil
          UltracodeMarks.shared.agentEnded(id)
        case .failed:
          self?.ended(id)
          self?.mirrors[id] = nil
          self?.onRefused?(id)
          UltracodeMarks.shared.agentEnded(id)
        case .spawned:
          self?.signals.forget(id)
          UltracodeMarks.shared.started(id)
        default: break
        }
      }
      terminals.onText = { [signals] id, text in
        signals.output(id, text)
        // The repository's setup runner reports through its own marker (PRD F4).
        ScriptRuns.shared.output(id, text)
      }
      TerminalTitles.changed = { [panel, signals] id, title in
        if PanelTerminalId.isPanel(id) { panel.setTitle(id, title) } else { signals.title(id, title) }
      }
      signals.write = { [weak terminals] id, data in terminals?.terminal(id).write(data) }
      hooks.connected(connection)
      connection.onRefused = { [weak self] reason in
        if self?.upgrading == true { self?.upgrading = false }
        print("[pty] the daemon refused: \(reason)")
      }
      connection.onLost = { [weak self, weak terminals] in
        guard let self, let terminals else { return }
        // A live upgrade closes the connection on purpose: no session is lost and no daemon is spawned; reconnect
        // to the same socket and reattach what the daemon still holds.
        if self.upgrading {
          self.reconnectAfterUpgrade(terminals)
          return
        }
        // GUI sessions' agents in the daemon: their pending requests fail and their transports end (PipeLink).
        terminals.pipes.lost()
        daemonLost(terminals)
      }
      phase = .ready(terminals)
      panel.connected(self, terminals)
      maybeUpgrade(connection: connection, executable: executable)
    } catch {
      hooks.connected(nil)
      phase = .failed(reason: String(ui: "连不上终端服务。"), detail: "\(error)")
    }
  }

  // MARK: - Live upgrade

  /// The daemon is running a different build and can replace itself in place (its welcome says so): ask it to exec
  /// this app's bundled daemon. An old daemon lacks the feature and is left alone.
  private func maybeUpgrade(connection: DaemonConnection, executable: String) {
    guard let welcome = connection.welcome, welcome.features.contains("upgrade"), !upgradeAttempted else { return }
    let bundled = Wire.buildId(of: executable)
    guard bundled != welcome.buildId else { return }
    upgradeAttempted = true
    upgrading = true
    connection.upgrade(path: executable)
  }

  /// The connection closed because the daemon execve()d the new build: reconnect the same connection to the same
  /// socket (a short retry; never spawn a daemon), log once when the build is still not the bundled one, and ask the
  /// new daemon to reattach every session the panes were streaming.
  private func reconnectAfterUpgrade(_ daemon: DaemonTerminals) {
    let connection = daemon.connection
    let expected = Bundle.main.url(forAuxiliaryExecutable: "WaviDaemon").map { Wire.buildId(of: $0.path) }
    Task { @MainActor [weak self, weak daemon] in
      do {
        let welcome = try await connection.reconnect(to: Self.location)
        guard let self else { return }
        self.upgrading = false
        if let expected, welcome.buildId != expected {
          print("[pty] the daemon still reports build \(welcome.buildId) after the upgrade (bundled \(expected))")
        }
        guard let daemon else { return }
        for id in daemon.live { connection.post(.attach(id: id)) }
        daemon.pipes.reattachAfterUpgrade()
      } catch {
        guard let self else { return }
        self.upgrading = false
        print("[pty] could not reconnect after the live upgrade: \(error)")
        if let daemon {
          daemon.pipes.lost()
          self.daemonLost(daemon)
        }
      }
    }
  }

  // MARK: - A daemon that died

  /// `hostRestartDelay` (src/shared/lifecycle.ts): 0.5 s for the first crash in a minute, doubling up to 30 s.
  static func restartDelay(recentCrashes: Int) -> Duration {
    let n = max(1, recentCrashes)
    return .milliseconds(min(30_000, 500 << min(n - 1, 16)))
  }

  /// The daemon went away without being asked: every live terminal went with it. Their sessions are marked lost, told
  /// their process ended (exit code -1, as main's `notifyExit`), and a new daemon is started after the backoff; one that
  /// cannot be started is tried again, backing off further (main's `ensureHost` tries on the next spawn).
  private func daemonLost(_ daemon: DaemonTerminals) {
    let gone = daemon.live
    // Lost before the exit is told: the bar is 全部恢复's from the first frame, never the error bar's.
    lost.formUnion(gone.filter { !PanelTerminalId.isPanel($0) })
    // The old DaemonTerminal keeps its `.running` state: that is what keeps a lost session's view (`forgetIfEnded`).
    for id in gone { daemon.onLifecycle?(id, .exited(HostExit(exitCode: -1))) }
    for id in gone where PanelTerminalId.isPanel(id) { dropTerminalView(id) }
    held = []
    headless = []
    mirrors = [:]
    released = []
    TerminalTitles.changed = nil
    phase = .connecting
    Task { @MainActor [weak self] in
      while let self {
        let now = ContinuousClock.now
        crashes = crashes.filter { now - $0 < .seconds(60) } + [now]
        try? await Task.sleep(for: Self.restartDelay(recentCrashes: crashes.count))
        await connect()
        if case .ready = phase {
          await onReconnected?()
          return
        }
        phase = .connecting
      }
    }
  }

  /// 全部恢复: every lost session that is still in the workspace starts again in place, an agent on its conversation
  /// (host-restart.ts `recoverLostSessions`; the resume comes with the session's launch, WorkspaceStore.prepare): its
  /// view, shown or not, gets the new process; a session that has none starts with no pane. Only once the new daemon
  /// is up, so the launches carry its hook socket; each session stays lost until its new launch is ready.
  func recoverAll(_ store: WorkspaceStore) async {
    guard case .ready(let daemon) = phase else { return }
    let ids = lost.filter { store.session($0) != nil }
    lost.subtract(lost.filter { store.session($0) == nil })
    let starts = ids.map { id in
      Task { @MainActor in
        await store.restart(id)
        if let request = store.spawnRequest(id), !restartTerminalView(id, daemon.terminal(id), request) {
          startHeadless(id, request)
        }
        settleLost(id)
      }
    }
    for start in starts { await start.value }
  }

  /// A lost session started again some other way (重新启动, closed): it no longer waits for 全部恢复.
  func settleLost(_ id: String) {
    if lost.contains(id) { lost.remove(id) }
  }

  // MARK: - Quitting

  /// A logout, restart or shutdown is under way: the daemon writes its screens and ends its sessions on the SIGTERM
  /// that follows.
  func systemShutdown() {
    if case .ready(let daemon) = phase { daemon.connection.systemShutdown() }
  }

  /// The app quits: the daemon keeps the sessions running, detached.
  func disconnect() {
    if case .ready(let daemon) = phase { daemon.connection.close() }
  }

  /// 退出并结束所有会话: the daemon writes every screen, ends every session and exits; the quit waits for it at most
  /// 2 s (src/main/pty/index.ts `will-quit`).
  func endAll() async {
    guard case .ready(let daemon) = phase else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let once = ResumeOnce(continuation)
      Task { @MainActor in
        await daemon.connection.shutdown(killSessions: true)
        once.resume()
      }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(2))
        once.resume()
      }
    }
  }

  /// Closes a session as the Electron app's close does: its process is killed in the daemon and its view (with the
  /// scrollback) is dropped.
  func close(_ id: String) {
    if case .ready(let daemon) = phase { daemon.terminal(id).kill() }
    settleLost(id)
    TerminalSnapshots.remove(id)
    TerminalInput.typing.forget(id)
    hooks.closed(id)
    signals.forget(id)
    issues.clear(id)
    UltracodeMarks.shared.closed(id)
    held.remove(id)
    headless.remove(id)
    mirrors[id] = nil
    released.remove(id)
    dropTerminalView(id)
  }

  /// Ends a session's process in the daemon and waits until it is gone (at most 3 s); nothing when it does not run.
  func end(_ id: String) async {
    guard case .ready(let daemon) = phase else { return }
    let terminal = daemon.terminal(id)
    guard case .running = terminal.state else { return }
    await withCheckedContinuation { continuation in
      ending[id, default: []].append(continuation)
      terminal.kill()
      if endTimeouts[id] == nil {
        endTimeouts[id] = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .seconds(3))
          guard !Task.isCancelled else { return }
          self?.ended(id)
        }
      }
    }
  }

  private func ended(_ id: String) {
    endTimeouts.removeValue(forKey: id)?.cancel()
    for continuation in ending.removeValue(forKey: id) ?? [] { continuation.resume() }
  }

  /// Drops a session's terminal view whose process could not start, so the next one spawns afresh (重新启动).
  func forget(_ id: String) {
    held.remove(id)
    headless.remove(id)
    mirrors[id] = nil
    released.remove(id)
    dropTerminalView(id)
  }

  /// A held session shown before its launch was prepared, whose preparation gave up (a missing folder, a launch issue):
  /// if the daemon no longer has it, it stops counting as held, so its pane gives way to the launch issue as before.
  func launchGaveUp(_ id: String) {
    guard case .ready(let daemon) = phase else { return }
    daemon.terminal(id).launchFailed { [weak self] in self?.forget(id) }
  }

  #if DEBUG
    /// A session the app takes as held (LifecycleCheck: the daemon does not have it after all).
    func markHeld(_ id: String) { held.insert(id) }
  #endif

  /// Whether `id` comes back by attaching: the daemon held it when the app connected, or it was started with no pane
  /// and `releaseHeadless` let it go for one.
  func isHeld(_ id: String) -> Bool { held.contains(id) || released.contains(id) }

  /// A pane is about to show `id`: a session started with no pane (`startHeadless`) is detached here, so the pane
  /// attaches to it and gets its screen. Nothing for any other session; calling it again does nothing.
  func releaseHeadless(_ id: String) {
    guard headless.contains(id), case .ready(let daemon) = phase else { return }
    headless.remove(id)
    mirrors[id] = nil
    daemon.terminal(id).detach()
    released.insert(id)
  }

  /// Starts a session no pane shows yet (a dispatched child, creation.ts `startEagerly`): it streams with its output
  /// acknowledged unread, so its hooks reach the status and its process is never paused, until a pane takes it.
  /// False while the daemon is not ready to start anything.
  @discardableResult
  func startHeadless(_ id: String, _ request: HostSpawnRequest) -> Bool {
    guard case .ready(let daemon) = phase else { return false }
    let terminal = daemon.terminal(id)
    // Not idle: it has its process already.
    guard terminal.state == .idle else { return true }
    let mirror = HeadlessScreen(cols: request.cols, rows: request.rows)
    mirrors[id] = mirror
    terminal.onOutput = { [weak terminal] text in
      mirror.feed(text)
      terminal?.parsed(text.utf16.count)
    }
    terminal.start(request, held: false)
    headless.insert(id)
    return true
  }

  /// The CLI agents the daemon kept running through the relaunch attach now with no pane, so each one's saved status
  /// comes back (`reattached`) and its hooks reach the status from here on, not only once its session is shown; a
  /// pane takes it over as it takes a dispatched child (`releaseHeadless`). An attach that misses (the process ended
  /// meanwhile) spawns nothing: the session stops counting as held, and its pane starts it as any other.
  func attachHeld(_ store: WorkspaceStore) async {
    guard case .ready(let daemon) = phase else { return }
    while !store.loaded { try? await Task.sleep(for: .milliseconds(100)) }
    // The daemon died meanwhile: its sessions are lost, not held.
    guard case .ready(let current) = phase, current === daemon else { return }
    for info in daemon.held where info.pipe != true && info.exit == nil && held.contains(info.id) {
      let id = info.id
      guard case .agent = store.session(id)?.kind, let request = store.attachRequest(id) else { continue }
      let terminal = daemon.terminal(id)
      // A pane took it already: attaching, or its view made and waiting for its size to start (it reads `onOutput`).
      guard terminal.state == .idle, terminal.onOutput == nil else { continue }
      let mirror = HeadlessScreen(cols: request.cols, rows: request.rows)
      mirrors[id] = mirror
      // The process keeps the size it was drawn at: the attach resizes it only to a size that differs from its screen.
      terminal.onScreenSize = { [weak terminal] cols, rows in
        guard cols > 0, rows > 0 else { return }
        // A phone took it before this came: this is the size it goes back to.
        if mirror.ownSize != nil { mirror.ownSize = (cols, rows) }
        terminal?.resize(cols: cols, rows: rows)
        mirror.terminal.resize(cols: cols, rows: rows)
      }
      terminal.onOutput = { [weak terminal] text in
        mirror.feed(text)
        terminal?.parsed(text.utf16.count)
      }
      terminal.launchFailed { [weak self] in self?.forget(id) }
      terminal.start(request, held: true, prepared: false)
      headless.insert(id)
    }
  }

  // MARK: - On a phone (RemoteWindowSide)

  /// The session's terminal at the phone's size, with a view or none; nil while it has neither (its agent is starting).
  func onPhone(_ id: String, cols: Int, rows: Int) -> Terminal? {
    if let terminal = pinTerminalView(id, cols: cols, rows: rows) { return terminal }
    guard let mirror = mirrors[id] else { return nil }
    resizeMirror(id, mirror, cols: cols, rows: rows, keep: true)
    return mirror.terminal
  }

  /// The phone left it: the size it had before.
  func offPhone(_ id: String) {
    unpinTerminalView(id)
    if let mirror = mirrors[id], let size = mirror.ownSize {
      resizeMirror(id, mirror, cols: size.cols, rows: size.rows, keep: false)
    }
  }

  private func resizeMirror(_ id: String, _ mirror: HeadlessScreen, cols: Int, rows: Int, keep: Bool) {
    let now = (cols: mirror.terminal.cols, rows: mirror.terminal.rows)
    if keep, mirror.ownSize == nil { mirror.ownSize = now }
    if !keep { mirror.ownSize = nil }
    guard now != (cols, rows), case .ready(let daemon) = phase else { return }
    daemon.terminal(id).resize(cols: cols, rows: rows)
    mirror.terminal.resize(cols: cols, rows: rows)
  }

  /// Keys pressed on the phone; false when the terminal does not run.
  func typeFromPhone(_ id: String, _ text: String) -> Bool {
    if typeInTerminalView(id, text) { return true }
    guard mirrors[id] != nil, case .ready(let daemon) = phase else { return false }
    TerminalInput.typing.noteInput(id, text, now: TerminalInput.nowMs)
    daemon.terminal(id).write(text)
    return true
  }

  /// What a full-screen program gets for `rows` rows of the wheel (up when negative), as TerminalWheel sends them: a
  /// report per row in the encoding it asked for, at the middle of the screen; ↑ / ↓ when it asked for none.
  func wheel(_ id: String, _ terminal: Terminal, rows: Int) -> Bool {
    guard terminal.mouseMode != .off, terminal.mouseMode != .x10 else {
      let arrow = (rows < 0 ? TerminalKey.up : .down).bytes(application: terminal.applicationCursor)
      return typeFromPhone(id, String(repeating: arrow, count: abs(rows)))
    }
    // A terminal with a view sends through it; one with none answers its program nothing but this.
    let mirror = mirrors[id]
    var sent = ""
    mirror?.answer = { sent += $0 }
    let flags = terminal.encodeButton(
      button: rows < 0 ? 4 : 5, release: false, shift: false, meta: false, control: false)
    for _ in 0..<abs(rows) { terminal.sendEvent(buttonFlags: flags, x: terminal.cols / 2, y: terminal.rows / 2) }
    mirror?.answer = nil
    return sent.isEmpty || typeFromPhone(id, sent)
  }

  /// A session with no pane: its live screen and up to `scrollback` lines above it (`terminalLiveText`), and whether
  /// its program turned bracketed paste on; nil for any other session.
  func headlessScreen(_ id: String, scrollback: Int) -> (text: String, bracketedPaste: Bool)? {
    mirrors[id].map { ($0.terminal.liveText(scrollback: scrollback), $0.terminal.bracketedPasteMode) }
  }

  /// What a preview CLI row runs: the user's login shell in its project folder (a workspace's sessions are started
  /// by WorkspaceStore.spawnRequest). The size is replaced by the view's before it is sent.
  static func spawnRequest(session: String, folder: String?) -> HostSpawnRequest {
    HostSpawnRequest(
      id: session, cwd: folder ?? "~", agent: "shell", baseEnv: AppEnvironment.current(), cols: 80, rows: 24)
  }
}

/// Resumes a continuation the first time only (whichever of two waits ends first).
@MainActor
private final class ResumeOnce {
  private var continuation: CheckedContinuation<Void, Never>?

  init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

/// A CLI session in the session column (Figma 138B Terminal Surface): 14 / 12 pt inside the content area.
struct TerminalPane: View {
  let session: String
  /// What starts the session when the daemon does not hold it.
  let request: HostSpawnRequest
  /// False while `request` only names a held session whose launch is still being prepared: it attaches at once, and
  /// the launch is handed over once made (only a missed attach needs it).
  var prepared = true
  /// Inside a split pane: the surface's text inset in the pane (Figma 139K), and whether it takes the keyboard.
  var inPane: (insets: EdgeInsets, takesFocus: Bool)?
  /// Whether the terminal takes the keyboard when it comes on screen (not over the overview, where the keys stay the
  /// board's until the terminal is clicked).
  var takesFocus = true
  @Environment(Terminals.self) private var terminals

  var body: some View {
    Group {
      switch terminals.phase {
      case _ where terminals.lost.contains(session):
        // Its process died with the daemon: the screen stays as it was until 全部恢复 (Figma 140A).
        FrozenTerminal(session: session)
      case .ready(let daemon):
        // Before the surface is made: a headless child must be let go for its pane to attach (a no-op otherwise).
        let _ = terminals.releaseHeadless(session)
        TerminalSurface(
          terminal: daemon.terminal(session),
          request: request,
          held: terminals.isHeld(session),
          takesFocus: takesFocus && (inPane?.takesFocus ?? true),
          prepared: prepared
        )
        .id(session)
        .task(id: prepared) { if prepared { daemon.terminal(session).launchPrepared(request) } }

      case .connecting:
        Color.clear
      case .failed(let reason, let detail):
        VStack(spacing: 6) {
          Text("终端连不上")
            .font(.headline)
          Text(verbatim: reason)
            .foregroundStyle(.secondary)
          if let detail {
            Text(verbatim: detail)
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // The surface sits 12 pt from the column's sides, 4 below the toolbar and 8 above the window's bottom; its text
    // 8 pt inside it (PRD v1.387).
    .padding(insets)
    .overlay {
      // Files dragged over the terminal (Figma 143A, `data-file-drop`): a dashed outline round the surface.
      if TerminalDrops.shared.target == session { TerminalDropOutline(textInsets: insets) }
    }
    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    // A Claude terminal on screen reads its prompt box for the toolbar's Ultracode mark (Figma 147N).
    .task(id: session) {
      guard request.agent == CliAgent.claude.rawValue else { return }
      await UltracodeMarks.shared.follow(session)
    }
  }

  private var insets: EdgeInsets {
    inPane?.insets ?? EdgeInsets(top: 4 + 8, leading: 12 + 8, bottom: 8 + 8, trailing: 12 + 8)
  }
}

/// The dashed outline round a terminal's surface while files are dragged over it (Figma 143A; TerminalArea.module.css
/// `data-file-drop`): 1.5 pt dashes in the tertiary colour, at the surface's edge (its text 8 pt inside).
struct TerminalDropOutline: View {
  /// Where the terminal's text sits in the pane.
  let textInsets: EdgeInsets

  var body: some View {
    RoundedRectangle(cornerRadius: 12)
      .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
      .padding(
        EdgeInsets(
          top: max(textInsets.top - 8, 4), leading: max(textInsets.leading - 8, 4),
          bottom: max(textInsets.bottom - 8, 4), trailing: max(textInsets.trailing - 8, 4))
      )
      .allowsHitTesting(false)
  }
}

/// A session's screen with no view: SwiftTerm's terminal fed the session's output and drawn nowhere. What the program
/// asks of its terminal (device attributes, cursor position) gets no answer, as before it had one.
@MainActor
private final class HeadlessScreen: TerminalDelegate {
  private(set) var terminal: Terminal!
  /// Its size before a phone showed it at the phone's.
  var ownSize: (cols: Int, rows: Int)?

  init(cols: Int, rows: Int) {
    terminal = Terminal(delegate: self, options: TerminalOptions(cols: cols, rows: rows))
  }

  func feed(_ text: String) { terminal.feed(text: text) }

  /// Set while the phone's wheel is turned into reports.
  var answer: ((String) -> Void)?

  nonisolated func send(source: Terminal, data: ArraySlice<UInt8>) {
    MainActor.assumeIsolated { answer?(String(decoding: data, as: UTF8.self)) }
  }
}
