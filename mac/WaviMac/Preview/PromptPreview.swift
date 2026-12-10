// What the preview's agents wait on, until the GUI drivers ask: 移除 localStorage 读写 waits to run pnpm lint and 补 auth
// 的测试 on a question, as their rows and tiles say (PreviewData). `-WaviPrompt permission|question` (Debug builds only)
// puts Figma 138C's or 138D's prompt on Cookie 会话迁移, the session shown first, and marks it waiting. Prompts, options
// and commands are session data, not interface text, so they stay as written.
import Foundation

enum PromptPreview: String {
  /// Figma 138C.
  case permission
  /// Figma 138D.
  case question

  /// `-WaviPrompt permission|question`.
  static var launch: PromptPreview? {
    #if DEBUG
      UserDefaults.standard.string(forKey: "WaviPrompt").flatMap(PromptPreview.init(rawValue:))
    #else
      nil
    #endif
  }

  /// The sidebar's line for the session it waits in (138C / 138D).
  fileprivate var action: String {
    switch self {
    case .permission: "等你确认：运行 pnpm vitest run server/auth"
    case .question: "等你回答：refresh 失败时怎么处理？"
    }
  }

  static let session = "cookie"
}

extension PromptStore {
  static func preview(_ chats: ChatStore) -> PromptStore {
    let store = PromptStore()
    store.ask(
      "storage", .permission(id: "storage-lint", tool: "Bash", detail: "pnpm lint", options: claudeOptions("pnpm")))
    store.ask(
      "auth-tests",
      .question(
        id: "auth-tests-mock",
        questions: [
          QuestionItem(
            question: "mock 用 msw 还是 nock？",
            options: [
              .init(label: "msw", description: "在网络层拦截，浏览器端的测试也能用"),
              .init(label: "nock", description: "只拦 Node 的 http，配置更少"),
            ])
        ]))
    switch PromptPreview.launch {
    case .permission:
      store.ask(
        PromptPreview.session,
        .permission(
          id: "cookie-vitest", tool: "Bash", detail: "pnpm vitest run server/auth",
          options: claudeOptions("pnpm vitest")
        ))
    case .question:
      store.ask(
        PromptPreview.session,
        .question(
          id: "cookie-refresh",
          questions: [
            QuestionItem(
              question: "refresh 失败时怎么处理？",
              options: [
                .init(label: "回登录页", description: "清掉 cookie，跳回登录页"),
                .init(label: "静默重试一次", description: "失败了再回登录页"),
                .init(label: "留在当前页", description: "顶部提示重新登录"),
              ]),
            QuestionItem(
              question: "重试之间等多久？",
              options: [
                .init(label: "不等", description: "马上重试"),
                .init(label: "1 秒"),
                .init(label: "指数退避", description: "1、2、4 秒"),
              ]),
          ]))
      // 138D: the test run has finished; the agent asks before going on.
      let session = chats.session(PromptPreview.session)
      session.items = session.items.map { item in
        guard case .tool("b1", let name, let arg, _, let diff, let todos) = item else { return item }
        return .tool(id: "b1", name: name, arg: arg, state: .ok, diff: diff, todos: todos)
      }
    case nil:
      break
    }
    return store
  }

  /// Claude Code's three answers to a permission request.
  private static func claudeOptions(_ command: String) -> [PermissionOption] {
    [
      PermissionOption(id: "allow", label: "Yes", kind: .allowOnce),
      PermissionOption(
        id: "allow-always", label: "Yes, and don't ask again for \(command) commands in this project",
        kind: .allowAlways),
      PermissionOption(id: "reject", label: "No", kind: .rejectOnce),
    ]
  }
}

extension ShellState {
  /// The shell with `-WaviPrompt`'s session waiting (138C / 138D: its row, tab and tile); unchanged without it.
  func prompted() -> ShellState {
    guard let shown = PromptPreview.launch else { return self }
    let id = PromptPreview.session
    var state = self
    state.groups = groups.map { group in
      ProjectGroupState(
        id: group.id, name: group.name, folder: group.folder,
        rows: group.rows.map { row in
          guard row.id == id else { return row }
          return SessionRowState(
            id: row.id, title: row.title, agent: row.agent, status: .waiting, action: shown.action, time: row.time,
            cli: row.cli)
        })
    }
    state.worktrees = worktrees.map { worktree in
      WorktreeState(
        tabs: worktree.tabs.map { $0.id == id ? SessionTabState(id: $0.id, title: $0.title, status: .waiting) : $0 },
        gitStep: worktree.gitStep)
    }
    state.board = board.map { tile in
      guard tile.id == id else { return tile }
      return BoardTileState(
        id: tile.id, title: tile.title, agent: tile.agent, status: .waiting, action: shown.action, meta: tile.meta)
    }
    return state
  }
}
