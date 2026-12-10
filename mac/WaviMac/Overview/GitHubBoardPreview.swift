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
        [{"number":128,"title":"Safari 下登录后刷新会掉线","url":"https://github.com/acme/web/issues/128",
          "author":{"login":"lin"},"labels":[{"name":"bug"},{"name":"auth"}],"comments":[{},{},{}],
          "updatedAt":"\(iso(42))"},
         {"number":121,"title":"首页 LCP 超过 3 秒","url":"https://github.com/acme/web/issues/121",
          "author":{"login":"mo"},"labels":[{"name":"perf"}],"comments":[{}],"updatedAt":"\(iso(180))"},
         {"number":117,"title":"定价页默认改成年付","url":"https://github.com/acme/web/issues/117",
          "author":{"login":"jun"},"labels":[],"comments":[],"updatedAt":"\(iso(1500))"}]
        """))
  }

  private static var prs: [BoardPr] {
    GitHubBoard.parsePrList(
      json(
        """
        [{"number":131,"title":"登录改成 Cookie 会话","url":"https://github.com/acme/web/pull/131",
          "author":{"login":"lin"},"labels":[],"comments":[{},{}],"updatedAt":"\(iso(12))","isDraft":false,
          "reviewDecision":"REVIEW_REQUIRED","reviewRequests":[{"login":"preview"}],
          "statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}]},
         {"number":129,"title":"vite 升到 6","url":"https://github.com/acme/web/pull/129",
          "author":{"login":"mo"},"labels":[{"name":"deps"}],"comments":[],"updatedAt":"\(iso(95))","isDraft":false,
          "reviewDecision":"CHANGES_REQUESTED","reviewRequests":[],
          "statusCheckRollup":[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"FAILURE"}]},
         {"number":126,"title":"草稿：定价页实验","url":"https://github.com/acme/web/pull/126",
          "author":{"login":"jun"},"labels":[],"comments":[],"updatedAt":"\(iso(2000))","isDraft":true,
          "reviewDecision":"","reviewRequests":[],"statusCheckRollup":[]}]
        """), viewer: "preview", lang: GitHubBoardModel.lang)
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
