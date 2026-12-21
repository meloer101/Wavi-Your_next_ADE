// 笔记's store (PRD v1.371 ③): pages as `<root>/<projectId>/<pageId>.md` in a temporary folder, a fake clock and ids,
// never the user's profile.
import Foundation
import Synchronization
import Testing
import WaviKit

@testable import WaviCore

/// The clock, the ids and the log lines the store is given.
private final class Counters: Sendable {
  let clock = Mutex<Double>(1_000_000)
  let ids = Mutex(0)
  let logged = Mutex<[String]>([])
}

/// A fresh notes folder for one test with a clock that moves only when told and ids `n1`, `n2`…; removed at the end.
private final class Notes {
  let root: String
  let counters = Counters()
  let store: NoteStore

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-notes-\(UUID().uuidString)").path
    let counters = counters
    store = NoteStore(
      root: root, now: { counters.clock.withLock { $0 } },
      newId: {
        counters.ids.withLock {
          $0 += 1
          return "n\($0)"
        }
      },
      log: { message, _ in counters.logged.withLock { $0.append(message) } })
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  func tick(_ ms: Double = 1000) { counters.clock.withLock { $0 += ms } }

  func path(_ project: String, _ name: String = "") -> String {
    ((root as NSString).appendingPathComponent(project) as NSString).appendingPathComponent(name)
  }

  func files(_ project: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: path(project))) ?? []).sorted()
  }

  func text(_ project: String, _ id: String) throws -> String {
    try String(contentsOfFile: path(project, id + ".md"), encoding: .utf8)
  }
}

@Suite struct NoteStoreTests {
  @Test func createWritesOneMarkdownFilePerPage() throws {
    let notes = try Notes()
    let page = try #require(notes.store.create(project: "p1", text: "导出配置的想法\n正文"))
    #expect(page.id == "n1")
    #expect(page.projectId == "p1")
    #expect(page.title == "导出配置的想法")
    #expect(page.modified == 1_000_000)
    #expect(notes.files("p1") == ["n1.md"])
    #expect(try notes.text("p1", "n1") == "导出配置的想法\n正文")
    let empty = try #require(notes.store.create(project: "p1"))
    #expect(try notes.text("p1", empty.id) == "")
  }

  @Test func saveReplacesTheTextAndMovesThePageFirst() throws {
    let notes = try Notes()
    let first = try #require(notes.store.create(project: "p1", text: "一"))
    notes.tick()
    let second = try #require(notes.store.create(project: "p1", text: "二"))
    #expect(notes.store.list().filter { $0.projectId == "p1" }.map(\.id) == [second.id, first.id])
    notes.tick()
    let saved = try #require(notes.store.save(first.id, project: "p1", text: "一 改过"))
    #expect(saved.text == "一 改过")
    #expect(saved.modified == 1_002_000)
    #expect(try notes.text("p1", first.id) == "一 改过")
    #expect(notes.store.list().filter { $0.projectId == "p1" }.map(\.id) == [first.id, second.id])
    // No temp file is left next to the page.
    #expect(notes.files("p1") == ["n1.md", "n2.md"])
  }

  @Test func saveOfAPageThatIsGoneWritesNothing() throws {
    let notes = try Notes()
    #expect(notes.store.save("nope", project: "p1", text: "x") == nil)
    #expect(notes.files("p1").isEmpty)
    #expect(notes.store.save("../escape", project: "p1", text: "x") == nil)
    #expect(notes.store.create(project: "../up") == nil)
  }

  @Test func appendPutsTheTextOnALineOfItsOwn() throws {
    let notes = try Notes()
    let page = try #require(notes.store.create(project: "p1", text: "周会要说的\n- 发布"))
    let appended = try #require(notes.store.append("先记着\n周末想", to: page.id, project: "p1"))
    #expect(appended.text == "周会要说的\n- 发布\n先记着\n周末想\n")
    #expect(try notes.text("p1", page.id) == appended.text)
    #expect(notes.store.append("x", to: "missing", project: "p1") == nil)
  }

  @Test func removeAndRestoreGiveThePageBackWithItsTime() throws {
    let notes = try Notes()
    let old = try #require(notes.store.create(project: "p1", text: "旧的"))
    notes.tick()
    let new = try #require(notes.store.create(project: "p1", text: "新的"))
    notes.tick()
    let removed = try #require(notes.store.remove(old.id, project: "p1"))
    #expect(removed == old)
    #expect(notes.files("p1") == ["n2.md"])
    #expect(notes.store.remove(old.id, project: "p1") == nil)
    #expect(notes.store.restore(removed))
    #expect(notes.store.list().filter { $0.projectId == "p1" } == [new, old])
    // A page with its id is there again: not written over.
    #expect(!notes.store.restore(removed))
  }

  @Test func listCoversEveryProjectLastChangedFirst() throws {
    let notes = try Notes()
    let a = try #require(notes.store.create(project: "p1", text: "a"))
    notes.tick()
    let b = try #require(notes.store.create(project: "p2", text: "b"))
    notes.tick()
    let c = try #require(notes.store.create(project: "p1", text: "c"))
    // Files that are not pages are not listed.
    try Data("x".utf8).write(to: URL(fileURLWithPath: notes.path("p1", "readme.txt")))
    try Data("x".utf8).write(to: URL(fileURLWithPath: notes.path("p1", "n9.md.tmp")))
    #expect(notes.store.list().map(\.id) == [c.id, b.id, a.id])
    #expect(notes.store.list().filter { $0.projectId == "p2" }.map(\.id) == [b.id])
    #expect(notes.store.list().filter { $0.projectId == "p3" }.isEmpty)
  }

  @Test func writeRefusesTextWithNul() throws {
    let notes = try Notes()
    #expect(notes.store.create(project: "p1", text: "a\0b") == nil)
    #expect(notes.files("p1").isEmpty)
    let page = try #require(notes.store.create(project: "p1", text: "好"))
    notes.tick()
    #expect(notes.store.save(page.id, project: "p1", text: "前\0后") == nil)
    #expect(try notes.text("p1", page.id) == "好")
    #expect(notes.store.append("x\0y", to: page.id, project: "p1") == nil)
    #expect(try notes.text("p1", page.id) == "好")
    #expect(!notes.store.restore(NotePage(id: "n9", projectId: "p1", text: "a\0b", modified: 1_000_000)))
    #expect(!FileManager.default.fileExists(atPath: notes.path("p1", "n9.md")))
  }

  @Test(arguments: [Data([0x66, 0xFF, 0xFE, 0x0A]), Data("a\0b".utf8)])
  func aDamagedPageIsMovedAsideAndNotListed(bytes: Data) throws {
    let notes = try Notes()
    let good = try #require(notes.store.create(project: "p1", text: "好的"))
    try bytes.write(to: URL(fileURLWithPath: notes.path("p1", "bad.md")))
    notes.tick()
    #expect(notes.store.list().filter { $0.projectId == "p1" }.map(\.id) == [good.id])
    #expect(notes.files("p1") == ["bad.md.bad-1001000", "n1.md"])
    #expect(try Data(contentsOf: URL(fileURLWithPath: notes.path("p1", "bad.md.bad-1001000"))) == bytes)
    #expect(notes.counters.logged.withLock { $0.contains { $0.contains("moved to") } })
    // The aside file is not a page and nothing writes over it.
    #expect(notes.store.save("bad", project: "p1", text: "x") == nil)
    #expect(notes.store.list().filter { $0.projectId == "p1" }.map(\.id) == [good.id])
  }

  @Test func aTakenIdGetsAnother() throws {
    let notes = try Notes()
    try FileManager.default.createDirectory(atPath: notes.path("p1"), withIntermediateDirectories: true)
    try Data("已有".utf8).write(to: URL(fileURLWithPath: notes.path("p1", "n1.md")))
    let page = try #require(notes.store.create(project: "p1", text: "新"))
    #expect(page.id == "n2")
    #expect(try notes.text("p1", "n1") == "已有")
  }
}
