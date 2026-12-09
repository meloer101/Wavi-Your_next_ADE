// View state of the main window shell (ROADMAP N3 unit 1). Plain values: WaviCore's models fill them in a later unit,
// until then PreviewData does.
import SwiftUI

/// A session's live status (PRD §3.2). Every status has its own shape, never only a colour.
enum SessionStatus: CaseIterable {
  case waiting
  case running
  case done
  case idle

  var symbol: String {
    switch self {
    case .waiting: "exclamationmark.circle.fill"
    case .running: "progress.indicator"
    case .done: "checkmark.circle.fill"
    case .idle: "circle"
    }
  }

  var tint: Color {
    switch self {
    case .waiting: .pink
    case .running: .blue
    case .done: .green
    case .idle: Color(nsColor: .tertiaryLabelColor)
    }
  }

  /// The overview column title.
  var title: LocalizedStringKey {
    switch self {
    case .waiting: "等你处理"
    case .running: "运行中"
    case .done: "已完成"
    case .idle: "空闲"
    }
  }
}

/// Which mark a session shows: an agent's logo from the asset catalog, or an SF Symbol for the shell.
enum AgentMarkKind {
  case claude
  case codex
  case gemini
  case shell
}

struct SessionRowState: Identifiable {
  let id: String
  let title: String
  let agent: AgentMarkKind
  let status: SessionStatus
  /// The current action, or the last result when the session has stopped.
  let action: String
  let time: String
}

struct ProjectGroupState: Identifiable {
  let id: String
  let name: String
  let rows: [SessionRowState]
}

struct SessionTabState: Identifiable {
  let id: String
  let title: String
  let status: SessionStatus
}

struct BoardTileState: Identifiable {
  let id: String
  let title: String
  let agent: AgentMarkKind
  let status: SessionStatus
  let action: String
  /// Project · branch · time.
  let meta: String
}

/// The usage meter in the toolbar: how much of the plan window is used and when it resets.
struct UsageState {
  let percent: Int
  let resetsIn: String
}

/// What the detail column shows.
enum ShellScreen: String {
  case session
  case overview
}

/// The right panel's views, in the order of the toolbar's panel buttons and … menu.
enum InspectorView: String, CaseIterable, Identifiable {
  case browser
  case git
  case worktree
  case files
  case terminal
  case simulator

  var id: Self { self }

  var symbol: String {
    switch self {
    case .browser: "safari"
    case .git: "arrow.trianglehead.branch"
    case .worktree: "arrow.trianglehead.pull"
    case .files: "folder"
    case .terminal: "apple.terminal"
    case .simulator: "iphone"
    }
  }

  var title: LocalizedStringResource {
    switch self {
    case .browser: "浏览器"
    case .git: "Git"
    case .worktree: "Worktree"
    case .files: "文件"
    case .terminal: "终端"
    case .simulator: "模拟器"
    }
  }
}

struct ShellState {
  var groups: [ProjectGroupState]
  var tabs: [SessionTabState]
  var board: [BoardTileState]
  var usage: UsageState
}
