// Why a CLI session's terminal is not running, beyond what its status says (src/renderer/lifecycle/launch-issues.ts),
// and the bar under the session's terminal that says so with what to do next (SessionErrorBar.tsx, error-next-steps.ts;
// no Figma frame: system style, the error glyph's shape and the line, never colour alone). Not saved; cleared when the
// session's process starts or the session is closed. The launch script's `missing` marker (SessionSignals) is the
// missing-cli issue; its agent-exit issue comes with the errored session's bar (ROADMAP N4 P2).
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

/// The bar under an errored session's terminal: the error glyph, the line, and 重新启动 when starting again can help.
struct LaunchIssueBar: View {
  let session: String
  @Environment(Terminals.self) private var terminals
  @Environment(WorkspaceStore.self) private var store
  @State private var busy = false

  var body: some View {
    if let steps = terminals.issues.issues[session]?.nextSteps(terminal: store.session(session)?.kind == .shell) {
      HStack(spacing: 12) {
        StatusGlyph(status: .error)
        Text(verbatim: steps.summary)
          .fontWeight(.medium)
          .lineLimit(1)
          .truncationMode(.tail)
          .help(steps.summary)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        if steps.restart {
          Button("重新启动") {
            busy = true
            Task {
              await restart()
              busy = false
            }
          }
          .controlSize(.small)
          .disabled(busy)
        }
      }
      .font(.system(size: 13))
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
      .padding(.horizontal, 20)
      .padding(.bottom, 16)
      .accessibilityElement(children: .contain)
      #if DEBUG
        .onAppear { noteDrawn(steps.summary, restart: steps.restart) }
        .onDisappear { Self.drawn[session] = nil }
      #endif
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

  /// 重新启动 (retry `start`): the failed terminal's view goes and the session's launch is prepared and spawned again.
  /// After a missing CLI the login shell still runs in the daemon: it is ended first, so the new launch spawns.
  func restart() async {
    await terminals.end(session)
    terminals.forget(session)
    await store.restart(session)
  }
}
