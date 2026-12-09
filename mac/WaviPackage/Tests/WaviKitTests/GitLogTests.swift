// Replays Vectors/git-log.json (src/shared/git-log.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct GitLogTests {
  static let file = "git-log"
  static func named(_ section: String) -> [VectorCase] {
    VectorCase.list(file, section) { v, i in "\(section) \(i): \(v["name"]?.string ?? "")" }
  }

  static let logs = named("parseLog")
  static let refs = named("parseRefs")
  static let worktreeLists = named("parseWorktreeList")
  static let trunks = named("pickTrunk")
  static let refNames = named("isValidRefName")
  static let baseRefs = named("isBaseRef")
  static let commitIds = named("isCommitId")
  static let numstats = named("parseRawNumstat")
  static let leftRights = named("parseLeftRight")
  static let details = named("parseCommitDetail")
  static let upstreams = named("parseUpstream")

  @Test func constants() {
    let c = Vectors.load(Self.file, as: JSONValue.self)["constants"]!
    #expect(GitLog.graphPageSize == c["GRAPH_PAGE_SIZE"]!.int)
    #expect(GitLog.graphMaxReload == c["GRAPH_MAX_RELOAD"]!.int)
    #expect(GitLog.logFormat == c["LOG_FORMAT"]!.string)
    #expect(GitLog.refFormat == c["REF_FORMAT"]!.string)
    #expect(GitLog.detailFormat == c["DETAIL_FORMAT"]!.string)
    #expect(GitLog.commitCardFiles == c["COMMIT_CARD_FILES"]!.int)
  }

  @Test(arguments: logs) func parseLog(_ c: VectorCase) {
    #expect(.array(GitLog.parseLog(c.value["input"]!.string!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: refs) func parseRefs(_ c: VectorCase) {
    #expect(.array(GitLog.parseRefs(c.value["input"]!.string!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: worktreeLists) func parseWorktreeList(_ c: VectorCase) {
    #expect(.array(GitLog.parseWorktreeList(c.value["input"]!.string!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: trunks) func pickTrunk(_ c: VectorCase) {
    let refs = c.value["refs"]!.array!.map(GitGraphRef.init(json:))
    let out = GitLog.pickTrunk(refs, originHead: c.value["originHead"]?.string)
    #expect(out?.json ?? .null == c.value["out"]!)
  }

  /// The TS takes `unknown`: a value that is not a string is never a ref name.
  @Test(arguments: refNames) func isValidRefName(_ c: VectorCase) {
    #expect((c.value["name"]?.string.map(GitLog.isValidRefName) ?? false) == c.value["out"]!.bool!)
  }

  @Test(arguments: baseRefs) func isBaseRef(_ c: VectorCase) {
    #expect((c.value["ref"]?.string.map(GitLog.isBaseRef) ?? false) == c.value["out"]!.bool!)
  }

  @Test(arguments: commitIds) func isCommitId(_ c: VectorCase) {
    #expect((c.value["value"]?.string.map(GitLog.isCommitId) ?? false) == c.value["out"]!.bool!)
  }

  @Test(arguments: numstats) func parseRawNumstat(_ c: VectorCase) {
    #expect(.array(GitLog.parseRawNumstat(c.value["input"]!.string!).map(\.json)) == c.value["out"]!)
  }

  @Test(arguments: leftRights) func parseLeftRight(_ c: VectorCase) {
    #expect(GitLog.parseLeftRight(c.value["input"]!.string!).json == c.value["out"]!)
  }

  @Test(arguments: details) func parseCommitDetail(_ c: VectorCase) {
    #expect(GitLog.parseCommitDetail(c.value["input"]!.string!).json == c.value["out"]!)
  }

  @Test(arguments: upstreams) func parseUpstream(_ c: VectorCase) {
    #expect(GitLog.parseUpstream(c.value["input"]!.string!)?.json ?? .null == c.value["out"]!)
  }
}
