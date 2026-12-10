// Replays Vectors/github-board.json (src/shared/github-board.vectors.test.ts): the TS shapes of the board's values are
// written here as the JSON the TS `JSON.stringify` gives.
import Testing

@testable import WaviKit

private func int(_ n: Int) -> JSONValue { .number(Double(n)) }
private func strs(_ list: [String]) -> JSONValue { .array(list.map(JSONValue.string)) }
private func opt(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }

extension BoardItem {
  var json: JSONValue {
    .object([
      "kind": .string(kind.rawValue), "number": int(number), "title": .string(title), "url": .string(url),
      "author": .string(author), "labels": strs(labels), "comments": int(comments), "updatedAt": .number(updatedAt),
    ])
  }
}

extension BoardPr {
  var json: JSONValue {
    guard case .object(var o) = item.json else { return .null }
    o["draft"] = .bool(draft)
    o["review"] = opt(review?.rawValue)
    o["reviewRequestedFromMe"] = .bool(reviewRequestedFromMe)
    o["checks"] = checks.json
    return .object(o)
  }
}

extension CheckEntry {
  init(json: JSONValue) {
    self.init(
      name: json["name"]!.string!, verdict: Verdict(rawValue: json["verdict"]!.string!)!,
      startedAt: json["startedAt"]!.number, completedAt: json["completedAt"]!.number)
  }
}

extension BoardDetail {
  var json: JSONValue {
    let prJSON: JSONValue =
      pr.map { p in
        .object([
          "draft": .bool(p.draft), "headRef": .string(p.headRef), "baseRef": .string(p.baseRef),
          "crossRepo": .bool(p.crossRepo), "additions": int(p.additions), "deletions": int(p.deletions),
          "changedFiles": int(p.changedFiles), "review": opt(p.review?.rawValue),
          "checks": .array(p.checks.map(\.json)),
        ])
      } ?? .null
    return .object([
      "kind": .string(kind.rawValue), "repo": repo.json, "number": int(number), "title": .string(title),
      "url": .string(url), "state": .string(state.rawValue), "author": .string(author),
      "createdAt": .number(createdAt), "labels": strs(labels), "assignees": strs(assignees), "body": .string(body),
      "comments": .array(
        comments.map {
          .object(["author": .string($0.author), "createdAt": .number($0.createdAt), "body": .string($0.body)])
        }),
      "commentCount": int(commentCount), "pr": prJSON,
    ])
  }

  init(json j: JSONValue) {
    let pr = j["pr"]!.orNil.map { p in
      BoardDetail.Pr(
        draft: p["draft"]!.bool!, headRef: p["headRef"]!.string!, baseRef: p["baseRef"]!.string!,
        crossRepo: p["crossRepo"]!.bool!, additions: p["additions"]!.int!, deletions: p["deletions"]!.int!,
        changedFiles: p["changedFiles"]!.int!, review: p["review"]!.string.flatMap(ReviewState.init(rawValue:)),
        checks: p["checks"]!.array!.map(CheckEntry.init(json:)))
    }
    self.init(
      kind: GitHubItemKind(rawValue: j["kind"]!.string!)!, repo: GitHubRepo(json: j["repo"]!),
      number: j["number"]!.int!, title: j["title"]!.string!, url: j["url"]!.string!,
      state: State(rawValue: j["state"]!.string!)!, author: j["author"]!.string!, createdAt: j["createdAt"]!.number!,
      labels: j["labels"]!.strings!, assignees: j["assignees"]!.strings!, body: j["body"]!.string!,
      comments: j["comments"]!.array!.map {
        BoardComment(author: $0["author"]!.string!, createdAt: $0["createdAt"]!.number!, body: $0["body"]!.string!)
      }, commentCount: j["commentCount"]!.int!, pr: pr)
  }
}

@Suite struct GitHubBoardTests {
  static let file = "github-board"
  static func cases(_ section: String) -> [VectorCase] { VectorCase.list(file, section) { _, i in "\(section) \(i)" } }
  static let constantsJSON = Vectors.load(file, as: JSONValue.self)["constants"]!

  static func each(_ c: VectorCase, _ body: (Lang, JSONValue) -> Void) {
    body(.zh, c.value["zh"]!)
    body(.en, c.value["en"]!)
  }

  @Test func constants() {
    let c = Self.constantsJSON
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let scopes = GitHubBoard.scopes(lang).map {
        JSONValue.object(["value": .string($0.value.rawValue), "label": .string($0.label)])
      }
      #expect(JSONValue.array(scopes) == c["BOARD_SCOPES"]![key]!)
    }
    #expect(GitHubBoard.listLimit == c["BOARD_LIST_LIMIT"]!.int)
    #expect(GitHubBoard.maxComments == c["MAX_COMMENTS"]!.int)
    #expect(GitHubBoard.maxTask == c["MAX_TASK"]!.int)
    #expect(GitHubBoard.issueListFields == c["ISSUE_LIST_FIELDS"]!.string)
    #expect(GitHubBoard.prListFields == c["PR_LIST_FIELDS"]!.string)
    #expect(GitHubBoard.issueViewFields == c["ISSUE_VIEW_FIELDS"]!.string)
    #expect(GitHubBoard.prViewFields == c["PR_VIEW_FIELDS"]!.string)
  }

  @Test(arguments: cases("parseListRequest")) func parseListRequest(_ c: VectorCase) {
    let out = GitHubBoard.parseListRequest(c.value["raw"]!).map {
      JSONValue.object(["root": .string($0.root), "scope": .string($0.scope.rawValue), "force": .bool($0.force)])
    }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parseItemRequest")) func parseItemRequest(_ c: VectorCase) {
    let out = GitHubBoard.parseItemRequest(c.value["raw"]!).map {
      JSONValue.object(["root": .string($0.root), "kind": .string($0.kind.rawValue), "number": int($0.number)])
    }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parseGitHubLink")) func parseGitHubLink(_ c: VectorCase) {
    let out = GitHubBoard.parseGitHubLink(c.value["raw"]!).map {
      JSONValue.object(["repo": .string($0.repo), "kind": .string($0.kind.rawValue), "number": int($0.number)])
    }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("listArgs")) func listArgs(_ c: VectorCase) {
    let args = GitHubBoard.listArgs(
      GitHubItemKind(rawValue: c.value["kind"]!.string!)!, BoardScope(rawValue: c.value["scope"]!.string!)!,
      GitHubRepo(json: c.value["repo"]!))
    #expect(args.map(strs) ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("viewArgs")) func viewArgs(_ c: VectorCase) {
    let args = GitHubBoard.viewArgs(
      GitHubItemKind(rawValue: c.value["kind"]!.string!)!, c.value["number"]!.int!, GitHubRepo(json: c.value["repo"]!))
    #expect(args == c.value["out"]!.strings!)
  }

  @Test(arguments: cases("parseIssueList")) func parseIssueList(_ c: VectorCase) {
    #expect(JSONValue.array(GitHubBoard.parseIssueList(c.value["json"]!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: cases("parsePrList")) func parsePrList(_ c: VectorCase) {
    Self.each(c) { lang, out in
      let prs = GitHubBoard.parsePrList(c.value["json"]!, viewer: c.value["viewer"]!.string, lang: lang)
      #expect(JSONValue.array(prs.map(\.json)) == out)
    }
  }

  @Test(arguments: cases("parseDetail")) func parseDetail(_ c: VectorCase) {
    let kind = GitHubItemKind(rawValue: c.value["kind"]!.string!)!
    Self.each(c) { lang, out in
      let detail = GitHubBoard.parseDetail(kind, c.value["json"]!, repo: GitHubRepo(json: c.value["repo"]!), lang: lang)
      #expect(detail?.json ?? .null == out)
    }
  }

  @Test(arguments: cases("parsePrHead")) func parsePrHead(_ c: VectorCase) {
    let out = GitHubBoard.parsePrHead(c.value["json"]!).map {
      JSONValue.object([
        "headRef": .string($0.headRef), "baseRef": .string($0.baseRef), "crossRepo": .bool($0.crossRepo),
      ])
    }
    #expect(out ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("slugify")) func slugify(_ c: VectorCase) {
    #expect(NewSession.slugify(c.value["text"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: cases("itemBranch")) func itemBranch(_ c: VectorCase) {
    let v = c.value
    let out = GitHubBoard.itemBranch(
      prefix: v["prefix"]!.string!, kind: GitHubItemKind(rawValue: v["kind"]!.string!)!, number: v["number"]!.int!,
      title: v["title"]!.string!, taken: Set(v["taken"]!.strings!))
    #expect(out == v["out"]!.string!)
  }

  @Test(arguments: cases("startBranch")) func startBranch(_ c: VectorCase) {
    let v = c.value
    let out = GitHubBoard.startBranch(
      prefix: v["prefix"]!.string!, kind: GitHubItemKind(rawValue: v["kind"]!.string!)!, number: v["number"]!.int!,
      title: v["title"]!.string!, headRef: v["headRef"]!.string, taken: Set(v["taken"]!.strings!))
    #expect(out == v["out"]!.string!)
  }

  @Test(arguments: cases("itemTitle")) func itemTitle(_ c: VectorCase) {
    let out = GitHubBoard.itemTitle(number: c.value["number"]!.int!, title: c.value["title"]!.string!)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: cases("taskPrompt")) func taskPrompt(_ c: VectorCase) {
    let detail = BoardDetail(json: c.value["detail"]!)
    Self.each(c) { lang, out in
      #expect(GitHubBoard.taskPrompt(detail, forkPr: c.value["forkPr"]!.bool!, lang: lang) == out.string!)
    }
  }
}
