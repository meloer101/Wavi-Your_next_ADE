// Why a CLI session's terminal is not running, beyond what its status says (src/renderer/lifecycle/launch-issues.ts),
// and the bar under the session's terminal that says so with what to do next (SessionErrorBar.tsx, error-next-steps.ts;
// no Figma frame: system style, the error glyph's shape and the line, never colour alone). Not saved; cleared when the
// session's process starts or the session is closed. The launch script's `missing` marker (SessionSignals) is the
// missing-cli issue; an agent that exits non-zero shows through its status (出错, phase exited) on the same bar.
import SwiftUI
import WaviCore
import WaviKit

enum LaunchIssue: Equatable {
  /// The new-session sheet's worktree could not be made (PRD F4); nothing was started. The whole line
  /// (`worktreeFailureText`: 没能创建 worktree：…).
  case worktreeFailed(String)
  /// The session's folder does not exist: an agent is not started in another one instead (main's TR_CWD_MISSING).
  case cwdMissing(String)
  /// The pty daemon could not start the process (its spawn-error message).
  case spawnFailed(String)
  /// The launch script's `command -v` found no CLI on the login shell's PATH (the agent's name).
  case missingCli(String)

  /// What the bar shows (error-next-steps.ts `errorNextSteps` for a launch issue): the line, and whether 重新启动 is
  /// offered (retry `start`; 让 agent 修复 is never offered for these). Nil when there is no bar: a plain terminal's
  /// spawn failure or missing folder, as in Electron.
  func nextSteps(terminal: Bool) -> (summary: String, restart: Bool)? {
    switch self {
    case .worktreeFailed(let line): return (line, false)
    case _ where terminal: return nil
    case .cwdMissing(let path): return (String(localized: "项目目录不存在：\(path)"), false)
    case .spawnFailed(let message): return (String(localized: "终端无法启动：\(message)"), true)
    case .missingCli(let agent): return (String(localized: "没有找到 \(agent) 命令，安装后重试"), true)
    }
  }
}

/// The launch issues of the workspace's sessions, by id (Terminals owns it; WorkspaceStore reports worktree and folder
/// failures, the daemon's lifecycle the spawn failures).
@MainActor
@Observable
final class LaunchIssues {
  private(set) var issues: [String: LaunchIssue] = [:]

  func report(_ id: String, _ issue: LaunchIssue) { issues[id] = issue }

  func clear(_ id: String) {
    guard issues[id] != nil else { return }
    issues[id] = nil
  }

  /// A session's process started (or reattached): its issue is over; the daemon refused to start it: a spawn failure.
  /// The right panel's shells have no bar.
  func lifecycle(_ id: String, _ event: DaemonTerminals.Lifecycle) {
    guard !PanelTerminalId.isPanel(id) else { return }
    switch event {
    case .spawned, .attached: clear(id)
    case .failed(let message): report(id, Self.issue(spawnError: message))
    case .exited: break
    }
  }

  /// What a refused spawn means (launch-issues.ts `issueFromSpawnError`): a missing folder by its TR_CWD_MISSING code,
  /// anything else a spawn failure.
  static func issue(spawnError message: String) -> LaunchIssue {
    guard let at = message.range(of: PtyValidate.cwdMissingCode + ":") else { return .spawnFailed(message) }
    return .cwdMissing(String(message[at.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
  }
}

/// What an errored agent session offers (error-next-steps.ts `errorNextSteps` past the launch issues): its process
/// exited → the error and 重新启动 (on its conversation); its turn failed → the error and 重试这一轮; both with 让 agent
/// 修复, except a plan-limit stop, which the agent cannot fix (the toolbar's 恢复后发送“继续” waits for the reset).
struct AgentErrorSteps: Equatable {
  enum Retry: Equatable {
    /// The agent is gone: start it again on its conversation.
    case resume
    /// The agent is up but its turn failed: ask it to go on.
    case `continue`
  }

  var summary: String
  var canFix: Bool
  var retry: Retry

  static func of(_ state: SessionState?, limitNote: String?) -> AgentErrorSteps? {
    guard let state, state.kind != .shell, state.status == .error else { return nil }
    if state.phase == .exited {
      return AgentErrorSteps(summary: state.currentAction ?? String(localized: "进程异常退出"), canFix: true, retry: .resume)
    }
    if let limitNote { return AgentErrorSteps(summary: limitNote, canFix: false, retry: .continue) }
    return AgentErrorSteps(summary: state.currentAction ?? String(localized: "这一轮出错了"), canFix: true, retry: .continue)
  }

  /// What 让 agent 修复 types: one line, marked as Wavi's (the error is not what the user asked).
  static func fixPrompt(_ summary: String, lang: Lang) -> String {
    PullRequests.waviTextMark(lang) + String(localized: "刚才出错了（\(summary)）。请先找出原因并修复，然后继续之前的任务。")
  }

  /// Why nothing may be typed now (send-protocol.ts `sendRefusal`): a confirmation, or (Claude Code, Codex) a choice
  /// menu over the input line, whose Enter would pick an option instead of sending.
  static func refusal(_ kind: AgentKind, screen: String) -> String? {
    if StartupScreen.detectBlockingDialog(screen) != nil { return String(localized: "终端里有确认框，请先在终端中处理") }
    if kind == .agent(.claude) || kind == .agent(.codex), LimitResume.resumeScreen(kind, viewport: screen) == .dialog {
      return String(localized: "终端里有选择框，请先在终端中处理")
    }
    return nil
  }
}

/// The bars under a session's terminal (PaneStrips.tsx; Figma 140A / 140B): its process died with the daemon (全部恢复),
/// it could not start (重新启动), or its agent errored (重试这一轮 / 重新启动, 让 agent 修复). The error glyph's shape and the
/// line, never colour alone.
struct LaunchIssueBar: View {
  let session: String
  @Environment(Terminals.self) private var terminals
  @Environment(WorkspaceStore.self) private var store
  @Environment(StatusStore.self) private var status
  @Environment(GuiSessions.self) private var guis
  @State private var busy = false
  /// Why the last action did not go through (没能完成：…).
  @State private var failure: String?

  var body: some View {
    if terminals.lost.contains(session) {
      restartedBar
    } else if let steps = terminals.issues.issues[session]?.nextSteps(terminal: store.session(session)?.kind == .shell)
    {
      bar(steps.summary) {
        if steps.restart { Button("重新启动") { run { await restart() } } }
      }
      #if DEBUG
        .onAppear { noteDrawn(steps.summary, restart: steps.restart) }
        .onDisappear { Self.drawn[session] = nil }
      #endif
    } else if let steps = agentSteps {
      bar(steps.summary) {
        Button(steps.retry == .continue ? "重试这一轮" : "重新启动") { run { try await retry(steps.retry) } }
        if steps.canFix { Button("让 agent 修复") { run { try await askToFix(steps.summary) } } }
      }
      // A new error, or none: the last action's failure is not about it.
      .onChange(of: steps) { failure = nil }
    }
  }

  /// The agent's error, read while its status (observed through its row) is 出错.
  private var agentSteps: AgentErrorSteps? {
    guard status.live(session).glyph == .error else { return nil }
    let now = Date().timeIntervalSince1970 * 1000
    let note = UsageModel.shared.limitStop(session, now: now).map {
      LimitResume.stopNote($0, now: now, lang: UsageModel.shared.lang)
    }
    return AgentErrorSteps.of(status.state(session), limitNote: note)
  }

  /// 终端进程意外退出，已自动重启 · N 个会话需要恢复 · 全部恢复 (EngineRestartedCard.tsx).
  private var restartedBar: some View {
    let count = terminals.lost.filter { store.session($0) != nil }.count
    return bar(String(localized: "终端进程意外退出，已自动重启"), detail: String(localized: "\(count) 个会话需要恢复")) {
      Button("全部恢复") { run { await terminals.recoverAll(store) } }
        .disabled(!terminals.isReady)
    }
  }

  private func bar(_ summary: String, detail: String? = nil, @ViewBuilder actions: () -> some View) -> some View {
    HStack(spacing: 12) {
      StatusGlyph(status: .error)
      HStack(spacing: 8) {
        Text(verbatim: summary)
          .fontWeight(.medium)
          .layoutPriority(1)
        if let detail {
          Text(verbatim: detail).foregroundStyle(.secondary)
        }
        if let failure {
          Text(verbatim: String(localized: "没能完成：\(failure)")).foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .truncationMode(.tail)
      .help([summary, detail, failure].compactMap { $0 }.joined(separator: " · "))
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 8) { actions() }
        .controlSize(.small)
        .disabled(busy)
    }
    .font(.system(size: 13))
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    .padding(.horizontal, 20)
    .padding(.bottom, 16)
    .accessibilityElement(children: .contain)
  }

  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    busy = true
    failure = nil
    focusTerminalView(session)
    Task {
      do { try await action() } catch { failure = (error as? SendRefused)?.reason ?? "\(error)" }
      busy = false
    }
  }

  #if DEBUG
    /// The bars on screen, by session: their line and their 重新启动 (what WorktreeCheck reads and presses).
    static var drawn: [String: (summary: String, restart: (@MainActor () async -> Void)?)] = [:]

    private func noteDrawn(_ summary: String, restart offered: Bool) {
      var press: (@MainActor () async -> Void)?
      if offered { press = { await restart() } }
      Self.drawn[session] = (summary, press)
    }
  #endif

  /// 重新启动 (retry `start`, and `resume` for an agent that exited): the terminal's view goes and the session's launch
  /// is prepared and spawned again, an agent on its saved conversation. After a missing CLI or an exited agent the
  /// login shell still runs in the daemon: it is ended first, so the new launch spawns.
  func restart() async {
    await terminals.end(session)
    terminals.forget(session)
    await store.restart(session)
  }

  private func retry(_ kind: AgentErrorSteps.Retry) async throws {
    switch kind {
    case .resume: await restart()
    case .continue: try await type(LimitResume.prompt(UsageModel.shared.lang))
    }
  }

  /// 让 agent 修复 (agent-up.ts `ensureAgentUp`, then the fix prompt): an agent that is gone is started again on its
  /// conversation and waited for first.
  private func askToFix(_ summary: String) async throws {
    if let phase = status.state(session)?.phase, phase == .exited || phase == .notStarted {
      await restart()
      try await whenAgentReady()
    }
    try await type(AgentErrorSteps.fixPrompt(summary, lang: UsageModel.shared.lang))
  }

  /// Up to a minute for the restarted agent to take a prompt.
  private func whenAgentReady() async throws {
    for _ in 0..<300 {
      if status.state(session)?.phase == .ready { return }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw SendRefused(reason: String(localized: "agent 没有启动"))
  }

  /// Types a line and Enter, unless a menu covers the input line.
  private func type(_ text: String) async throws {
    guard let kind = store.session(session)?.kind else { return }
    if let reason = AgentErrorSteps.refusal(kind, screen: terminalScreen(session) ?? "") {
      throw SendRefused(reason: reason)
    }
    let sent = await SessionDriver(store: store, terminals: terminals, guis: guis).typeIn(session, text)
    if !sent { throw SendRefused(reason: String(localized: "终端没有在运行")) }
  }
}

/// A send that did not go in, with the reason the bar shows.
struct SendRefused: Error {
  let reason: String
}
