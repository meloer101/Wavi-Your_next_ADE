// What the ⌘K palette lists (the Electron app's entries.ts): every session in sidebar order, then the actions the
// native app can run now, in Figma 138E's order. The Electron app's other entries come with their features: 新建
// Claude Code / Codex 会话, 新建终端, 打开项目…, 定时任务, the Git group (切换分支… in 138E, the merge chain's steps) and
// 历史 (archived worktrees).
import Foundation

/// The palette's groups, in the order they lead on ties and on the empty query.
enum PaletteSection: Int {
  case sessions
  case actions
}

enum PaletteTarget: Equatable {
  case session(String)
  case newSession
  case toggleSidebar
  case settings
  case overview
  case inspector(InspectorView)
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
  /// The secondary text: the project for a session, 右侧栏 for a panel view.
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

extension ShellState {
  /// Sessions, then actions. A sidebar row lists its worktree's tabs in tab order (⌘K stays per session, PRD v1.296).
  func paletteEntries() -> [PaletteEntry] {
    var seen = Set<String>()
    var sessions: [PaletteEntry] = []
    for group in groups {
      for row in group.rows {
        let tabs = worktrees.first { $0.tabs.contains { $0.id == row.id } }?.tabs.map(\.id) ?? [row.id]
        for id in tabs where seen.insert(id).inserted {
          sessions.append(sessionEntry(id, project: group.name))
        }
      }
    }
    return sessions + actionEntries()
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
        MatchField(key: "status", text: Self.statusWord(status), weight: 1),
      ])
  }

  private func actionEntries() -> [PaletteEntry] {
    let panel = String(localized: "右侧栏")
    return [
      action(
        .newSession, String(localized: "新建会话"), symbol: "square.and.pencil", shortcut: "⌘N",
        keywords: "new session worktree branch xinjian huihua"),
      action(
        .toggleSidebar, String(localized: "显示或隐藏侧栏"), symbol: "sidebar.left", shortcut: "⌃⌘S",
        keywords: "toggle show hide sidebar 侧栏 cebian"),
      action(
        .settings, String(localized: "打开设置"), symbol: "gearshape", shortcut: "⌘,",
        keywords: "settings preferences 设置 shezhi"),
      action(
        .overview, String(localized: "总览"), symbol: "square.grid.2x2",
        keywords: "overview kanban board status progress 看板 进度 zonglan"),
    ]
      + InspectorView.allCases.map { view in
        action(
          .inspector(view), String(localized: view.title), symbol: view.symbol, detail: panel,
          keywords: "right panel \(view.rawValue) \(Self.panelKeywords[view] ?? "") 右侧栏 youcelan")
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

  /// Each language's words for the panel views, Chinese with its pinyin, so a search in either language finds them.
  private static let panelKeywords: [InspectorView: String] = [
    .browser: "browser web 浏览器 liulanqi",
    .git: "changes commit diff 变更 提交",
    .worktree: "branch 分支 fenzhi",
    .files: "files 文件 wenjian",
    .terminal: "terminal shell 终端 zhongduan",
    .simulator: "ios iphone simulator 模拟器 moniqi",
  ]

  private static func agentName(_ agent: AgentMarkKind) -> String {
    switch agent {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .gemini: "Gemini CLI"
    case .shell: "Shell"
    }
  }

  private static func statusWord(_ status: SessionStatus) -> String {
    switch status {
    case .waiting: String(localized: "等你处理")
    case .running: String(localized: "运行中")
    case .done: String(localized: "已完成")
    case .idle: String(localized: "空闲")
    }
  }
}
