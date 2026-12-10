// The pure parts of src/main/issue-watch/github.ts (自动领取, PRD F26): which logins may become an API path, and the
// label's `labeled` events in an issue's timeline. gh's own text (stripControl, isRateLimited, isSignedOut, the remote
// parsing) is PullRequests' and PullRequestRules', as in the TS. Every check is on UTF-16 units, as JavaScript does.
import Foundation

public enum IssueWatchGitHubText {
  // MARK: Logins and the label timeline (src/main/issue-watch/github.ts)

  /// A login from GitHub, safe to put into an API path (letters, digits and single hyphens):
  /// `/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,98}[A-Za-z0-9])?$/`.
  public static func isLogin(_ raw: String) -> Bool {
    let u = Array(raw.utf16)
    guard let first = u.first, let last = u.last, u.count <= 100, JSCheck.isAlnum(first), JSCheck.isAlnum(last) else {
      return false
    }
    return u.allSatisfy { JSCheck.isAlnum($0) || $0 == 0x2D }
  }

  /// The timeline's `labeled` events for `label` (`gh api …/timeline --paginate --slurp`: pages of events), the last
  /// 500 events looked at, newest first.
  public static func labeledEvents(_ pages: OrderedJSON?, label: String) -> [(actor: String, at: Double)] {
    let events = (pages?.array ?? []).flatMap { page in page.array ?? [page] }.suffix(500)
    let hits: [(actor: String, at: Double)] = events.compactMap { event in
      guard let e = event.object, e["event"] == .string("labeled") else { return nil }
      guard let named = e["label"]?.object?["name"]?.string, named.jsEquals(label),
        let actor = e["actor"]?.object?["login"]?.string, let created = e["created_at"]?.string,
        let at = JSDate.parse(created)
      else { return nil }
      return (actor, at)
    }
    return UsageStats.stableSorted(hits) { $1.at - $0.at }
  }
}

/// The words of the watcher and its gh calls (src/main/issue-watch/watcher.ts, github.ts), for WaviCore.
public enum IssueWatchMessage {
  public static func notClaimed(_ lang: Lang) -> String { localized("这个 issue 不在自动领取的记录里", lang) }
  public static func notWorking(_ lang: Lang) -> String { localized("这个 issue 现在不在能验收的状态", lang) }
  public static func alreadyAccepting(_ lang: Lang) -> String { localized("验收已经在跑", lang) }
  public static func projectGone(_ lang: Lang) -> String { localized("项目不在了", lang) }
  public static func worktreeGone(_ lang: Lang) -> String { localized("worktree 不在了", lang) }
  public static func acceptCrashed(_ why: String, _ lang: Lang) -> String { localized("验收命令没能运行：\(why)", lang) }
  public static func assignFailed(_ why: String, _ lang: Lang) -> String { localized("指派失败：\(why)", lang) }
  public static func eyesFailed(_ why: String, _ lang: Lang) -> String { localized("没能加 👀：\(why)", lang) }
  /// Between the two notes of a claim that failed twice.
  public static func bothFailed(_ lang: Lang) -> String { lang == .zh ? "；" : "; " }
}
