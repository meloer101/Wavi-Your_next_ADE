// The sessions shown in Figma 138A / 138B / 138G (Screens 2, section 138), until WaviCore's models feed the shell.
// Titles, actions and times are session data, not interface text, so they stay as written. The two terminal-reborn
// sessions are CLI sessions (138B): they run the user's login shell in this checkout.
import Foundation
import WaviKit

extension ShellState {
  static let preview = ShellState(
    groups: [
      ProjectGroupState(
        id: "acme-web",
        name: "acme-web",
        rows: [
          SessionRowState(
            id: "cookie", title: "Cookie 会话迁移", agent: .claude, status: .running,
            action: "运行 pnpm vitest run server/auth", time: "4 分钟",
            worktreePath: PreviewData.cookieWorktree, branch: "jacoy/cookie-auth"),
          SessionRowState(
            id: "login-tests", title: "登录接口测试", agent: .codex, status: .done,
            action: "已完成 · 12 个文件", time: "18 分钟",
            worktreePath: PreviewData.loginWorktree, branch: "jacoy/login-tests"),
          SessionRowState(
            id: "storage", title: "移除 localStorage 读写", agent: .claude, status: .waiting,
            action: "等你确认：运行 pnpm lint", time: "2 分钟"),
          SessionRowState(
            id: "middleware", title: "梳理 auth 中间件的调用链", agent: .gemini, status: .running,
            action: "读取 src/middleware/auth.ts", time: "40 秒"),
        ]),
      ProjectGroupState(
        id: "terminal-reborn",
        name: "terminal-reborn",
        folder: checkout,
        rows: [
          SessionRowState(
            id: "tabs", title: "Worktree 多会话标签页", agent: .codex, status: .running,
            action: "编辑 src/renderer/tabs.ts", time: "1 分钟", cli: true),
          SessionRowState(
            id: "sidebar", title: "侧栏状态聚合", agent: .shell, status: .idle,
            action: "空闲 · main", time: "3 小时", cli: true),
        ]),
    ],
    worktrees: [
      WorktreeState(
        tabs: [
          SessionTabState(id: "cookie", title: "Cookie 会话迁移", status: .running),
          SessionTabState(id: "review", title: "审一遍 refresh 的改动", status: .done),
          SessionTabState(id: "auth-tests", title: "补 auth 的测试", status: .waiting),
        ]),
      WorktreeState(
        tabs: [
          SessionTabState(id: "tabs", title: "Worktree 多会话标签页", status: .running),
          SessionTabState(id: "sidebar", title: "侧栏状态聚合", status: .idle),
        ]),
    ],
    board: [
      BoardTileState(
        id: "storage", title: "移除 localStorage 读写", agent: .claude, status: .waiting,
        action: "等你确认：运行 pnpm lint", meta: "acme-web · jacoy/storage", since: ago(120)),
      BoardTileState(
        id: "auth-tests", title: "补 auth 的测试", agent: .claude, status: .waiting,
        action: "等你回答：mock 用 msw 还是 nock", meta: "acme-web · jacoy/auth-tests", since: ago(360)),
      BoardTileState(
        id: "cookie", title: "Cookie 会话迁移", agent: .claude, status: .running,
        action: "运行 pnpm vitest run server/auth", meta: "acme-web · jacoy/cookie", since: ago(240)),
      BoardTileState(
        id: "middleware", title: "梳理 auth 中间件的调用链", agent: .gemini, status: .running,
        action: "读取 src/middleware/auth.ts", meta: "acme-web · main", since: ago(40)),
      BoardTileState(
        id: "tabs", title: "Worktree 多会话标签页", agent: .codex, status: .running,
        action: "编辑 src/renderer/tabs.ts", meta: "terminal-reborn · jacoy/tabs", since: ago(60)),
      BoardTileState(
        id: "login-tests", title: "登录接口测试", agent: .codex, status: .done,
        action: "改了 12 个文件", meta: "acme-web · jacoy/login-tests", since: ago(1080),
        stat: "+184 −40"),
      BoardTileState(
        id: "review", title: "审一遍 refresh 的改动", agent: .claude, status: .done,
        action: "3 条建议", meta: "acme-web · jacoy/cookie", since: ago(1500)),
      BoardTileState(
        id: "sidebar", title: "侧栏状态聚合", agent: .shell, status: .idle,
        action: "空闲", meta: "terminal-reborn · main", since: ago(10800)),
    ]
  )
}

/// This checkout (mac/WaviMac/Preview/ → the repository root), where the preview's terminal-reborn terminals start;
/// a Release build carries no build machine's path and starts them in the home folder.
#if DEBUG
  private let checkout: String? = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
#else
  private let checkout: String? = nil
#endif

/// The preview's PRs (Figma 141I): the worktrees two acme-web rows stand for, and what the PR poll says of them.
enum PreviewData {
  static let cookieWorktree = "/preview/acme-web/cookie-auth"
  static let loginWorktree = "/preview/acme-web/login-tests"

  static var prStatuses: [PrStatus] {
    let passing = ChecksSummary(state: .passing, total: 4, passed: 4, pending: 0, failing: [])
    return [
      PrStatus(
        worktree: cookieWorktree, branch: "jacoy/cookie-auth",
        pr: PullRequestInfo(number: 128, state: .open, url: "https://github.com/acme/web/pull/128", checks: passing)),
      PrStatus(
        worktree: loginWorktree, branch: "jacoy/login-tests",
        pr: PullRequestInfo(number: 131, state: .open, url: "https://github.com/acme/web/pull/131", checks: passing),
        error: PrStatus.PollError(message: "gh: HTTP 502", since: 0)),
    ]
  }
}

/// The preview's card times: `seconds` before the app started, epoch ms.
private func ago(_ seconds: Double) -> Double { (Date().timeIntervalSince1970 - seconds) * 1000 }
