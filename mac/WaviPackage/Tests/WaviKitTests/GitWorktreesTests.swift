// Replays Vectors/git-worktrees.json (src/shared/git-worktrees.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct GitWorktreesTests {
  static let file = "git-worktrees"
  static func numbered(_ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { v, i in "\(section) \(i)\(v["name"]?.string.map { ": " + $0 } ?? "")" }
  }

  static let porcelains = numbered("parseWorktreePorcelain")
  static let unreachables = numbered("parseUnreachableLog")
  static let mainIndexes = numbered("mainWorktreeIndex")
  static let numstats = numbered("parseNumstat")
  static let aheadBehinds = numbered("parseAheadBehind")
  static let forEachRefs = numbered("parseForEachRefAheadBehind")
  static let reflogs = numbered("hadOwnCommits")
  static let merged = numbered("isMergedInto")
  static let headNames = numbered("parseRebaseHeadName")
  static let removeErrors = numbered("classifyRemoveError")
  static let mainBranches = numbered("pickMainBranch")
  static let baseConfigs = numbered("parseBaseConfig")
  static let affects = numbered("affectsWorktreeList")

  @Test func constants() {
    let c = Vectors.load(Self.file, as: JSONValue.self)["constants"]!
    #expect(GitWorktrees.waviWorktreesDir == c["WAVI_WORKTREES_DIR"]!.strings!)
    #expect(GitWorktrees.snapshotAuthorName == c["SNAPSHOT_AUTHOR_NAME"]!.string)
    #expect(GitWorktrees.snapshotAuthorEmail == c["SNAPSHOT_AUTHOR_EMAIL"]!.string)
    #expect(GitWorktrees.snapshotCommitterName == c["SNAPSHOT_COMMITTER_NAME"]!.string)
    #expect(GitWorktrees.snapshotCommitterEmail == c["SNAPSHOT_COMMITTER_EMAIL"]!.string)
    #expect(GitWorktrees.snapshotSubject == c["SNAPSHOT_SUBJECT"]!.string)
    #expect(GitWorktrees.maxDirtyFiles == c["MAX_DIRTY_FILES"]!.int)
  }

  @Test(arguments: porcelains) func parseWorktreePorcelain(_ c: VectorCase) {
    #expect(.array(GitWorktrees.parseWorktreePorcelain(c.value["input"]!.string!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: unreachables) func parseUnreachableLog(_ c: VectorCase) throws {
    let input = c.value["input"]!.string!
    if c.value["throws"] == .bool(true) {
      #expect(throws: GitWorktreesError.unexpectedOutput) { try GitWorktrees.parseUnreachableLog(input) }
    } else {
      #expect(try GitWorktrees.parseUnreachableLog(input).json == c.value["out"]!)
    }
  }

  @Test(arguments: mainIndexes) func mainWorktreeIndex(_ c: VectorCase) {
    let entries = c.value["bare"]!.array!.map { PorcelainWorktree(path: "", bare: $0 == .bool(true)) }
    #expect(GitWorktrees.mainWorktreeIndex(entries).map { JSONValue.number(Double($0)) } ?? .null == c.value["out"]!)
  }

  @Test(arguments: numstats) func parseNumstat(_ c: VectorCase) {
    #expect(GitWorktrees.parseNumstat(c.value["input"]!.string!).json == c.value["out"]!)
  }

  @Test(arguments: aheadBehinds) func parseAheadBehind(_ c: VectorCase) {
    #expect(GitWorktrees.parseAheadBehind(c.value["input"]!.string!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: forEachRefs) func parseForEachRefAheadBehind(_ c: VectorCase) {
    let out = GitWorktrees.parseForEachRefAheadBehind(c.value["input"]!.string!)
    #expect(out.map { JSONValue.object($0.mapValues(\.json)) } ?? .null == c.value["out"]!)
  }

  @Test(arguments: reflogs) func hadOwnCommits(_ c: VectorCase) {
    #expect(GitWorktrees.hadOwnCommits(c.value["input"]!.string!) == c.value["out"]!.bool!)
  }

  @Test(arguments: merged) func isMergedInto(_ c: VectorCase) {
    let out = GitWorktrees.isMergedInto(ahead: c.value["ahead"]?.int, ownCommits: c.value["own"]!.bool!)
    #expect(out == c.value["out"]!.bool!)
  }

  @Test(arguments: headNames) func parseRebaseHeadName(_ c: VectorCase) {
    #expect(
      GitWorktrees.parseRebaseHeadName(c.value["input"]!.string!).map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: removeErrors) func classifyRemoveError(_ c: VectorCase) {
    #expect(GitWorktrees.classifyRemoveError(c.value["input"]!.string!).rawValue == c.value["out"]!.string!)
  }

  @Test(arguments: mainBranches) func pickMainBranch(_ c: VectorCase) {
    let out = GitWorktrees.pickMainBranch(
      localBranches: c.value["local"]!.strings!, originHead: c.value["originHead"]?.string,
      mainCheckoutBranch: c.value["mainCheckout"]?.string)
    #expect(out.map(JSONValue.string) ?? .null == c.value["out"]!)
  }

  @Test(arguments: baseConfigs) func parseBaseConfig(_ c: VectorCase) {
    let out = GitWorktrees.parseBaseConfig(c.value["input"]!.string!)
    #expect(JSONValue.object(out.mapValues(JSONValue.string)) == c.value["out"]!)
  }

  @Test(arguments: affects) func affectsWorktreeList(_ c: VectorCase) {
    #expect(GitWorktrees.affectsWorktreeList(c.value["path"]!.string!) == c.value["out"]!.bool!)
  }
}
