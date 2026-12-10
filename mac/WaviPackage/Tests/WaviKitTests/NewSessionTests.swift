// Replays Vectors/new-session.json (src/shared/new-session.vectors.test.ts): the TS shapes of the sheet's values are
// written here as the JSON the TS `JSON.stringify` gives.
import Testing

@testable import WaviKit

extension NewSessionBranch {
  init(json: JSONValue) {
    self.init(
      name: json["name"]!.string!, remote: json["remote"]!.bool!, worktreePath: json["worktreePath"]!.string,
      inMainCheckout: json["inMainCheckout"]!.bool!)
  }

  var json: JSONValue {
    .object([
      "name": .string(name), "remote": .bool(remote), "worktreePath": worktreePath.map(JSONValue.string) ?? .null,
      "inMainCheckout": .bool(inMainCheckout),
    ])
  }
}

extension WorktreeCreateRequest {
  /// `parseCreateRequest`'s object: `snapshotOf` / `startAt` only when set.
  var jsonValue: JSONValue {
    var o: [String: JSONValue] = [
      "root": .string(root), "branch": .string(branch), "base": .string(base), "folder": .string(folder),
      "prepare": .bool(prepare),
    ]
    if let snapshotOf { o["snapshotOf"] = .string(snapshotOf) }
    if let startAt { o["startAt"] = .string(startAt) }
    return .object(o)
  }
}

private func branches(_ value: JSONValue?) -> [NewSessionBranch] { value!.array!.map(NewSessionBranch.init(json:)) }

/// `random` that repeats the vector's draws.
private final class Draws {
  let values: [Double]
  var i = 0
  init(_ values: [Double]) { self.values = values }
  func next() -> Double {
    defer { i += 1 }
    return values[i % values.count]
  }
}

@Suite struct NewSessionTests {
  static let file = "new-session"
  static func cases(_ section: String) -> [VectorCase] { VectorCase.list(file, section) { _, i in "\(section) \(i)" } }

  @Test func constants() {
    let c = Vectors.load(Self.file, as: JSONValue.self)["constants"]!
    #expect(NewSession.adjectives == c["ADJECTIVES"]!.strings!)
    #expect(NewSession.nouns == c["NOUNS"]!.strings!)
    #expect(NewSession.maxIncludeListed == c["MAX_INCLUDE_LISTED"]!.int!)
  }

  @Test(arguments: cases("branchPrefix")) func branchPrefix(_ c: VectorCase) {
    let v = c.value
    #expect(NewSession.branchPrefix(v["gitUserName"]!.string!, v["loginName"]!.string!) == v["out"]!.string!)
  }

  @Test(arguments: cases("generateBranchName")) func generateBranchName(_ c: VectorCase) {
    let v = c.value
    let draws = Draws(v["random"]!.array!.map { $0.number! })
    let out = NewSession.generateBranchName(prefix: v["prefix"]!.string!, taken: Set(v["taken"]!.strings!)) {
      draws.next()
    }
    #expect(out == v["out"]!.string!)
  }

  @Test(arguments: cases("isSafeFolderName")) func isSafeFolderName(_ c: VectorCase) {
    #expect(NewSession.isSafeFolderName(c.value["name"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: cases("folderNameFor")) func folderNameFor(_ c: VectorCase) {
    let v = c.value
    #expect(NewSession.folderNameFor(v["branch"]!.string!, taken: Set(v["taken"]!.strings!)) == v["out"]!.string!)
  }

  @Test(arguments: cases("branchNameProblem")) func branchNameProblem(_ c: VectorCase) {
    let v = c.value
    let out = NewSession.branchNameProblem(v["name"]!.string!, branches: branches(v["branches"]))
    #expect(out?.rawValue == v["out"]!.string)
  }

  @Test(arguments: cases("groupBranches")) func groupBranches(_ c: VectorCase) {
    let v = c.value
    let out = NewSession.groupBranches(
      branches(v["branches"]), defaultBranch: v["defaultBranch"]!.string, query: v["query"]!.string!)
    #expect(JSONValue.array(out.local.map(\.json)) == v["out"]!["local"]!)
    #expect(JSONValue.array(out.remote.map(\.json)) == v["out"]!["remote"]!)
  }

  @Test(arguments: cases("defaultBase")) func defaultBase(_ c: VectorCase) {
    let v = c.value
    let out = NewSession.defaultBase(
      defaultBranch: v["defaultBranch"]!.string, currentBranch: v["currentBranch"]!.string,
      branches: branches(v["branches"]))
    #expect(out == v["out"]!.string)
  }

  @Test(arguments: cases("workdir")) func workdir(_ c: VectorCase) {
    let v = c.value
    let remembered = v["remembered"]!.object!.mapValues { Workdir(rawValue: $0.string!)! }
    let project = v["projectId"]!.string!
    let repo = v["repo"]!.bool!
    #expect(NewSession.initialWorkdir(remembered, projectId: project, repo: repo).rawValue == v["initial"]!.string!)
    let after = NewSession.rememberWorkdir(
      remembered, projectId: project, choice: Workdir(rawValue: v["choice"]!.string!)!, repo: repo)
    #expect(after.mapValues { JSONValue.string($0.rawValue) } == v["remembered2"]!.object!)
  }

  @Test(arguments: cases("ui")) func ui(_ c: VectorCase) {
    let v = c.value
    let remembered = v["remembered"]!.object!.mapValues { SessionUi(rawValue: $0.string!)! }
    let project = v["projectId"]!.string!
    #expect(NewSession.initialUi(remembered, projectId: project).rawValue == v["initial"]!.string!)
    let after = NewSession.rememberUi(
      remembered, projectId: project, choice: SessionUi(rawValue: v["choice"]!.string!)!, forced: v["forced"]!.bool!)
    #expect(after.mapValues { JSONValue.string($0.rawValue) } == v["remembered2"]!.object!)
  }

  @Test(arguments: cases("isStartAt")) func isStartAt(_ c: VectorCase) {
    let out = c.value["value"]!.string.map(NewSession.isStartAt) ?? false
    #expect(out == c.value["out"]!.bool!)
  }

  @Test(arguments: cases("parseCreateRequest")) func parseCreateRequest(_ c: VectorCase) {
    let out = NewSession.parseCreateRequest(c.value["raw"]!)
    #expect(out?.jsonValue ?? .null == c.value["out"]!)
  }
}
