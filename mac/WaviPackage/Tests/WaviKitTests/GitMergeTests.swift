// Replays Vectors/git-merge.json (src/shared/git-merge.vectors.test.ts).
import Testing

@testable import WaviKit

@Suite struct GitMergeTests {
  static let file = "git-merge"
  static let requests = VectorCase.list(file, "parseMergeRequest") { v, _ in v["name"]?.string ?? "" }
  /// A title cut inside a surrogate pair: the vector holds U+FFFD where the TS keeps the lone surrogate.
  static let loneSurrogates = VectorCase.list(file, "loneSurrogates") { v, _ in v["name"]?.string ?? "" }
  static let multiLines = VectorCase.list(file, "multiLine") { _, i in "multiLine \(i)" }
  static let oneLines = VectorCase.list(file, "oneLine") { _, i in "oneLine \(i)" }
  static let mergeTrees = VectorCase.list(file, "parseMergeTree") { v, _ in v["name"]?.string ?? "" }
  static let mergeMessages = VectorCase.list(file, "mergeMessage") { v, _ in v["base"]?.string ?? "" }
  static let closings = VectorCase.list(file, "withClosing") { v, i in
    "\(i): \(v["message"]?.string ?? "") · \(v["closes"]?.int.map(String.init) ?? "none")"
  }
  static let squashes = VectorCase.list(file, "squashMessage") { v, _ in v["name"]?.string ?? "" }
  static let operations = VectorCase.list(file, "operationInProgress") { _, i in "git dir \(i)" }
  static let dirtyPaths = VectorCase.list(file, "trackedDirtyPaths") { _, i in "status \(i)" }

  @Test func constants() {
    let c = Vectors.load(Self.file, as: JSONValue.self)["constants"]!
    #expect(GitMerge.mergeMethods.map(\.rawValue) == c["MERGE_METHODS"]!.strings!)
    #expect(GitMerge.maxMergeMessage == c["MAX_MERGE_MESSAGE"]!.int)
  }

  @Test(arguments: requests + loneSurrogates) func parseMergeRequest(_ c: VectorCase) {
    #expect(GitMerge.parseMergeRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: multiLines) func multiLine(_ c: VectorCase) {
    #expect(GitMerge.multiLine(c.value["text"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: oneLines) func oneLine(_ c: VectorCase) {
    #expect(GitMerge.oneLine(c.value["text"]!.string!) == c.value["out"]!.string!)
  }

  @Test(arguments: mergeTrees) func parseMergeTree(_ c: VectorCase) {
    let out = GitMerge.parseMergeTree(c.value["output"]!.string!, conflicted: c.value["conflicted"]!.bool!)
    #expect(out.json == c.value["out"]!)
  }

  @Test(arguments: mergeMessages) func mergeMessage(_ c: VectorCase) {
    let out = GitMerge.mergeMessage(branch: c.value["branch"]!.string!, base: c.value["base"]!.string!)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: closings) func withClosing(_ c: VectorCase) {
    #expect(
      GitMerge.withClosing(c.value["message"]!.string!, closes: c.value["closes"]?.int) == c.value["out"]!.string!)
  }

  @Test(arguments: squashes) func squashMessage(_ c: VectorCase) {
    let commits = c.value["commits"]!.array!.map {
      SquashCommit(subject: $0["subject"]!.string!, body: $0["body"]!.string!)
    }
    let out = GitMerge.squashMessage(
      branch: c.value["branch"]!.string!, commits: commits, title: c.value["title"]?.string,
      closes: c.value["closes"]?.int)
    #expect(out == c.value["out"]!.string!)
  }

  @Test(arguments: operations) func operationInProgress(_ c: VectorCase) {
    let out = GitMerge.operationInProgress(c.value["entries"]!.strings!)
    #expect(out.map { JSONValue.string($0.rawValue) } ?? .null == c.value["out"]!)
  }

  @Test(arguments: dirtyPaths) func trackedDirtyPaths(_ c: VectorCase) {
    #expect(GitMerge.trackedDirtyPaths(c.value["input"]!.string!) == c.value["out"]!.strings!)
  }
}
