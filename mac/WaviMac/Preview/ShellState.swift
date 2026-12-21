// View state of the main window shell (ROADMAP N3 unit 1). Plain values: WorkspaceStore builds them from the
// workspace, PreviewData with `-WaviPreview`.
import SwiftUI
import WaviKit

/// A session's live status as drawn (PRD §3.2). Every status has its own shape, never only a colour.
enum SessionStatus {
  case waiting
  case running
  case done
  case idle
  /// The agent failed (crash, API error); counted as waiting on you.
  case error
  /// The session's process ended.
  case exited

  /// Most urgent first (session-status.ts STATUS_ORDER): the sidebar's 按状态 groups and the most urgent of several
  /// sessions.
  static let boardOrder: [SessionStatus] = [.waiting, .error, .done, .running, .idle, .exited]
  /// The overview's columns, the Electron board's GROUP_ORDER (overview/model.ts, PRD v1.325 ②): 运行中 before
  /// 已完成; 已退出 is drawn only while it has sessions.
  static let overviewOrder: [SessionStatus] = [.waiting, .error, .running, .done, .idle, .exited]

  var symbol: String {
    switch self {
    case .waiting: "exclamationmark.circle.fill"
    case .running: "progress.indicator"
    case .done: "checkmark.circle.fill"
    case .idle: "circle"
    case .error: "xmark.circle.fill"
    case .exited: "minus.circle"
    }
  }

  var tint: Color {
    switch self {
    case .waiting: .pink
    case .running: .blue
    case .done: .green
    case .idle, .exited: Color(nsColor: .tertiaryLabelColor)
    case .error: .red
    }
  }

  /// The status as the workspace file saves it (collapsedStatusGroups).
  var stored: WaviKit.SessionStatus {
    switch self {
    case .waiting: .needsYou
    case .running: .running
    case .done: .doneUnread
    case .idle: .idle
    case .error: .error
    case .exited: .exited
    }
  }

  /// The overview column title, and the glyph's accessibility label.
  var title: LocalizedStringKey { LocalizedStringKey(word) }

  /// The status in words, in the interface language (what ⌘K and the overview filter match).
  var word: String {
    switch self {
    case .waiting: String(ui: "等你处理")
    case .running: String(ui: "运行中")
    case .done: String(ui: "已完成")
    case .idle: String(ui: "空闲")
    case .error: String(ui: "出错")
    case .exited: String(ui: "已退出")
    }
  }
}

/// Which mark a session shows: an agent's logo from the asset catalog, or an SF Symbol for the shell.
enum AgentMarkKind: Equatable {
  case claude
  case codex
  case gemini
  /// Any other agent CLI.
  case other(CliAgent)
  case shell

  init(_ kind: AgentKind) {
    switch kind {
    case .agent(.claude): self = .claude
    case .agent(.codex): self = .codex
    case .agent(.gemini): self = .gemini
    case .agent(let agent): self = .other(agent)
    case .shell: self = .shell
    }
  }

  /// The agent CLI, nil for the shell.
  var cli: CliAgent? {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .gemini: .gemini
    case .other(let agent): agent
    case .shell: nil
    }
  }
}

struct SessionRowState: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let agent: AgentMarkKind
  let status: SessionStatus
  /// The current action, or the last result when the session has stopped.
  let action: String
  let time: String
  /// A CLI session: a terminal in the session column (Figma 138B) instead of the transcript.
  var cli = false
  /// Its worktree's folder and branch: the row's PR tag (Figma 141I) is the PR poll's for that folder.
  var worktreePath: String?
  var branch = ""
  /// The worktree's tabs (the row stands for all of them, PRD v1.296) and who dispatched each (PRD F21).
  var tabs: [String] = []
  var dispatchedBy: [String: String] = [:]
  /// Opened by a 定时任务 (PRD F24): the third line reads `定时 · <worktree>` (Figma 142K, 164A).
  var scheduled = false
  /// Its project's leader (PRD F21 v1.198): the third line reads `leader · <worktree>` (Figma 148C, 164A).
  var leader = false
  /// Its worktree is the project's main checkout: the third line names the branch, not the folder (the project's name).
  var mainCheckout = false
  /// In the store's sidebar model (`WorkspaceStore.sidebar`): the worktree the row stands for and each of its tabs as
  /// a row of its own, in tab order. The model's row is its first tab and does not change when another tab is shown;
  /// the sidebar draws the member its worktree shows (`WorkspaceStore.shownRow`), so a switch reruns that row only
  /// (ROADMAP P14). Nil and empty in `shell`, whose rows are the shown tabs already, and in the preview.
  var worktreeId: String?
  /// The project the worktree belongs to (PRD v1.378): pinned rows are listed outside their project's group.
  var projectId: String?
  var members: [SessionRowState] = []
  // What SessionTabs works out as it draws (sidebar/model.ts `withChildrenNested`): the nesting, the title drawn, the
  // members' fold row and the lines under the row.
  var depth = 0
  var shownTitle: String?
  var fold: FoldRow?
  var after: [SideRow] = []

  /// The row as its worktree shows tab `id`: that member, the first one when `id` is none of them; itself when it has
  /// no members.
  func member(_ id: String?) -> SessionRowState {
    members.first { $0.id == id } ?? members.first ?? self
  }
}

struct ProjectGroupState: Identifiable, Equatable {
  let id: String
  let name: String
  /// Where the project's terminals start; nil or a missing folder means the home folder (the daemon's resolveCwd).
  var folder: String?
  let rows: [SessionRowState]
}

/// One worktree's sessions as the toolbar shows them.
struct WorktreeState: Equatable {
  let tabs: [SessionTabState]
}

struct SessionTabState: Identifiable, Equatable {
  let id: String
  let title: String
  let status: SessionStatus
}

struct BoardTileState: Identifiable, Equatable {
  let id: String
  let title: String
  let agent: AgentMarkKind
  let status: SessionStatus
  let action: String
  /// Project · branch; the card adds the time.
  let meta: String
  /// Since when the card's time counts (epoch ms, StatusRules.since); nil shows none.
  var since: Double?
  /// The lines the worktree changed, `+N −M` (overview/model.ts `stat`); the card shows it only while 已完成.
  var stat = ""

  /// The project, the first part of `meta`: what the overview filter's `p:` matches.
  var project: String { meta.components(separatedBy: " · ").first ?? "" }

  /// What the card writes after its action (PRD v1.327 ②): the change count on a 已完成 card, nothing on the others.
  var shownStat: String { status == .done ? stat : "" }

  /// `+N −M` for a worktree's changed lines, empty when it changed none.
  static func stat(added: Int, removed: Int) -> String {
    added + removed > 0 ? "+\(added) −\(removed)" : ""
  }
}

/// What the detail column shows.
enum ShellScreen: String {
  case session
  case overview
}

/// The right panel's views, in the order of the toolbar's … row.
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

/// Equatable, so the store publishes it only when it changed (WorkspaceStore.set).
struct ShellState: Equatable {
  var groups: [ProjectGroupState]
  var worktrees: [WorktreeState]
  var board: [BoardTileState]
  /// Sessions whose members are drawn under them (workspace.json `expandedGroups`, PRD v1.243).
  var expandedGroups: Set<String> = []
  /// Pinned worktree rows, in pinned order (PRD v1.378): drawn above the projects, not in their project's group.
  var pinned: [SessionRowState] = []

  /// The worktree a session (sidebar row or tab) belongs to; the first one when none lists it, no tabs when there is
  /// none.
  func worktree(of session: String?) -> WorktreeState {
    worktrees.first { $0.tabs.contains { $0.id == session } } ?? worktrees.first
      ?? WorktreeState(tabs: [])
  }

  func row(_ id: String?) -> SessionRowState? {
    groups.lazy.flatMap(\.rows).first { $0.id == id }
  }

  func group(of id: String?) -> ProjectGroupState? {
    groups.first { $0.rows.contains { $0.id == id } }
  }

  /// A sidebar model with each row as its worktree shows it (`shown`: the worktree's saved tab), what `shell` is.
  func showing(_ shown: (String) -> String?) -> ShellState {
    var state = self
    func shownRow(_ row: SessionRowState) -> SessionRowState {
      var out = row.member(row.worktreeId.flatMap(shown))
      out.worktreeId = row.worktreeId
      out.projectId = row.projectId
      return out
    }
    state.groups = groups.map { group in
      ProjectGroupState(id: group.id, name: group.name, folder: group.folder, rows: group.rows.map(shownRow))
    }
    state.pinned = pinned.map(shownRow)
    return state
  }
}
