// Replays Vectors/remote-reads.json (src/shared/remote-reads.vectors.test.ts): each value the TS wrote is read into
// the Swift type, and its `wireJSON` must be the same text (the phone protocol is compared as JSON.stringify writes it).
import Testing

@testable import WaviKit

private func section(_ name: String) -> [OrderedJSON] {
  OrderedVectors.load("remote-reads").object?[name]?.array ?? []
}

private func checks(_ j: JSONValue) -> ChecksSummary { ChecksSummary(json: j) }

private func item(_ j: JSONValue) -> BoardItem {
  BoardItem(
    kind: GitHubItemKind(rawValue: j["kind"]!.string!)!, number: Int(j["number"]!.number!), title: j["title"]!.string!,
    url: j["url"]!.string!, author: j["author"]!.string!, labels: j["labels"]!.strings!,
    comments: Int(j["comments"]!.number!), updatedAt: j["updatedAt"]!.number!)
}

private func change(_ j: JSONValue) -> GitFileChange {
  GitFileChange(
    path: j["path"]!.string!, oldPath: j["oldPath"]?.string, status: GitChangeStatus(rawValue: j["status"]!.string!)!,
    added: j["added"]!.number.map { Int($0) }, removed: j["removed"]!.number.map { Int($0) },
    untracked: j["untracked"]?.bool, nested: j["nested"]?.bool, tooLarge: j["tooLarge"]?.bool)
}

@Test func newSessionInfoIsWrittenAsTheTSWritesIt() throws {
  let cases = section("newSessionInfo")
  #expect(cases.count == 2)
  for wire in cases {
    let j = wire.unordered
    let info = NewSessionInfo(
      repo: j["repo"]!.bool!, currentBranch: j["currentBranch"]!.string, defaultBranch: j["defaultBranch"]!.string,
      branches: j["branches"]!.array!.map(NewSessionBranch.init(json:)), prefix: j["prefix"]!.string!,
      worktreesDir: j["worktreesDir"]!.string!, takenFolders: j["takenFolders"]!.strings!,
      includeFiles: j["includeFiles"]!.strings!, includeCount: Int(j["includeCount"]!.number!),
      hasSetup: j["hasSetup"]!.bool!)
    #expect(info.wireJSON.stringify() == wire.stringify())
  }
}

@Test func boardProjectIsWrittenAsTheTSWritesIt() throws {
  let cases = section("boardProject")
  #expect(cases.count == 4)
  for wire in cases {
    let j = wire.unordered
    let project: BoardProject
    switch j["state"]!.string! {
    case "ok":
      project = .ok(
        repo: GitHubRepo(json: j["repo"]!), issues: j["issues"]!.array!.map(item),
        prs: j["prs"]!.array!.map {
          BoardPr(
            item: item($0), draft: $0["draft"]!.bool!,
            review: $0["review"]!.string.flatMap(ReviewState.init(rawValue:)),
            reviewRequestedFromMe: $0["reviewRequestedFromMe"]!.bool!, checks: checks($0["checks"]!))
        })
    case "not-github": project = .notGitHub
    default: project = .error(message: j["message"]!.string!)
    }
    #expect(project.wireJSON.stringify() == wire.stringify())
  }
}

@Test func boardDetailIsWrittenAsTheTSWritesIt() throws {
  let cases = section("boardDetail")
  #expect(cases.count == 3)
  for wire in cases {
    var j = wire.unordered
    let result: BoardDetailResult
    if j["ok"]!.bool! {
      // The test's reader expects `pr` present (null for an issue), as github-board.json writes it.
      guard case .object(var detail) = j["detail"]! else { throw ReadFailed() }
      if detail["pr"] == nil { detail["pr"] = .null }
      j = .object(detail)
      result = .ok(BoardDetail(json: j))
    } else {
      result = .failed(message: j["message"]!.string!)
    }
    #expect(result.wireJSON.stringify() == wire.stringify())
  }
}

@Test func gitChangesAreWrittenAsTheTSWritesThem() throws {
  let cases = section("changes")
  #expect(cases.count == 2)
  for wire in cases {
    let j = wire.unordered
    let changes = GitChanges(
      branch: j["branch"]!.string, base: j["base"]!.string, baseRef: j["baseRef"]!.string,
      ahead: Int(j["ahead"]!.number!), behind: Int(j["behind"]!.number!),
      uncommitted: j["uncommitted"]!.array!.map(change), untrackedOmitted: Int(j["untrackedOmitted"]!.number!),
      committed: j["committed"]!.array!.map(change), head: j["head"]!.string)
    #expect(changes.wireJSON.stringify() == wire.stringify())
  }
}

@Test func filePreviewsAreWrittenAsTheTSWritesThem() {
  let cases = section("filePreview")
  #expect(cases.count == 4)
  for wire in cases {
    let j = wire.unordered
    let preview: FilePreview =
      switch j["kind"]!.string! {
      case "text": .text(j["text"]!.string!)
      case "binary": .binary
      case "too-large": .tooLarge
      default: .missing
      }
    #expect(preview.wireJSON.stringify() == wire.stringify())
  }
}

private struct ReadFailed: Error {}
