// Replays Vectors/claude-rewind.json (src/main/gui/claude-rewind.vectors.test.ts): an edited Claude conversation's
// current branch, where to resume to edit a prompt, and each edited message's earlier versions.
import Testing

@testable import WaviKit

private let cases = VectorCase.list("claude-rewind", "cases") { v, i in "\(i): \(v["name"]?.string ?? "")" }

@Suite struct ClaudeRewindTests {
  @Test(arguments: cases) func rewind(_ c: VectorCase) {
    let rows = (c.value["json"]!.parsedText!.array!).map(\.object)
    #expect(ClaudeRewind.currentBranch(rows).map(JSONValue.bool) == c.value["currentBranch"]!.array!)
    let versions = ClaudeRewind.branchVersions(rows).map { v -> JSONValue in
      .fields([
        ("current", v.current.map(JSONValue.string)),
        ("older", .array(v.older.map { .array($0.map { .number(Double($0)) }) })),
      ])
    }
    #expect(versions == c.value["branchVersions"]!.array!)
    for resume in c.value["resume"]!.array! {
      let id = resume["id"]!.string!
      let expected: ClaudeResumePoint =
        switch resume["out"]! {
        case .null: .newConversation
        case .string("undefined"): .unknown
        case .string(let at): .message(at)
        default: .unknown
        }
      #expect(ClaudeRewind.resumePointOf(rows, id) == expected, "resume at \(id)")
    }
  }

  @Test func aCycleOfLinesIsNoPlaceToResume() {
    let rows = [
      #"{"type":"attachment","uuid":"a","parentUuid":"b"}"#, #"{"type":"attachment","uuid":"b","parentUuid":"a"}"#,
      #"{"type":"user","uuid":"u","parentUuid":"a","message":{"content":"hi"}}"#,
    ].map { OrderedJSON.parse($0)!.object }
    #expect(ClaudeRewind.resumePointOf(rows, "u") == .unknown)
  }
}
