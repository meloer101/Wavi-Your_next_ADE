// The pure parts of src/main/issue-watch/github.ts (自动领取, PRD F26): logins and the label timeline read (no TS
// export to vector; checked against hand-written cases). gh's own text is replayed by PullRequestsTests and
// PullRequestRulesTests, which hold the cases this file used to.
import Foundation
import Testing

@testable import WaviKit

@Test private func issueWatchLogins() {
  for ok in ["a", "ab", "a-b", "A1", String(repeating: "a", count: 100)] {
    #expect(IssueWatchGitHubText.isLogin(ok), "\(ok)")
  }
  for bad in ["", "-a", "a-", "a_b", "a b", "a/b", String(repeating: "a", count: 101), "é"] {
    #expect(!IssueWatchGitHubText.isLogin(bad), "\(bad)")
  }
}

@Test private func issueWatchLabeledEvents() {
  let pages = OrderedJSON.parse(
    """
    [[{"event":"labeled","label":{"name":"wavi"},"actor":{"login":"bob"},"created_at":"2026-11-10T12:00:00Z"},
      {"event":"unlabeled","label":{"name":"wavi"},"actor":{"login":"x"},"created_at":"2026-11-10T13:00:00Z"},
      {"event":"labeled","label":{"name":"bug"},"actor":{"login":"x"},"created_at":"2026-11-10T14:00:00Z"}],
     [{"event":"labeled","label":{"name":"wavi"},"actor":{"login":"carol"},"created_at":"2026-11-10T15:00:00Z"},
      {"event":"labeled","label":{"name":"wavi"},"actor":{"login":7},"created_at":"2026-11-10T16:00:00Z"},
      {"event":"labeled","label":{"name":"wavi"},"actor":{"login":"dan"},"created_at":"not a date"},
      {"event":"labeled","label":["wavi"],"actor":{"login":"eve"},"created_at":"2026-11-10T17:00:00Z"}],
     {"event":"labeled","label":{"name":"wavi"},"actor":{"login":"flat"},"created_at":"2026-11-10T11:00:00Z"},
     null]
    """)
  let hits = IssueWatchGitHubText.labeledEvents(pages, label: "wavi")
  #expect(hits.map(\.actor) == ["carol", "bob", "flat"])
  #expect(hits.first?.at == JSDate.parse("2026-11-10T15:00:00Z"))
  #expect(IssueWatchGitHubText.labeledEvents(OrderedJSON.parse("{}"), label: "wavi").isEmpty)
}
