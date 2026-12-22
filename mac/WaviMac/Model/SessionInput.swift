// Text into a live session's agent (src/renderer/session-io.ts, PRD §6.9): every place that types into a CLI session
// goes through here, so each send is planned by WaviKit's SendProtocol (per-agent pastes, slash commands, the echo to
// wait for) and run by WaviCore's SendExecutor on the session's one queue: two sends never interleave, Enter waits for
// the echo, and nothing is typed while a dialog or a menu is on the screen. A GUI session's prompt goes to its agent.
import Foundation
import WaviCore
import WaviKit

/// A send that did not go in, with the reason the place that asked for it shows.
struct SendRefused: LocalizedError, CustomStringConvertible {
  let reason: String
  var description: String { reason }
  var errorDescription: String? { reason }
}

@MainActor
struct SessionInput {
  let store: WorkspaceStore
  let terminals: Terminals
  let guis: GuiSessions

  /// One serial queue per session (`createSendQueue`).
  static let queue = SendQueue()

  /// `agentIn`: the session's agent; for a plain terminal, the one its hooks report (Claude Code or Codex started in it
  /// by hand), until it exits. Nil for a terminal with no agent running.
  static func agentIn(_ id: String, kind: AgentKind) -> AgentKind? {
    guard kind == .shell else { return kind }
    return UsageModel.shared.reportingAgent(id).map(AgentKind.agent)
  }

  /// Rejects, before anything is typed, while a dialog or a menu is on the session's screen (PRD §6.7).
  private func refuseOverMenu(_ id: String, _ kind: AgentKind) throws {
    if let reason = terminals.sendRefusal(id, kind) { throw SendRefused(reason: reason) }
  }

  private func running(_ id: String) throws -> SendIO {
    guard let io = terminals.sendIO(id) else { throw SendRefused(reason: String(ui: "终端没有在运行")) }
    return io
  }

  /// `submitPrompt`: types `text` into the session's agent and presses Enter once the agent shows it; a GUI session's
  /// agent gets it as a message. Throws SendRefused with what to show. `user`: the user's click sent it (a button,
  /// 送进去, the phone, 总览's batch), so the turn it starts is theirs, like a line typed in its terminal
  /// (`noteUserLine`, PRD F21 v1.198); Wavi's own sends (reports, 定时任务, auto-resume, auto-fix) leave it out.
  func submit(_ id: String, _ text: String, user: Bool = false) async throws {
    guard let session = store.session(id) else { throw SendRefused(reason: String(ui: "会话不存在")) }
    if session.gui == true {
      let body = SendProtocol.normalizeSendText(text).jsTrimmed
      guard !body.isEmpty else { return }
      if user { Self.noteUserLine(id) }
      if guis.session(id) == nil { await guis.open(id) }
      guard let gui = guis.session(id) else { throw SendRefused(reason: String(ui: "会话还没有启动")) }
      if case .failed(let reason) = await gui.send(body, attachments: []) { throw SendRefused(reason: reason) }
      return
    }
    try refuseOverMenu(id, session.kind)
    try await Self.type(id, text, kind: session.kind, io: try running(id), user: user)
  }

  /// A line the user sent from outside the terminal: the turn it starts is theirs (typing.ts `noteUserLine`).
  static func noteUserLine(_ id: String) { TerminalInput.typing.noteUserLine(id, now: TerminalInput.nowMs) }

  /// Wavi put text into the input line without Enter: a draft like the user's, which Wavi's own sends wait for
  /// (typing.ts `noteInserted`).
  static func noteInserted(_ id: String) { TerminalInput.typing.noteInserted(id, now: TerminalInput.nowMs) }

  /// The plan for `text` run on the session's queue; a missing echo becomes SendRefused (Enter was not pressed).
  static func type(_ id: String, _ text: String, kind: AgentKind, io: SendIO, user: Bool = false) async throws {
    let steps = SendProtocol.planSend(text, kind)
    guard !steps.isEmpty else { return }
    // Before the send: the turn it starts can reach the window before the send returns.
    if user { noteUserLine(id) }
    do {
      try await queue.send(id, steps, io: io)
    } catch SendError.timedOut {
      throw SendRefused(reason: String(ui: "终端没有显示刚才的输入，没有按回车"))
    }
  }

  /// `insertIntoTerminal`: `text` in the session's input line, not sent: one bracketed paste, or one line when the
  /// program does not take bracketed paste (so no newline submits it), behind any send in flight. A GUI session's
  /// composer is the caller's. Throws SendRefused while a menu is open.
  func insert(_ id: String, _ text: String) async throws {
    let body = SendProtocol.normalizeSendText(text)
    guard !body.isEmpty, let session = store.session(id) else { return }
    try refuseOverMenu(id, session.kind)
    let data = SendProtocol.inputLineText(body, bracketed: terminals.sendBracketedPaste(id))
    try await Self.queue.send(id, [.write(data)], io: try running(id))
    Self.noteInserted(id)
  }

  /// `insertPaths`: files' paths into the input line the way the session's agent reads them (TerminalAttachments;
  /// a plain terminal's by the agent started in it by hand, `agentIn`); not Enter. Throws SendRefused when they did not
  /// go in (no usable path, the terminal not running).
  func insertPaths(_ id: String, _ paths: [String]) async throws {
    guard let session = store.session(id) else { throw SendRefused(reason: String(ui: "会话不存在")) }
    let io = try running(id)
    let data = TerminalAttachments.input(
      paths, style: Self.attachmentStyle(id, kind: session.kind), bracketed: terminals.sendBracketedPaste(id))
    guard !data.isEmpty else { throw SendRefused(reason: String(ui: "没有放进输入行")) }
    try await Self.queue.send(id, [.write(data)], io: io)
    Self.noteInserted(id)
  }

  /// How the session's agent takes file paths: a plain terminal's by the agent started in it by hand, if one runs
  /// (session-io.ts `claudeOrCodex(agentIn(id))`).
  static func attachmentStyle(_ id: String, kind: AgentKind) -> TerminalAttachments.Style {
    TerminalAttachments.Style(agentIn(id, kind: kind))
  }

  /// `submitInputLine`: Enter on what is already in the input line once `needle` shows there (the phone's photos sent
  /// without text: their paths became `[Image #N]`). Throws SendRefused while a menu is open or when it never shows.
  /// `user`: as for `submit`.
  func submitInputLine(_ id: String, needle: String, user: Bool = false) async throws {
    guard let session = store.session(id) else { throw SendRefused(reason: String(ui: "会话不存在")) }
    try refuseOverMenu(id, session.kind)
    if user { Self.noteUserLine(id) }
    do {
      try await Self.queue.send(
        id, [.waitForText(needles: [needle], timeoutMs: 5000), .delay(ms: 150), .write(SendProtocol.submitKey)],
        io: try running(id))
    } catch SendError.timedOut {
      throw SendRefused(reason: String(ui: "终端里没有出现照片，没有按回车"))
    }
  }

  /// `whenAgentReady`: whether the session's agent is up and idle (after a start or resume) within `seconds`.
  static func whenAgentReady(_ id: String, status: StatusStore?, seconds: Int = 30) async -> Bool {
    for _ in 0..<seconds * 10 {
      if let state = status?.state(id), state.phase == .ready, state.status == .idle { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  /// `interruptAgent`: one Esc to the agent, as the user would press it (it ends the turn, the conversation stays),
  /// behind any send in flight.
  func interrupt(_ id: String) async {
    guard let io = terminals.sendIO(id) else { return }
    try? await Self.queue.send(id, [.write("\u{1b}")], io: io)
  }

  /// Up to a minute for a session's agent to take input (the terminal running, its agent up).
  func whenReady(_ id: String, status: StatusStore?) async -> Bool {
    for _ in 0..<300 {
      if store.session(id)?.gui == true {
        if guis.session(id)?.running == true { return true }
      } else if status?.state(id)?.phase == .ready {
        return true
      } else if readyHeadless(id, status: status) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return false
  }

  /// A session started with no pane (a dispatched child, a typed first message): its screen is the headless mirror, not
  /// a view the status reads, so its TUI is up when that screen shows the agent's UI (or, as with a view, after the
  /// startup wait with something on screen).
  private func readyHeadless(_ id: String, status: StatusStore?) -> Bool {
    guard terminalScreen(id) == nil, let kind = store.session(id)?.kind, kind != .shell,
      terminals.sendIO(id) != nil
    else { return false }
    let reading = StartupScreen.readScreen(kind, terminals.sendScreen(id, scrollback: 0))
    if reading.agentUi, StartupScreen.blockedReasonOf(reading) == nil { return true }
    guard !reading.blank, StartupScreen.blockedReasonOf(reading) == nil,
      let state = status?.state(id), state.phase == .starting
    else { return false }
    let now = status?.now() ?? Date().timeIntervalSince1970 * 1000
    return now - state.phaseSince >= Double(SessionStateMachine.startupTimeoutMs)
  }

  /// Types a session's first message once its agent is up, for an agent whose command line cannot carry it. The task's
  /// value: whether the message went in.
  @discardableResult
  func deliver(_ text: String, to id: String, status: StatusStore?) -> Task<Bool, Never> {
    Task {
      guard await whenReady(id, status: status) else {
        print("[session] the task did not reach the agent: the agent didn't start within a minute")
        return false
      }
      do {
        try await submit(id, text)
        return true
      } catch {
        print("[session] the task did not reach the agent: \(error)")
        return false
      }
    }
  }
}

/// What a send reads and writes of a session's terminal (registry.ts `getSendIo`, `readViewport`,
/// `acceptsBracketedPaste`).
extension Terminals {
  /// Lines above the screen the echo wait also reads (registry.ts `readScreen(200)`).
  static let sendScrollback = 200

  /// The terminal's live screen and the lines above it, from its view or, with no pane, its headless mirror.
  func sendScreen(_ id: String, scrollback: Int = sendScrollback) -> String {
    terminalLiveText(id, scrollback: scrollback) ?? headlessScreen(id, scrollback: scrollback)?.text ?? ""
  }

  /// Whether the session's program takes bracketed paste; false until it is known.
  func sendBracketedPaste(_ id: String) -> Bool {
    headlessScreen(id, scrollback: 0)?.bracketedPaste ?? terminalBracketedPaste(id)
  }

  /// The session's terminal as a send sees it; nil when its process is not running (or starting).
  func sendIO(_ id: String) -> SendIO? {
    guard case .ready(let daemon) = phase else { return nil }
    let terminal = daemon.terminal(id)
    switch terminal.state {
    case .running, .attaching, .spawning: break
    case .idle, .exited, .failed: return nil
    }
    return SendIO(write: { terminal.write($0) }, readScreen: { [weak self] in self?.sendScreen(id) ?? "" })
  }

  /// Why nothing may be typed into the session now (a dialog, or a menu over its agent's input line: the agent started
  /// by hand in a plain terminal counts, `agentIn`), or nil.
  func sendRefusal(_ id: String, _ kind: AgentKind) -> String? {
    let agent = SessionInput.agentIn(id, kind: kind)
    return SendProtocol.refusal(agent, screen: sendScreen(id, scrollback: 0))?.text(AppLang.lang)
  }
}
