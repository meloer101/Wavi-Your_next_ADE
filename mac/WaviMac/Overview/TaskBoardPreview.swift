// The cards of Figma 139P (任务看板) and 167B (任务 · 列表), for `-WaviPreview`: titles, actions and times are drawn
// data, not interface text. The bound sessions are the preview's sessions where 138 draws one (cookie, login-tests,
// storage, middleware), so opening a card shows that session; 167B's sessions exist only on its cards.
import Foundation
import WaviCore
import WaviKit

enum TaskBoardPreview {
  private static func card(
    _ seq: Double, _ title: String, project: String = "acme-web", parent: Double? = nil, session: String? = nil,
    pos: TaskPos? = nil, manual: TaskManual = .todo, kind: TaskKind? = nil, priority: TaskPriority? = nil
  ) -> TaskCard {
    TaskCard(
      id: "t\(Int(seq))", seq: seq, projectId: project, parentId: parent.map { "t\(Int($0))" }, title: title,
      sessionId: session, manual: manual, pos: pos, kind: kind, priority: priority, createdAt: seq, updatedAt: seq)
  }

  /// 139P at 100 %, the canvas origin at the canvas's top left: each root where the frame draws it.
  /// 167B's cards sit below 139P's on the canvas.
  static let file = TasksFileData(
    nextSeq: 56,
    tasks: [
      card(12, "登录改成 Cookie 会话", session: "cookie", pos: TaskPos(x: 24, y: 160)),
      card(13, "改 refresh 接口写 Set-Cookie", parent: 12, session: "login-tests", pos: TaskPos(x: 290, y: -120)),
      card(14, "补 Safari 的 SameSite 测试", parent: 12, session: "storage", pos: TaskPos(x: 290, y: 12)),
      card(15, "更新 README 的登录说明", parent: 12, pos: TaskPos(x: 290, y: 144)),
      card(16, "修首页 LCP", session: "lcp", pos: TaskPos(x: 24, y: 480)),
      card(17, "定价页默认年付", pos: TaskPos(x: 24, y: 600)),
      card(18, "补 refresh 的回归测试", parent: 13, session: "middleware", pos: TaskPos(x: 290, y: 30)),
      card(
        52, "登录页在 Safari 下无法保持会话", session: "safari", pos: TaskPos(x: 24, y: 760), kind: .bug,
        priority: .urgent),
      card(47, "README 的安装步骤过时", session: "readme", pos: TaskPos(x: 290, y: 760), priority: .high),
      card(55, "刷新 token 偶发 401", pos: TaskPos(x: 556, y: 760), kind: .bug, priority: .high),
      card(51, "暗色模式下表格边框看不见", pos: TaskPos(x: 822, y: 760), kind: .bug, priority: .low),
      card(
        49, "设置页加导出配置", project: "terminal-reborn", session: "export", pos: TaskPos(x: 24, y: 900),
        priority: .medium),
      card(54, "侧栏会话行支持拖动排序", project: "terminal-reborn", pos: TaskPos(x: 290, y: 900), priority: .medium),
      card(50, "定时任务历史支持按结果筛选", project: "terminal-reborn", pos: TaskPos(x: 556, y: 900)),
      card(40, "去掉旧的设置导入", project: "terminal-reborn", pos: TaskPos(x: 822, y: 900), manual: .done),
    ])

  /// The sessions 139P draws on the cards.
  static func session(_ id: String) -> CardSession? {
    let minutes = { (m: Double) in started - m * 60_000 }
    return switch id {
    case "cookie":
      CardSession(
        status: .running, agent: .claude, action: "运行 pnpm vitest run server/auth", since: minutes(18))
    case "login-tests":
      CardSession(
        status: .doneUnread, agent: .codex, action: "改了 4 个文件 · 检查通过", since: minutes(9))
    case "storage":
      CardSession(
        status: .needsYou, agent: .claude, action: "等你确认：运行 pnpm lint", since: minutes(6))
    case "middleware":
      CardSession(
        status: .running, agent: .gemini, action: "运行 pnpm vitest run server/auth", since: minutes(3))
    case "lcp":
      CardSession(
        status: .error, agent: .gemini, action: "vite build 失败", since: minutes(2))
    case "safari":
      CardSession(status: .running, agent: .claude, action: "修 Safari 登录态", since: minutes(5))
    case "readme":
      CardSession(status: .doneUnread, agent: .codex, action: "+42 −8", since: minutes(12))
    case "export":
      CardSession(status: .needsYou, agent: .claude, action: "运行 pnpm lint", since: minutes(1))
    default: nil
    }
  }

  /// The model column Figma 146F draws for each preview leader.
  static func models(_ agent: CliAgent) -> [GuiConfigValue] {
    switch agent {
    case .claude:
      [
        GuiConfigValue(value: "opus", label: "Opus 5.5"), GuiConfigValue(value: "sonnet", label: "Sonnet 5.5"),
        GuiConfigValue(value: "haiku", label: "Haiku 5.5"),
      ]
    case .codex:
      [
        GuiConfigValue(value: "gpt-5.5", label: "GPT-5.5"),
        GuiConfigValue(value: "gpt-5.5-mini", label: "GPT-5.5 mini"),
      ]
    default: []
    }
  }

  /// 146G's status line and 派发 for #18; the other cards show none.
  static func detailInfo(_ card: TaskCard) -> TaskDetailInfo {
    card.seq == 18
      ? TaskDetailInfo(model: "Opus 5.5", branch: "jacoy/refresh-tests", dispatcher: "Claude Code") : TaskDetailInfo()
  }

  private static let started = WallClock.milliseconds()

  /// 139P's 「动态」, newest first.
  static let events: [TaskActivity.Event] = {
    let at = { (h: Int, m: Int) -> Double in
      let today = Calendar.current.startOfDay(for: Date())
      return (today.timeIntervalSince1970 + Double(h * 3600 + m * 60)) * 1000
    }
    return [
      TaskActivity.Event(id: 5, at: at(14, 11), kind: .error, seq: 16, title: "修首页 LCP"),
      TaskActivity.Event(id: 4, at: at(14, 9), kind: .attention, seq: 14, title: "补 Safari 的 SameSite 测试"),
      TaskActivity.Event(id: 3, at: at(14, 5), kind: .dispatched, seq: 13, title: "改 refresh 接口写 Set-Cookie"),
      TaskActivity.Event(
        id: 2, at: at(14, 2), kind: .split, seq: 13, title: "改 refresh 接口写 Set-Cookie", parentSeq: 12, toSeq: 15),
      TaskActivity.Event(id: 1, at: at(14, 1), kind: .added, seq: 12, title: "登录改成 Cookie 会话"),
    ]
  }()
}
