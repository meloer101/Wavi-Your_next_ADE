// Replays Vectors/archive.json (src/shared/archive.vectors.test.ts), texts in both languages.
import Testing

@testable import WaviKit

@Suite struct ArchiveTests {
  static let file = "archive"
  static func cases(_ section: String) -> [VectorCase] { VectorCase.list(file, section) { _, i in "\(section) \(i)" } }

  static func each(_ c: VectorCase, _ body: (Lang, JSONValue) -> Void) {
    body(.zh, c.value["zh"]!)
    body(.en, c.value["en"]!)
  }

  @Test(arguments: cases("archiveRefName")) func archiveRefName(_ c: VectorCase) {
    #expect(Archive.archiveRefName(c.value["id"]!.string!) == c.value["out"]!.string)
  }

  @Test(arguments: cases("newArchiveId")) func newArchiveId(_ c: VectorCase) {
    let v = c.value
    #expect(Archive.newArchiveId(now: v["now"]!.int!, random: v["random"]!.number!) == v["out"]!.string!)
  }

  @Test(arguments: cases("archiveBlocker")) func archiveBlocker(_ c: VectorCase) {
    let statuses = c.value["sessions"]!.strings!.map { SessionStatus(rawValue: $0)! }
    Self.each(c) { lang, out in
      #expect(Archive.archiveBlocker(statuses, isMain: c.value["isMain"]!.bool!, lang: lang) == out.string)
    }
  }

  @Test(arguments: cases("sessionIdsToStop")) func sessionIdsToStop(_ c: VectorCase) {
    let sessions = c.value["sessions"]!.array!.map { (id: $0["id"]!.string!, worktreeId: $0["worktreeId"]!.string!) }
    let out = Archive.sessionIdsToStop(sessions, worktreeIds: c.value["worktreeIds"]!.strings!)
    #expect(out == c.value["out"]!.strings!)
  }

  @Test(arguments: cases("shouldRunArchiveScript")) func shouldRunArchiveScript(_ c: VectorCase) {
    let approval = ArchiveScriptApproval(rawValue: c.value["approval"]!.string!)!
    #expect(Archive.shouldRunArchiveScript(approval) == c.value["out"]!.bool!)
  }

  @Test(arguments: cases("archivedAgo")) func archivedAgo(_ c: VectorCase) {
    Self.each(c) { lang, out in
      #expect(Archive.archivedAgo(at: c.value["at"]!.number!, now: c.value["now"]!.number!, lang: lang) == out.string!)
    }
  }
}
