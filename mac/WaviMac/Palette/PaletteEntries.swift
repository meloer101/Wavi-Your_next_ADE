// What the ⌘K palette lists (the Electron app's entries.ts, Figma 140H): every session in sidebar order, then the
// actions in entries.ts's order (the new-session ones name the project they start in), then Git (the git button's steps
// that can run now, git-actions/palette.ts), then 历史 (archived worktrees, PaletteHistory.swift).
import Foundation
import WaviKit

/// The palette's groups, in the order they lead on ties and on the empty query.
enum PaletteSection: Int {
  case sessions
  case actions
  case git
  case history
}

enum PaletteTarget: Equatable {
  case session(String)
  case newSession
  /// 新建 Claude Code / Codex 会话, 新建终端: in the project's main checkout, no sheet.
  case newAgent(AgentKind)
  case openProject
  case schedules
  case toggleBoard
  case toggleSidebar
  case toggleInspector
  case settings
  /// A step of the git button of the shown session's worktree.
  case git(GitStepId)
  /// An archived worktree (⌘K 历史), by id: restored when run.
  case archived(String)
}

enum PaletteLeading {
  case status(SessionStatus)
  case symbol(String)
}

struct PaletteEntry: Identifiable {
  let id: String
  let section: PaletteSection
  let target: PaletteTarget
  let title: String
  /// The secondary text: the project for a session or a new one, what a git step acts on.
  var detail = ""
  /// The match field the detail is drawn from, for its highlight.
  var detailKey = "detail"
  let leading: PaletteLeading
  /// The same command's shortcut outside the palette.
  var shortcut: String?
  let fields: [MatchField]
}

struct RankedEntry {
  let entry: PaletteEntry
  let score: Double
  /// Highlight ranges by field key.
  let ranges: [String: [Range<Int>]]
}

/// What the actions read of the window: the project new sessions start in, the screen, the git button.
struct PaletteContext {
  /// The shown session's project, else the first one (entries.ts `currentProject`); nil with none.
  var project: String?
  var onBoard = false
  var inspectorOpen = false
  var git: GitButtonState?
}

extension ShellState {
  /// Sessions, then actions, then Git. A sidebar row lists its worktree's tabs in tab order (⌘K stays per session, PRD
  /// v1.296); closed sessions are left out, each on its own (a closed row's open tabs stay).
  func paletteEntries(without closed: Set<String> = [], _ context: PaletteContext = PaletteContext()) -> [PaletteEntry]
  {
    var seen = closed
    var sessions: [PaletteEntry] = []
    for group in groups {
      for row in group.rows {
        let tabs = worktrees.first { $0.tabs.contains { $0.id == row.id } }?.tabs.map(\.id) ?? [row.id]
        for id in tabs where seen.insert(id).inserted {
          sessions.append(sessionEntry(id, project: group.name))
        }
      }
    }
    return sessions + actionEntries(context) + gitEntries(context.git)
  }

  private func sessionEntry(_ id: String, project: String) -> PaletteEntry {
    let row = self.row(id)
    let tab = worktrees.lazy.flatMap(\.tabs).first { $0.id == id }
    let title = row?.title ?? tab?.title ?? id
    let status = row?.status ?? tab?.status ?? .idle
    return PaletteEntry(
      id: "session:\(id)", section: .sessions, target: .session(id), title: title, detail: project,
      detailKey: "project", leading: .status(status),
      fields: [
        MatchField(key: "title", text: title, weight: 3),
        MatchField(key: "project", text: project, weight: 2),
        MatchField(key: "action", text: row?.action ?? "", weight: 1.5),
        MatchField(key: "kind", text: row.map { Self.agentName($0.agent) } ?? "", weight: 1),
        MatchField(key: "status", text: status.word, weight: 1),
      ])
  }

  private func actionEntries(_ context: PaletteContext) -> [PaletteEntry] {
    var entries: [PaletteEntry] = []
    if let project = context.project {
      entries += [
        action(
          .newSession, String(localized: "新建会话…"), symbol: "square.and.pencil", detail: project, shortcut: "⌘N",
          keywords: "new session worktree branch xinjian huihua"),
        action(
          .newAgent(.agent(.claude)), String(localized: "新建 Claude Code 会话"), symbol: "plus", detail: project,
          keywords: "new claude code session"),
        action(
          .newAgent(.agent(.codex)), String(localized: "新建 Codex 会话"), symbol: "plus", detail: project,
          keywords: "new codex session"),
        action(
          .newAgent(.shell), String(localized: "新建终端"), symbol: "apple.terminal", detail: project,
          keywords: "new shell terminal session zhongduan"),
      ]
    }
    return entries + [
      action(
        .openProject, String(localized: "打开项目…"), symbol: "folder.badge.plus", shortcut: "⌘O",
        keywords: "open add project folder dakai xiangmu"),
      action(
        .schedules, String(localized: "定时任务"), symbol: "clock", shortcut: "⇧⌘T",
        keywords: "schedule scheduled task cron loop automation 定时 dingshi renwu"),
      action(
        .toggleBoard, context.onBoard ? String(localized: "关闭看板") : String(localized: "打开看板"),
        symbol: "square.grid.2x2", shortcut: "⇧⌘A",
        keywords: "overview kanban board github issue pr status progress 状态 总览 进度 zonglan"),
      action(
        .toggleSidebar, String(localized: "显示或隐藏侧栏"), symbol: "sidebar.left", shortcut: "⌃⌘S",
        keywords: "toggle show hide sidebar 侧栏 cebian"),
      action(
        .toggleInspector, context.inspectorOpen ? String(localized: "关闭右侧栏") : String(localized: "打开右侧栏"),
        symbol: "sidebar.right", shortcut: "⇧⌘B",
        keywords: "right panel files git browser worktree terminal shell ios simulator 文件 终端 模拟器 浏览器 youcelan"),
      action(
        .settings, String(localized: "打开设置"), symbol: "gearshape", shortcut: "⌘,",
        keywords: "settings preferences 设置 shezhi"),
    ]
  }

  /// git-actions/palette.ts `paletteGitActions`: the diverged branch's step or 批准 first, then the ⌄ menu's steps,
  /// those that can run now; the button's own step shows ⇧⌘M.
  private func gitEntries(_ state: GitButtonState?) -> [PaletteEntry] {
    guard let state else { return [] }
    let primary = state.primary
    typealias Row = (id: GitStepId, label: String, count: GitCount?, blocker: String?)
    let lead: [Row] =
      primary.id == .mergeRemote || primary.id == .approve
      ? [(primary.id, primary.label, primary.count, primary.blocker)] : []
    let rows = lead + state.menu.flatMap { $0 }.map { Row($0.id, $0.label, $0.count, $0.blocker) }
    return rows.filter { $0.blocker == nil }.map { step in
      let count = step.count.map(GitMenu.countText) ?? ""
      return PaletteEntry(
        id: "git:\(step.id.rawValue)", section: .git, target: .git(step.id), title: step.label, detail: count,
        leading: .symbol(GitMenu.symbol(step.id, alert: false)), shortcut: step.id == primary.id ? "⇧⌘M" : nil,
        fields: [
          MatchField(key: "title", text: step.label, weight: 3),
          MatchField(key: "detail", text: count, weight: 1.5),
          MatchField(key: "keywords", text: "git \(step.id.rawValue)", weight: 1),
        ])
    }
  }

  private func action(
    _ target: PaletteTarget, _ title: String, symbol: String, detail: String = "", shortcut: String? = nil,
    keywords: String
  ) -> PaletteEntry {
    PaletteEntry(
      id: "action:\(title)", section: .actions, target: target, title: title, detail: detail, leading: .symbol(symbol),
      shortcut: shortcut,
      fields: [
        MatchField(key: "title", text: title, weight: 3),
        MatchField(key: "detail", text: detail, weight: 1.5),
        MatchField(key: "keywords", text: keywords, weight: 1),
      ])
  }

  private static func agentName(_ agent: AgentMarkKind) -> String {
    agent.cli?.spec.label ?? "Shell"
  }
}
