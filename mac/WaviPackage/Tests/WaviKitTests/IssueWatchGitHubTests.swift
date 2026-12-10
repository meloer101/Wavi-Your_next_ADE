// Replays Vectors/issue-watch-github.json (src/main/issue-watch/github.vectors.test.ts): the gh-text helpers 自动领取
// (PRD F26) ported for itself, and the label timeline read (no TS export to vector; checked against hand-written cases).
import Foundation
import Testing

@testable import WaviKit

private struct GitHubVectors: Decodable, Sendable {
  struct Text: Decodable, Sendable {
    let input: String
    let out: String
  }
  struct Flag: Decodable, Sendable {
    let input: String
    let out: Bool
  }
  struct Last: Decodable, Sendable {
    let text: String
    let lines: Int
    let max: Int
    let out: String
  }
  struct Repo: Decodable, Sendable {
    let host: String
    let owner: String
    let name: String
  }
  struct Remote: Decodable, Sendable {
    let url: String
    let out: Repo?
  }
  struct Resolved: Decodable, Sendable {
    let output: String
    let out: String?
  }
  struct Hosts: Decodable, Sendable {
    let printed: String
    let out: [String]
  }

  let stripControl: [Text]
  let isRateLimited: [Flag]
  let isSignedOut: [Flag]
  let lastLines: [Last]
  let repoFromRemoteUrl: [Remote]
  let ghResolvedRemote: [Resolved]
  let ghLoggedInHosts: [Hosts]
}

private let vectors = Vectors.load("issue-watch-github", as: GitHubVectors.self)

@Test private func issueWatchStripControl() {
  for v in vectors.stripControl {
    #expect(IssueWatchGitHubText.stripControl(v.input) == v.out, "\(v.input.debugDescription)")
  }
}

@Test private func issueWatchRateLimitAndSignedOut() {
  for v in vectors.isRateLimited { #expect(IssueWatchGitHubText.isRateLimited(v.input) == v.out, "\(v.input)") }
  for v in vectors.isSignedOut { #expect(IssueWatchGitHubText.isSignedOut(v.input) == v.out, "\(v.input)") }
}

@Test private func issueWatchLastLines() {
  for v in vectors.lastLines {
    #expect(IssueWatchGitHubText.lastLines(v.text, lines: v.lines, max: v.max) == v.out, "\(v.text.prefix(30))")
  }
}

@Test private func issueWatchRepoFromRemoteUrl() {
  for v in vectors.repoFromRemoteUrl {
    let repo = IssueWatchGitHubText.repoFromRemoteUrl(v.url)
    let expected = v.out.map { IssueWatchRepo(host: $0.host, owner: $0.owner, name: $0.name) }
    #expect(repo == expected, "\(v.url.debugDescription)")
  }
}

@Test private func issueWatchGhResolvedRemoteAndHosts() {
  for v in vectors.ghResolvedRemote {
    #expect(IssueWatchGitHubText.ghResolvedRemote(v.output) == v.out, "\(v.output.debugDescription)")
  }
  for v in vectors.ghLoggedInHosts {
    #expect(IssueWatchGitHubText.ghLoggedInHosts(v.printed).sorted() == v.out, "\(v.printed.debugDescription)")
  }
}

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
