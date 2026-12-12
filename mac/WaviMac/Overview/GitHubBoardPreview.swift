// 看板 · GitHub for `-WaviPreview` (Figma 77′B / 77′F): acme-web's open issues and PRs as gh would print them, parsed by
// WaviKit like the real answers; terminal-reborn is not on GitHub. Titles, people and times are drawn data.
import Foundation
import WaviKit

enum GitHubBoardPreview {
  static let projects: [(id: String, name: String, root: String)] = [
    ("acme-web", "acme-web", "/Users/preview/code/acme-web"),
    ("terminal-reborn", "terminal-reborn", "/Users/preview/code/terminal-reborn"),
  ]

  private static let repo = GitHubRepo(host: "github.com", owner: "acme", name: "web")

  private static func json(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
  }

  private static func iso(_ minutesAgo: Double) -> String {
    Date(timeIntervalSinceNow: -minutesAgo * 60).ISO8601Format()
  }

  private static var issues: [BoardItem] {
    GitHubBoard.parseIssueList(
      json(
        """
        [{"number":48,"title":"登录页在 Safari 下无法保持会话","url":"https://github.com/acme/web/issues/48",
          "author":{"login":"jacoy"},"labels":[],"comments":[{}],"updatedAt":"\(iso(42))"},
         {"number":47,"title":"README 的安装步骤过时","url":"https://github.com/acme/web/issues/47",
          "author":{"login":"mlin"},"labels":[],"comments":[],"updatedAt":"\(iso(180))"},
         {"number":45,"title":"刷新 token 时偶发 401","url":"https://github.com/acme/web/issues/45",
          "author":{"login":"jacoy"},"labels":[],"comments":[],"updatedAt":"\(iso(1500))"},
         {"number":44,"title":"暗色模式下表格边框看不见","url":"https://github.com/acme/web/issues/44",
          "author":{"login":"mlin"},"labels":[],"comments":[{},{},{}],"updatedAt":"\(iso(2 * 1440 + 30))"}]
        """))
  }

  private static var prs: [BoardPr] {
    GitHubBoard.parsePrList(
      json(
        """
        [{"number":142,"title":"Cookie 会话迁移","url":"https://github.com/acme/web/pull/142",
          "author":{"login":"jacoy"},"labels":[],"comments":[],"updatedAt":"\(iso(12))","isDraft":true,
          "reviewDecision":"","reviewRequests":[],
          "statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}]},
         {"number":139,"title":"升级 vite 到 6.3","url":"https://github.com/acme/web/pull/139",
          "author":{"login":"jacoy"},"labels":[],"comments":[],"updatedAt":"\(iso(1440 + 20))","isDraft":false,
          "reviewDecision":"","reviewRequests":[],"statusCheckRollup":[]}]
        """), viewer: "preview", lang: GitHubBoardModel.lang)
  }

  /// 自动领取's records (Figma 146C): #47 waits for a slot, #45's report waits for review.
  static var records: [IssueRecord] {
    func record(_ number: Int, _ title: String, _ state: IssueState, session: String?) -> IssueRecord {
      IssueRecord(
        key: "github.com/acme/web#\(number)", projectId: "acme-web", repo: "github.com/acme/web", number: number,
        title: title, url: "https://github.com/acme/web/issues/\(number)", author: "jacoy", createdAt: 0,
        claimedAt: 0, state: state, sessionId: session, rounds: 0)
    }
    return [
      record(48, "登录页在 Safari 下无法保持会话", .working, session: "cookie"),
      record(47, "README 的安装步骤过时", .queued, session: nil),
      record(45, "刷新 token 时偶发 401", .awaiting, session: "login-tests"),
    ]
  }

  /// The sessions started on the issues: #48's runs, #45's has finished its turn.
  @MainActor static var linked: [String: PersistedSession] {
    let text = """
      {"version":\(WorkspaceFile.version),"projects":[{"id":"acme-web","name":"acme-web","rootPath":"/Users/preview/code/acme-web"}],
       "worktrees":[{"id":"w1","projectId":"acme-web","path":"/Users/preview/code/acme-web","branch":"main",
         "baseBranch":"main","isMain":true}],
       "sessions":[
         {"id":"cookie","worktreeId":"w1","kind":"claude","title":"修 Safari 登录态","startedAt":1,
          "github":{"repo":"github.com/acme/web","kind":"issue","number":48}},
         {"id":"login-tests","worktreeId":"w1","kind":"codex","title":"修 refresh 的 401","startedAt":1,
          "github":{"repo":"github.com/acme/web","kind":"issue","number":45}}]}
      """
    guard let file = WorkspaceFile.sanitize(OrderedJSON.parse(text), now: 1) else { return [:] }
    return GitHubBoardModel.linkedSessions(file)
  }

  static var loads: [String: GitHubBoardModel.Load] {
    [
      projects[0].root: .init(loading: false, list: .ready(.ok(repo: repo, issues: issues, prs: prs))),
      projects[1].root: .init(loading: false, list: .ready(.notGitHub)),
    ]
  }

  static func detail(_ item: GitHubBoardModel.OpenItem) -> BoardDetailResult {
    let title =
      (issues.first { $0.number == item.number }?.title ?? prs.first { $0.item.number == item.number }?.item.title)
      ?? ""
    return .ok(
      BoardDetail(
        kind: item.kind, repo: repo, number: item.number, title: title,
        url: "https://github.com/acme/web/\(item.kind == .pr ? "pull" : "issues")/\(item.number)", state: .open,
        author: "lin", createdAt: Date().timeIntervalSince1970 * 1000 - 3 * 3_600_000, labels: ["auth"],
        assignees: ["preview"], body: "复现：Safari 17，登录后刷新页面，`refresh` 接口返回 401。\n\n期望：保持登录。",
        comments: [
          BoardComment(author: "mo", createdAt: Date().timeIntervalSince1970 * 1000 - 3_600_000, body: "我这边也能复现。")
        ],
        commentCount: 1))
  }
}
