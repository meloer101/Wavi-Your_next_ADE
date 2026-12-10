// The preview sessions' live status (Figma 138A / 138B), until the daemon's sessions and hooks feed the StatusStore:
// each session starts in the status, action and age PreviewData gives it, and in Debug builds `-WaviStatusPlay YES`
// plays a short scripted run of agent events through WaviKit's state machine. Event content is session data, not
// interface text.
import Foundation
import SwiftUI
import WaviKit

extension StatusStore {
  /// A store tracking every preview session: the sidebar's rows, then the tabs no row lists (their action and age
  /// from the overview's tile).
  static func preview(_ state: ShellState, now: Double = Date().timeIntervalSince1970 * 1000) -> StatusStore {
    let store = StatusStore()
    store.noticeTitle = { id in
      StatusRules.noticeTitle(
        session: state.row(id)?.title ?? state.worktrees.lazy.flatMap(\.tabs).first { $0.id == id }?.title ?? id,
        project: state.group(of: id)?.name)
    }
    for row in state.groups.flatMap(\.rows) {
      store.track(
        row.id, state: seed(kind(row.agent), row.status, row.action, age(row.time), now: now), fallback: row.action)
    }
    let rows = Set(state.groups.flatMap { $0.rows.map(\.id) })
    for tab in state.worktrees.flatMap(\.tabs) where !rows.contains(tab.id) {
      let tile = state.board.first { $0.id == tab.id }
      let action = tile?.action ?? ""
      let seconds = tile.map { age($0.meta.components(separatedBy: " · ").last ?? "") } ?? 0
      store.track(
        tab.id, state: seed(kind(tile?.agent ?? .claude), tab.status, action, seconds, now: now), fallback: action)
    }
    return store
  }

  private static func kind(_ mark: AgentMarkKind) -> AgentKind {
    switch mark {
    case .claude: .agent(.claude)
    case .codex: .agent(.codex)
    case .gemini: .agent(.gemini)
    case .shell: .shell
    }
  }

  /// A session as it was saved: what it was doing, waiting on or last said, `seconds` ago.
  private static func seed(_ kind: AgentKind, _ glyph: SessionStatus, _ action: String, _ seconds: Double, now: Double)
    -> SessionState
  {
    let since = now - seconds * 1000
    let status: AgentStatus =
      switch glyph {
      case .waiting: .needsYou
      case .running: .running
      case .done: .doneUnread
      case .idle: .idle
      case .error: .error
      case .exited: .exited
      }
    let busy = status == .running || status == .needsYou || status == .error
    var state = SessionState(
      kind: kind, now: now,
      options: SessionState.Options(
        status: status, currentAction: busy ? action : nil, lastActivityAt: since,
        phase: kind == .shell ? nil : .ready, lastReply: status == .doneUnread ? action : nil,
        finishedAt: status == .doneUnread ? since : nil, statusSince: since))
    if status == .running { state.turnStartedAt = since }
    return state
  }

  /// `40 秒`, `4 分钟`, `3 小时` → seconds.
  private static func age(_ text: String) -> Double {
    let parts = text.split(separator: " ")
    guard parts.count == 2, let n = Double(parts[0]) else { return 0 }
    switch parts[1] {
    case "秒": return n
    case "分钟": return n * 60
    case "小时": return n * 3600
    default: return n * 86_400
    }
  }
}

#if DEBUG
  /// The status preview's hooks for Debug builds: the scripted run and what StatusCheck drives.
  @MainActor
  enum StatusPreview {
    /// The main window's status, tabs and selection, once it is on screen.
    struct Window {
      let status: StatusStore
      let tabs: SessionTabs
      let selection: Binding<SidebarSelection?>
      let selectedTab: Binding<String>
    }

    private(set) static var window: Window?
    /// How often each sidebar row (`row:<id>`) and tab (`tab:<id>`) was drawn: a status change redraws only its own.
    private(set) static var drawn: [String: Int] = [:]

    static func noteDrawn(_ key: String) -> Int {
      drawn[key, default: 0] += 1
      return drawn[key]!
    }

    /// The newest main window (a closed one opened again replaces it); the play runs for the first.
    static func attach(_ window: Window, _ defaults: UserDefaults = .standard) {
      let first = self.window == nil
      self.window = window
      if first && defaults.bool(forKey: "WaviStatusPlay") { play(window.status) }
    }

    /// Agent events one after another, 2.5 s apart: tools start, a permission dialog comes up, turns finish.
    static let script: [(session: String, event: AgentEvent)] = [
      ("middleware", .toolStart(tool: "Grep", input: ["pattern": .string("verifySession")], agentId: nil)),
      (
        "tabs",
        .toolStart(tool: "Edit", input: ["file_path": .string("src/renderer/session-header/Tabs.tsx")], agentId: nil)
      ),
      (
        "middleware",
        .permissionRequest(tool: "Bash", input: ["command": .string("pnpm test server/middleware")], agentId: nil)
      ),
      ("cookie", .stop(message: "改好了，auth 的 12 个测试都过了。", workflows: nil)),
      ("storage", .promptSubmit(prompt: "可以")),
      ("storage", .toolStart(tool: "Bash", input: ["command": .string("pnpm lint")], agentId: nil)),
      ("tabs", .stop(message: "标签页的切换和关闭都接上了。", workflows: nil)),
    ]

    private static func play(_ status: StatusStore) {
      Task { @MainActor in
        for step in script {
          try? await Task.sleep(for: .seconds(2.5))
          status.handle(step.session, step.event)
        }
      }
    }
  }
#endif
