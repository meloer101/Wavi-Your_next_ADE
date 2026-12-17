// What the terminals say about their agents, for the live status (PRD §3.1, F10; port of the per-session sources and
// the one timer of src/renderer/status/bridge.ts): each agent session's terminal title (OSC 0 / 2), the OSC 7501 reports
// of the CLIs without hooks of their own (answering their `7501;?` query at once, before the terminal's DA1 reply), the
// launch script's OSC 7771 marker, signed with the session's token (agent exited, CLI missing: its install hint goes
// into the terminal and the launch-issue bar), a look at the screen 200 ms after output while the screen can change the state (a trust dialog), and the
// heal tick: every second while a turn runs or a screen is watched or an agent's terminal has no view yet, else every
// 15 s. A plain terminal's output says nothing about status: only agent sessions are read.
import Foundation
import WaviCore
import WaviKit

@MainActor
final class SessionSignals {
  static let fastTick: Duration = .seconds(1)
  static let slowTick: Duration = .seconds(15)
  /// Output is parsed by the view as it arrives: look at the screen a moment later.
  static let screenCheck: Duration = .milliseconds(200)
  /// The marker's payload is `<token>;missing` or `<token>;exit;<code>`.
  static let markerPayload = 64

  private let hooks: AgentHooks
  private let issues: LaunchIssues
  /// Writes to a session's process (the OSC 7501 query's answer).
  var write: (_ id: String, _ data: String) -> Void = { _, _ in }
  /// Whether a session's terminal has a view yet (its title and screen exist only then).
  var hasView: (String) -> Bool = { hasTerminalView($0) }
  /// Whether a session is a GUI one (PRD F23): no terminal, so no view to wait for.
  var isGui: (String) -> Bool = { _ in false }
  /// Prints Wavi's own line into a session's terminal view.
  var printLine: (_ id: String, _ text: String) -> Void = { printInTerminalView($0, $1) }

  private var programs: [String: ProgramStatusScanner] = [:]
  private var markers: [String: OscScanner] = [:]
  /// Sessions with a screen check pending.
  private var screenChecks: Set<String> = []
  private var timer: Task<Void, Never>?
  /// When the scheduled tick fires.
  private var due = ContinuousClock.now

  init(hooks: AgentHooks, issues: LaunchIssues) {
    self.hooks = hooks
    self.issues = issues
  }

  private var status: StatusStore? { hooks.status }

  /// The agent a session runs in its terminal; nil for a plain terminal, a panel shell or an unknown id.
  private func agent(_ id: String) -> CliAgent? {
    // A panel shell is never tracked: the status lookup first, so output does not parse every id.
    guard let agent = status?.kind(id)?.agent, !PanelTerminalId.isPanel(id) else { return nil }
    return agent
  }

  // MARK: - Sources

  /// A session's output, before its view parses it.
  func output(_ id: String, _ text: String) {
    guard let status, let agent = agent(id) else { return }
    if !agent.hasOwnAdapter {
      for event in programs[id, default: ProgramStatusScanner()].feed(text) {
        switch event {
        case .query: write(id, ProgramStatus.reply)
        case .report(let report): status.signal(id, .programStatus(report))
        }
      }
    }
    let payloads = markers[id, default: OscScanner(code: AgentLaunch.markerOsc, maxPayload: Self.markerPayload)]
      .feed(text)
    // Only the launch script knows the session's token: from a session launched with one, a marker without it is some
    // other output's, and ignored.
    if !payloads.isEmpty {
      let signed = hooks.launchedSigned(id)
      let token = signed ? hooks.markerToken(id) : nil
      for payload in payloads {
        let text = String(decoding: payload, as: UTF16.self)
        if let marker = AgentLaunch.marker(text, signedLaunch: signed, token: token) { self.marker(id, agent, marker) }
      }
    }
    if screenChecks.insert(id).inserted {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: Self.screenCheck)
        guard let self else { return }
        screenChecks.remove(id)
        self.status?.outputArrived(id)
      }
    }
  }

  /// A session's terminal title.
  func title(_ id: String, _ title: String) {
    guard agent(id) != nil else { return }
    status?.signal(id, .title(title))
  }

  /// The launch script's marker (launch-issues.ts `emitAgentMarker`): a missing CLI is said in the terminal and on the
  /// launch-issue bar; either marker reaches the status.
  private func marker(_ id: String, _ agent: CliAgent, _ marker: AgentMarker) {
    if marker == .missing {
      issues.report(id, .missingCli(agent.spec.label))
      let hint = String(ui: "[没有找到 \(agent.cliBinary) 命令 · 安装：\(agent.cliInstall)]")
      // After the view has parsed the chunk that carried the marker.
      Task { @MainActor [printLine] in printLine(id, "\r\n\u{1B}[2m\(hint)\u{1B}[0m\r\n") }
    }
    // Claude went back to the shell: its Ultracode mark goes with it.
    if case .exit = marker { UltracodeMarks.shared.agentEnded(id) }
    status?.signal(id, .agentMarker(marker))
  }

  /// The session closed, or a new process starts in it: nothing half-read of the old one is kept.
  func forget(_ id: String) {
    programs[id] = nil
    markers[id] = nil
  }

  // MARK: - The tick

  /// Starts the tick if it is not running, or brings it forward to a second from now when a session needs it fast.
  func schedule() {
    let interval = interval()
    let at = ContinuousClock.now + interval
    guard timer == nil || at < due else { return }
    timer?.cancel()
    due = at
    timer = Task { @MainActor [weak self] in
      try? await Task.sleep(until: at)
      guard !Task.isCancelled, let self else { return }
      timer = nil
      status?.tick()
      schedule()
    }
  }

  /// Fast while a turn runs or a screen is watched, or an agent session's terminal has no view yet; else slow.
  private func interval() -> Duration {
    guard let status else { return Self.slowTick }
    if status.ticksFast { return Self.fastTick }
    let waiting = status.trackedIds.contains { agent($0) != nil && !isGui($0) && !hasView($0) }
    return waiting ? Self.fastTick : Self.slowTick
  }
}
