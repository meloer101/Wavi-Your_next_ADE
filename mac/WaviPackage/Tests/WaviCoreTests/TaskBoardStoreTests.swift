// 任务看板's store and its cards' files on disk (PRD F9 v1.249 / v1.252 / v1.275), mirroring
// src/main/tasks/store.test.ts and attachments.test.ts: real files in a temporary folder, a fake clock and ids, never
// the user's profile.
import Foundation
import Synchronization
import Testing
import WaviKit

@testable import WaviCore

/// A fresh folder for one test, removed when it ends.
private final class TaskDir: Sendable {
  let path: String

  init() throws {
    path = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-tasks-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  func file(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

  func list(_ sub: String = "") throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: sub.isEmpty ? path : file(sub)).sorted()
  }

  func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

  func read(_ path: String) throws -> String {
    String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
  }

  /// A file under `src/` with `text` in it; its path.
  func source(_ name: String, _ text: String? = nil) throws -> String {
    let at = file("src/" + name)
    try FileManager.default.createDirectory(
      atPath: (at as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data((text ?? name).utf8).write(to: URL(fileURLWithPath: at))
    return at
  }
}

private let quiet: @Sendable (String, (any Error)?) -> Void = { _, _ in }

/// One test's board files, the counters every board opened on them shares (as the TS `setup` does), and the list
/// lengths `changed` was told.
private final class Setup: Sendable {
  let dir: TaskDir
  let path: String
  let root: String
  private let ids = Mutex(0)
  private let clock = Mutex(1000.0)
  let changes = Mutex<[Int]>([])

  init() throws {
    dir = try TaskDir()
    path = dir.file("tasks.json")
    root = TaskAttachmentPaths.root(userData: dir.path)
  }

  func open(files: (any TaskAttachmentFiles)? = nil) -> TaskBoard {
    TaskBoard(
      file: TasksFile(path: path, now: { 5 }, log: quiet),
      now: {
        self.clock.withLock {
          $0 += 1
          return $0
        }
      },
      newId: {
        let n = self.ids.withLock {
          $0 += 1
          return $0
        }
        return "t\(n)"
      },
      changed: { list in self.changes.withLock { $0.append(list.count) } },
      attachments: files ?? TaskAttachments(root: root, log: quiet))
  }
}

private func draft(
  _ title: String, project: String = "p1", parent: String? = nil, createdBy: String? = nil, session: String? = nil,
  follows: Bool = false, files: [String]? = nil, pos: TaskPos? = nil
) -> TaskDraft {
  TaskDraft(
    projectId: project, title: title, parentId: parent, createdBy: createdBy, sessionId: session,
    followsSession: follows, attachments: files, pos: pos)
}

// MARK: - TaskBoard

@Suite struct TaskBoardStoreTests {
  @Test func createsCardsWithGrowingSeqDefaultsAndACopyOnDisk() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft(" Ship it ")))
    #expect(a.id == "t1" && a.seq == 1 && a.title == "Ship it" && a.body == "" && a.createdBy == "user")
    #expect(a.manual == .todo)
    let b = try #require(await board.create(draft("Part", parent: a.id, createdBy: "s9")))
    #expect(b.seq == 2 && b.parentId == "t1" && b.createdBy == "s9")
    #expect(await t.open().list().map(\.seq) == [1, 2])
    // The file is what the TS writes for the same board.
    #expect(try t.dir.read(t.path) == TasksFileData(nextSeq: 3, tasks: [a, b]).fileText)
    #expect(try t.dir.list() == ["tasks.json"])
  }

  @Test func neverReusesASeqAfterARemoveAlsoAfterAReload() async throws {
    let t = try Setup()
    let board = t.open()
    _ = await board.create(draft("a"))
    let b = try #require(await board.create(draft("b")))
    _ = await board.remove(b.id)
    #expect(await board.create(draft("c"))?.seq == 3)
    _ = await board.remove("t3")
    #expect(await t.open().create(draft("d"))?.seq == 4)
  }

  @Test func refusesDrafts() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    #expect(await board.create(draft("  ")) == nil)
    #expect(await board.create(draft("x", project: "p2", parent: a.id)) == nil)
    #expect(await board.create(draft("x", parent: "nope")) == nil)
    let b = try #require(await board.create(draft("b", parent: a.id)))
    let c = try #require(await board.create(draft("c", parent: b.id)))
    #expect(await board.create(draft("d", parent: c.id)) == nil)
    #expect(await board.list().count == 3)
  }

  @Test func updatesFieldsBumpsUpdatedAtAndClearsWithClear() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    let u = try #require(
      await board.update(
        a.id, TaskPatch(title: "A", body: "text", note: .set("half way"), manual: .done, sessionId: .set("s1"))))
    #expect(u.title == "A" && u.body == "text" && u.note == "half way" && u.manual == .done && u.sessionId == "s1")
    #expect(u.updatedAt > a.updatedAt)
    let cleared = try #require(await board.update(a.id, TaskPatch(note: .clear, sessionId: .clear)))
    #expect(cleared.note == nil && cleared.sessionId == nil)
    #expect(await board.update(a.id, TaskPatch(title: "")) == nil)
    #expect(await board.update(a.id, TaskPatch(title: String(repeating: "x", count: 121))) == nil)
    #expect(await board.update(a.id, TaskPatch(body: String(repeating: "x", count: 8001))) == nil)
    #expect(await board.update(a.id, TaskPatch(note: .set(String(repeating: "x", count: 600))))?.note?.count == 500)
    #expect(await board.update("missing", TaskPatch(title: "x")) == nil)
  }

  @Test func storesAPositionClearsItAndRefusesABadOne() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    #expect(await board.update(a.id, TaskPatch(pos: .set(TaskPos(x: 10, y: -20))))?.pos == TaskPos(x: 10, y: -20))
    #expect(await board.update(a.id, TaskPatch(pos: .set(TaskPos(x: 2e6, y: 0)))) == nil)
    #expect(await board.update(a.id, TaskPatch(pos: .set(TaskPos(x: .nan, y: 0)))) == nil)
    #expect(await board.list().first?.pos == TaskPos(x: 10, y: -20))
    #expect(await board.update(a.id, TaskPatch(pos: .clear))?.pos == nil)
  }

  @Test func dropsThePositionWhenTheParentChangesUnlessThePatchSetsOne() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    let b = try #require(await board.create(draft("b")))
    let c = try #require(await board.create(draft("c", parent: a.id)))
    _ = await board.update(c.id, TaskPatch(pos: .set(TaskPos(x: 40, y: 50))))
    #expect(await board.update(c.id, TaskPatch(pos: .set(TaskPos(x: 41, y: 51))))?.pos == TaskPos(x: 41, y: 51))
    #expect(try #require(await board.update(c.id, TaskPatch(parentId: .set(b.id)))).pos == nil)
    _ = await board.update(c.id, TaskPatch(pos: .set(TaskPos(x: 1, y: 2))))
    #expect(
      await board.update(c.id, TaskPatch(parentId: .set(a.id), pos: .set(TaskPos(x: 7, y: 8))))?.pos
        == TaskPos(x: 7, y: 8))
    // A root's position is absolute: becoming a root also drops it.
    #expect(try #require(await board.update(c.id, TaskPatch(parentId: .clear))).pos == nil)
    // A refused move changes nothing.
    _ = await board.update(a.id, TaskPatch(pos: .set(TaskPos(x: 3, y: 4))))
    #expect(await board.update(a.id, TaskPatch(parentId: .set("missing"))) == nil)
    #expect(await board.list().first { $0.id == a.id }?.pos == TaskPos(x: 3, y: 4))
  }

  @Test func validatesParentChanges() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    let b = try #require(await board.create(draft("b", parent: a.id)))
    let c = try #require(await board.create(draft("c", parent: b.id)))
    let other = try #require(await board.create(draft("o", project: "p2")))
    let x = try #require(await board.create(draft("x")))
    let y = try #require(await board.create(draft("y", parent: x.id)))
    #expect(await board.update(a.id, TaskPatch(parentId: .set("missing"))) == nil)
    #expect(await board.update(a.id, TaskPatch(parentId: .set(a.id))) == nil)
    #expect(await board.update(c.id, TaskPatch(parentId: .set(other.id))) == nil)
    // x has a child: moving it under b would put y at depth 3.
    #expect(await board.update(x.id, TaskPatch(parentId: .set(b.id))) == nil)
    #expect(await board.update(y.id, TaskPatch(parentId: .set(b.id)))?.parentId == b.id)
    #expect(try #require(await board.update(c.id, TaskPatch(parentId: .clear))).parentId == nil)
  }

  @Test func removesACardWithEverythingBelowIt() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    let b = try #require(await board.create(draft("b", parent: a.id)))
    _ = await board.create(draft("c", parent: b.id))
    _ = await board.create(draft("keep"))
    #expect(await board.remove(a.id).map(\.title) == ["a", "b", "c"])
    #expect(await board.list().map(\.title) == ["keep"])
    #expect(await board.remove(a.id).isEmpty)
  }

  @Test func callsChangedOncePerChangeAndNotForRefusals() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    _ = await board.create(draft(""))
    _ = await board.update(a.id, TaskPatch(note: .set("n")))
    _ = await board.update(a.id, TaskPatch(title: ""))
    _ = await board.remove(a.id)
    _ = await board.remove(a.id)
    #expect(t.changes.withLock { $0 } == [1, 1, 0])
  }

  @Test func movesACorruptFileAsideAndStartsEmpty() async throws {
    let t = try Setup()
    try Data("{not json".utf8).write(to: URL(fileURLWithPath: t.path))
    let board = t.open()
    #expect(await board.list().isEmpty)
    #expect(!t.dir.exists(t.path))
    #expect(try t.dir.list() == ["tasks.json.bad-5"])
    #expect(await board.create(draft("a"))?.seq == 1)
  }

  @Test func neverWritesOverAFileThatCannotBeReadTheBoardWorksInMemory() async throws {
    let t = try Setup()
    // A directory where the file should be: reading it fails.
    try FileManager.default.createDirectory(atPath: t.path, withIntermediateDirectories: false)
    let board = t.open()
    #expect(await board.memoryOnly)
    #expect(await board.create(draft("a"))?.seq == 1)
    #expect(await board.list().count == 1)
    #expect(try t.dir.list("tasks.json").isEmpty)
    #expect(try t.dir.list().filter { $0.contains(".tmp") }.isEmpty)
  }

  @Test(arguments: ["[]", #"{"tasks":"x"}"#, "{}", "3"])
  func treatsValidJSONOfAnotherShapeLikeACorruptFile(_ body: String) async throws {
    let t = try Setup()
    try Data(body.utf8).write(to: URL(fileURLWithPath: t.path))
    let board = t.open()
    #expect(await board.list().isEmpty)
    #expect(try t.dir.list() == ["tasks.json.bad-5"])
    #expect(try t.dir.read(t.dir.file("tasks.json.bad-5")) == body)
  }

  @Test func keepsTheBoardAndAnnouncesNothingWhenASaveFails() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    // Writing the temporary file now fails.
    try FileManager.default.createDirectory(atPath: t.path + ".tmp", withIntermediateDirectories: false)
    let before = t.changes.withLock { $0.count }
    #expect(await board.create(draft("b")) == nil)
    #expect(await board.update(a.id, TaskPatch(title: "A")) == nil)
    #expect(await board.remove(a.id).isEmpty)
    #expect(await board.list().map(\.title) == ["a"])
    #expect(t.changes.withLock { $0.count } == before)
    try FileManager.default.removeItem(atPath: t.path + ".tmp")
    // The seq of the refused card was not used up.
    #expect(await board.create(draft("c"))?.seq == 2)
  }

  @Test func refusesASessionThatIsAlreadyBoundToAnotherCard() async throws {
    let t = try Setup()
    let board = t.open()
    let a = try #require(await board.create(draft("a")))
    let b = try #require(await board.create(draft("b")))
    #expect(await board.update(a.id, TaskPatch(sessionId: .set("s1")))?.sessionId == "s1")
    #expect(await board.update(b.id, TaskPatch(sessionId: .set("s1"))) == nil)
    #expect(await board.update(a.id, TaskPatch(note: .set("again"), sessionId: .set("s1")))?.note == "again")
    _ = await board.update(a.id, TaskPatch(sessionId: .clear))
    #expect(await board.update(b.id, TaskPatch(sessionId: .set("s1")))?.sessionId == "s1")
  }

  // A card made already bound (PRD F9 v1.278).

  @Test func aBoundCardKeepsItsSessionAndFollowsSessionAcrossAReload() async throws {
    let t = try Setup()
    let made = try #require(await t.open().create(draft("a", session: "s1", follows: true)))
    #expect(made.sessionId == "s1" && made.followsSession)
    let back = try #require(await t.open().list().first)
    #expect(back.sessionId == "s1" && back.followsSession)
    // Over IPC, in an undo.
    #expect(TaskPayload.snapshot(.array([made.json]))?.first?.followsSession == true)
    var bad = try #require(made.json.object)
    bad["followsSession"] = .number(1)
    #expect(TaskPayload.snapshot(.array([.object(bad)])) == nil)
  }

  @Test func aBoundCardIsRefusedWhenTheSessionIsOnAnotherCardAndUsesNoSeq() async throws {
    let t = try Setup()
    let board = t.open()
    _ = await board.create(draft("a", session: "s1"))
    #expect(await board.create(draft("b", session: "s1")) == nil)
    #expect(await board.create(draft("c"))?.seq == 2)
  }

  // A draft with a place (在这里贴一张, PRD F9 v1.252).

  @Test func aDraftKeepsItsPlaceAndOneThatIsNotAPlaceIsRefused() async throws {
    let t = try Setup()
    let board = t.open()
    let raw = OrderedJSON.parse(#"{"projectId":"p","title":"t","pos":{"x":4,"y":-5,"z":1}}"#)
    let made = try #require(await board.handleCreate(raw))
    #expect(made.pos == TaskPos(x: 4, y: -5))
    #expect(await t.open().list().first?.pos == TaskPos(x: 4, y: -5))
    #expect(await board.create(draft("t", project: "p", pos: TaskPos(x: .nan, y: 0))) == nil)
  }

  // Type and priority (任务列表, PRD v1.371).

  @Test func takesKindAndPriorityOnCreateAndUpdateAndKeepsThemOnDisk() async throws {
    let t = try Setup()
    let board = t.open()
    let made = try #require(
      await board.handleCreate(OrderedJSON.parse(#"{"projectId":"p","title":"t","kind":"bug","priority":2}"#)))
    #expect(made.kind == .bug && made.priority == .high)
    let saved = await t.open().list().first
    #expect(saved?.kind == .bug && saved?.priority == .high)
    let changed = try #require(
      try await board.handleUpdate(id: .string(made.id), OrderedJSON.parse(#"{"kind":"feature","priority":null}"#)))
    #expect(changed.kind == .feature && changed.priority == nil)
    let resaved = await t.open().list().first
    #expect(resaved?.kind == .feature && resaved?.priority == nil)
    #expect(await board.handleCreate(OrderedJSON.parse(#"{"projectId":"p","title":"t","priority":9}"#)) == nil)
  }
}

// MARK: - Restore (undo of a delete, PRD F9 v1.252)

@Suite struct TaskBoardRestoreTests {
  /// A root with a child, changed, then removed; the board, the removed cards and the list before the remove.
  private func deleted() async throws -> (Setup, TaskBoard, root: TaskCard, before: [TaskCard]) {
    let t = try Setup()
    let board = t.open()
    let root = try #require(await board.create(draft("root")))
    let child = try #require(await board.create(draft("child", parent: root.id, createdBy: "s9")))
    _ = await board.update(root.id, TaskPatch(sessionId: .set("s1"), pos: .set(TaskPos(x: 40, y: 50))))
    _ = await board.update(
      child.id, TaskPatch(body: "b", note: .set("n"), manual: .done, pos: .set(TaskPos(x: 1, y: 2))))
    let before = await board.list()
    _ = await board.remove(root.id)
    return (t, board, root, before)
  }

  @Test func putsRemovedCardsBackExactlyAlsoAfterAReload() async throws {
    let (t, board, _, before) = try await deleted()
    #expect(await board.list().isEmpty)
    // Over IPC the cards are copies; the validated payload is what the store takes.
    #expect(await board.handleRestore(.array(before.map(\.json))))
    #expect(await board.list() == before)
    #expect(await t.open().list() == before)
    #expect(try t.dir.read(t.path) == TasksFileData(nextSeq: 3, tasks: before).fileText)
    #expect(await board.create(draft("next"))?.seq == 3)
  }

  @Test func refusesIdsOrSeqsThatAreOnTheBoardRepeatedOrNeverHandedOut() async throws {
    let (_, board, root, before) = try await deleted()
    #expect(await board.restore(before))
    #expect(await !board.restore(before))
    var other = before[0]
    other.id = "other"
    #expect(await !board.restore([other]))
    var later = before[0]
    later.seq = 99
    #expect(await !board.restore([later]))
    _ = await board.remove(root.id)
    var twin = before[1]
    twin.id = before[0].id
    #expect(await !board.restore([before[0], twin]))
    var unknown = before[0]
    unknown.id = "x"
    unknown.seq = 50
    #expect(await !board.restore([unknown]))
    #expect(await !board.restore([]))
    #expect(await board.list().isEmpty)
  }

  @Test func makesARootOfACardWhoseParentIsGoneAndLeavesASessionWithItsNewCard() async throws {
    let (_, board, root, before) = try await deleted()
    let other = try #require(await board.create(draft("other")))
    _ = await board.update(other.id, TaskPatch(sessionId: .set("s1")))
    #expect(await board.restore([before[0]]))
    #expect(await board.list().first { $0.id == root.id }?.sessionId == nil)
    let (_, lost, _, lostBefore) = try await deleted()
    #expect(await lost.restore([lostBefore[1]]))
    let back = try #require(await lost.list().first)
    #expect(back.parentId == nil && back.pos == nil)
  }

  @Test func refusesAProjectPastItsLimit() async throws {
    let t = try Setup()
    let cards = (1...300).map {
      TaskCard(id: "c\($0)", seq: Double($0), projectId: "p2", title: "c", createdAt: 1, updatedAt: 1)
    }
    try Data(TasksFileData(nextSeq: 400, tasks: Array(cards.dropFirst())).fileText.utf8).write(
      to: URL(fileURLWithPath: t.path))
    let board = t.open()
    #expect(await board.create(draft("x", project: "p2")) != nil)
    var back = cards[0]
    back.seq = 350
    #expect(await !board.restore([back]))
  }
}

// MARK: - Card attachments (v1.275)

/// TaskAttachments with a gate in front of `copy`: `started` hears when a copy begins, which then waits for `gate`.
private struct GatedFiles: TaskAttachmentFiles {
  let real: TaskAttachments
  let started: AsyncStream<Void>.Continuation
  let gate: AsyncStream<Void>

  func copy(_ taskId: String, _ paths: [String]) async -> [String]? {
    started.yield()
    for await _ in gate { break }
    return await real.copy(taskId, paths)
  }
  func owns(_ taskId: String, _ path: String) -> Bool { real.owns(taskId, path) }
  func discard(_ taskId: String) { real.discard(taskId) }
  func collect(keeping ids: Set<String>) { real.collect(keeping: ids) }
}

@Suite struct TaskAttachmentStoreTests {
  @Test func copiesTheFilesIntoTheCardsFolderWithClashingNamesToldApart() async throws {
    let t = try Setup()
    let first = try t.dir.source("a/shot.png", "1")
    let second = try t.dir.source("b/Shot.png", "2")
    let card = try #require(await t.open().create(draft("x", files: [first, second])))
    #expect(card.attachments == [t.root + "/t1/shot.png", t.root + "/t1/Shot-2.png"])
    #expect(try card.attachments?.map { try t.dir.read($0) } == ["1", "2"])
    // The original may go; the card still has its file.
    try FileManager.default.removeItem(atPath: first)
    #expect(try t.dir.read(card.attachments![0]) == "1")
    #expect(await t.open().list().first?.attachments == card.attachments)
  }

  @Test func refusesTheWholeCardForAPathThatIsNotAnAbsoluteRegularFileOfAtMost20MB() async throws {
    let t = try Setup()
    let board = t.open()
    let good = try t.dir.source("ok.txt")
    let big = try t.dir.source("big.bin")
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: big))
    try handle.truncate(atOffset: UInt64(TaskLimits.attachmentBytes + 1))
    try handle.close()
    for bad in ["relative.txt", t.dir.file("missing"), t.dir.path, big] {
      #expect(await board.create(draft("x", files: [good, bad])) == nil, "\(bad)")
    }
    #expect(await board.create(draft("x", files: Array(repeating: good, count: TaskLimits.attachments + 1))) == nil)
    #expect(await board.list().isEmpty)
    #expect(!t.dir.exists(t.root + "/t1"))
    // A link to a regular file is that file, copied as a file.
    let link = t.dir.file("link.txt")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: good)
    let made = try #require(await board.create(draft("x", files: [link])))
    #expect(made.attachments?.count == 1)
    let copy = try #require(made.attachments?.first)
    #expect(try FileManager.default.attributesOfItem(atPath: copy)[.type] as? FileAttributeType == .typeRegular)
    #expect(try t.dir.read(copy) == "ok.txt")
  }

  @Test func keepsARemovedCardsFolderForTheUndoAndDropsItAtTheNextStart() async throws {
    let t = try Setup()
    let board = t.open()
    let card = try #require(await board.create(draft("x", files: [try t.dir.source("a.txt")])))
    let stays = try #require(await board.create(draft("y", files: [try t.dir.source("b.txt")])))
    let removed = await board.remove(card.id)
    #expect(t.dir.exists(card.attachments![0]))
    #expect(await board.restore(removed))
    #expect(await board.list().first { $0.id == card.id }?.attachments == card.attachments)
    _ = await board.remove(card.id)
    _ = t.open()
    #expect(!t.dir.exists(t.root + "/" + card.id))
    #expect(t.dir.exists(stays.attachments![0]))
  }

  @Test func collectsNothingWhenTheCardsCouldNotAllBeRead() async throws {
    let t = try Setup()
    let card = try #require(await t.open().create(draft("x", files: [try t.dir.source("a.txt")])))
    try Data("not json".utf8).write(to: URL(fileURLWithPath: t.path))
    // The damaged file is moved aside; also at the start after that, which finds a good file again.
    let board = t.open()
    _ = await board.create(draft("new"))
    _ = t.open()
    #expect(t.dir.exists(card.attachments![0]))
  }

  @Test func dropsAnUndoneCardsPathsThatAreNotInItsOwnFolder() async throws {
    let t = try Setup()
    let board = t.open()
    let card = try #require(await board.create(draft("x", files: [try t.dir.source("a.txt")])))
    var removed = try #require(await board.remove(card.id).first)
    removed.attachments = removed.attachments! + ["/etc/hosts", t.root + "/" + card.id + "/../x"]
    #expect(await board.restore([removed]))
    #expect(await board.list().first?.attachments == card.attachments)
  }

  @Test func keepsBothOfTwoCardsCreatedAtOnceEachWithItsOwnSeq() async throws {
    let t = try Setup()
    let board = t.open()
    let fileA = try t.dir.source("a.txt")
    let fileB = try t.dir.source("b.txt")
    async let a = board.create(draft("a", files: [fileA]))
    async let b = board.create(draft("b", files: [fileB]))
    let made = [try #require(await a), try #require(await b)]
    #expect(made.map(\.seq).sorted() == [1, 2])
    #expect(await t.open().list().map(\.title).sorted() == ["a", "b"])
    #expect(made.allSatisfy { t.dir.exists($0.attachments![0]) })
  }

  @Test func refusesACardWhoseParentWentWhileItsFilesWereCopiedAndLeavesNoFolder() async throws {
    let t = try Setup()
    let (started, startedSignal) = AsyncStream<Void>.makeStream()
    let (gate, opening) = AsyncStream<Void>.makeStream()
    let board = t.open(
      files: GatedFiles(real: TaskAttachments(root: t.root, log: quiet), started: startedSignal, gate: gate))
    let parent = try #require(await board.create(draft("parent")))
    let file = try t.dir.source("a.txt")
    let pending = Task { await board.create(draft("x", parent: parent.id, files: [file])) }
    for await _ in started { break }
    _ = await board.remove(parent.id)
    opening.yield()
    #expect(await pending.value == nil)
    #expect(await board.list().isEmpty)
    #expect(!t.dir.exists(t.root + "/t2"))
  }
}

// MARK: - The entry point (index.ts)

@Suite struct TaskBoardHandlerTests {
  @Test func handlersValidateEveryPayloadAndTheFileIsTheUserDatasTasksJSON() async throws {
    let dir = try TaskDir()
    let lists = Mutex<[[TaskCard]]>([])
    let board = TaskBoard.open(userData: dir.path) { list in lists.withLock { $0.append(list) } }
    let made = try #require(await board.handleCreate(OrderedJSON.parse(#"{"projectId":"p","title":" a "}"#)))
    #expect(made.title == "a" && made.seq == 1)
    #expect(UUID(uuidString: made.id) != nil && made.id == made.id.lowercased())
    #expect(await board.handleCreate(OrderedJSON.parse(#"{"projectId":"","title":"a"}"#)) == nil)
    let id = OrderedJSON.string(made.id)
    #expect(try await board.handleUpdate(id: id, OrderedJSON.parse(#"{"note":"n"}"#))?.note == "n")
    #expect(try await board.handleUpdate(id: id, OrderedJSON.parse(#"{"manual":"finished"}"#)) == nil)
    // A bad patch is refused before the id is looked at; a bad id with a good patch throws.
    #expect(try await board.handleUpdate(id: .string(""), .string("x")) == nil)
    await #expect(throws: TaskIdError.self) { try await board.handleUpdate(id: .string(""), .object(JSONObject())) }
    await #expect(throws: TaskIdError.self) { try await board.handleRemove(id: .number(5)) }
    let removed = try await board.handleRemove(id: id)
    #expect(removed.map(\.id) == [made.id])
    #expect(await !board.handleRestore(.string("x")))
    #expect(await board.handleRestore(.array(removed.map(\.json))))
    #expect(lists.withLock { $0.map(\.count) } == [1, 1, 0, 1])
    let text = try dir.read(dir.file("tasks.json"))
    #expect(text == TasksFileData(nextSeq: 2, tasks: await board.list()).fileText)
    #expect(try dir.list() == ["tasks.json"])
  }
}
