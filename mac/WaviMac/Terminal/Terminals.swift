// The app's terminals (ROADMAP N3 unit 2): one connection to the pty daemon this app embeds (Contents/MacOS/WaviDaemon),
// started detached in the app's own profile (AppProfile: `~/Library/Application Support/<bundle id>/daemon`), never the
// installed Wavi's or `npm run dev`'s. Sessions outlive the app; a relaunch attaches to them and shows the daemon's
// screen (the last one, for a session whose process has ended).
import Foundation
import Observation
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
  @ObservationIgnored private var released: Set<String> = []

  static var location: DaemonLocation { DaemonLocation(profile: AppProfile.dir) }

  func connect() async {
    guard case .connecting = phase else { return }
    guard let executable = Bundle.main.url(forAuxiliaryExecutable: "WaviDaemon")?.path else {
      hooks.connected(nil)
      phase = .failed(reason: String(localized: "app 里缺少终端服务 WaviDaemon，请重新安装 Wavi。"), detail: nil)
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
        switch event {
        case .exited, .failed: self?.ended(id)
        case .spawned: self?.signals.forget(id)
        default: break
        }
      }
      terminals.onText = { [signals] id, text in signals.output(id, text) }
      TerminalTitles.changed = { [panel, signals] id, title in
        if PanelTerminalId.isPanel(id) { panel.setTitle(id, title) } else { signals.title(id, title) }
      }
      signals.write = { [weak terminals] id, data in terminals?.terminal(id).write(data) }
      hooks.connected(connection)
      connection.onLost = { [weak self, weak terminals] in
        // GUI sessions' agents in the daemon: their pending requests fail and their transports end (PipeLink).
        terminals?.pipes.lost()
        self?.phase = .failed(reason: String(localized: "终端服务意外停止了。"), detail: nil)
      }
      phase = .ready(terminals)
      panel.connected(self, terminals)
    } catch {
      hooks.connected(nil)
      phase = .failed(reason: String(localized: "连不上终端服务。"), detail: "\(error)")
    }
  }

  /// Closes a session as the Electron app's close does: its process is killed in the daemon and its view (with the
  /// scrollback) is dropped.
  func close(_ id: String) {
    if case .ready(let daemon) = phase { daemon.terminal(id).kill() }
    hooks.closed(id)
    signals.forget(id)
    issues.clear(id)
    held.remove(id)
    headless.remove(id)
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
    released.remove(id)
    dropTerminalView(id)
  }

  /// Whether `id` comes back by attaching: the daemon held it when the app connected, or it was started with no pane
  /// and `releaseHeadless` let it go for one.
  func isHeld(_ id: String) -> Bool { held.contains(id) || released.contains(id) }

  /// A pane is about to show `id`: a session started with no pane (`startHeadless`) is detached here, so the pane
  /// attaches to it and gets its screen. Nothing for any other session; calling it again does nothing.
  func releaseHeadless(_ id: String) {
    guard headless.contains(id), case .ready(let daemon) = phase else { return }
    headless.remove(id)
    daemon.terminal(id).detach()
    released.insert(id)
  }

  /// Starts a session no pane shows yet (a dispatched child, creation.ts `startEagerly`): it streams with its output
  /// acknowledged unread, so its hooks reach the status and its process is never paused, until a pane takes it.
  func startHeadless(_ id: String, _ request: HostSpawnRequest) {
    guard case .ready(let daemon) = phase else { return }
    let terminal = daemon.terminal(id)
    guard terminal.state == .idle else { return }
    terminal.onOutput = { [weak terminal] text in terminal?.parsed(text.utf16.count) }
    terminal.start(request, held: false)
    headless.insert(id)
  }

  /// What a preview CLI row runs: the user's login shell in its project folder (a workspace's sessions are started
  /// by WorkspaceStore.spawnRequest). The size is replaced by the view's before it is sent.
  static func spawnRequest(session: String, folder: String?) -> HostSpawnRequest {
    HostSpawnRequest(
      id: session, cwd: folder ?? "~", agent: "shell", baseEnv: AppEnvironment.current(), cols: 80, rows: 24)
  }
}

/// A CLI session in the session column (Figma 138B Terminal Surface): 14 / 12 pt inside the content area.
struct TerminalPane: View {
  let session: String
  /// What starts the session when the daemon does not hold it.
  let request: HostSpawnRequest
  /// Inside a split pane: the surface's text inset in the pane (Figma 139K), and whether it takes the keyboard.
  var inPane: (insets: EdgeInsets, takesFocus: Bool)?
  /// Whether the terminal takes the keyboard when it comes on screen (not over the overview, where the keys stay the
  /// board's until the terminal is clicked).
  var takesFocus = true
  @Environment(Terminals.self) private var terminals

  var body: some View {
    Group {
      switch terminals.phase {
      case .ready(let daemon):
        // Before the surface is made: a headless child must be let go for its pane to attach (a no-op otherwise).
        let _ = terminals.releaseHeadless(session)
        TerminalSurface(
          terminal: daemon.terminal(session),
          request: request,
          held: terminals.isHeld(session),
          takesFocus: takesFocus && (inPane?.takesFocus ?? true)
        )
        .id(session)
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
    // The surface sits 20 pt from the column's sides, 8 below the toolbar and 16 above the window's bottom; its text
    // 14 / 12 pt inside it.
    .padding(inPane?.insets ?? EdgeInsets(top: 8 + 12, leading: 20 + 14, bottom: 16 + 12, trailing: 20 + 14))
    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
  }
}
