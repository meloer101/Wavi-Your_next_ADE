// 任务看板's store (PRD F9 v1.249), the port of src/main/tasks/store.ts: the app is the only writer of
// `<userData>/tasks.json`. Windows and `wavi task` read and change cards through one TaskBoard, so two writers never
// overwrite each other. What each change does to the board is WaviKit's (TaskBoardChanges.swift); this keeps the file
// and the cards' files.
import Foundation
import WaviKit

/// tasks.json on disk. Only a missing file is an empty board: a file that is not JSON, or JSON of another shape, is
/// moved aside (`tasks.json.bad-<ms>`) before anything is written over it, and one that exists but cannot be read is
/// left alone and never written (the board then lives in memory only).
public struct TasksFile: Sendable {
  public let path: String
  private let now: @Sendable () -> Double
  private let log: @Sendable (String, (any Error)?) -> Void
  /// The file exists but could not be read (or moved aside).
  private var unreadable = false
  /// The last `load` read the board's own cards, so a card it does not list is gone for good.
  private var whole = false

  public init(
    path: String, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[tasks] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    self.path = path
    self.now = now
    self.log = log
  }

  /// Saves do not reach the disk: the board works in memory, and a failed save is not a refused change.
  public var memoryOnly: Bool { unreadable }

  /// Whether the cards loaded are all the cards there are: the file was read, and no damaged one was ever moved aside
  /// next to it (its cards, and their attachments, are still the user's to recover).
  public var complete: Bool {
    guard whole else { return false }
    let folder = (path as NSString).deletingLastPathComponent
    let prefix = Array(((path as NSString).lastPathComponent + ".bad-").utf16)
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.isEmpty ? "." : folder) else {
      return false
    }
    return !names.contains { $0.utf16.starts(with: prefix) }
  }

  public mutating func load() -> TasksFileData {
    let text: String
    do {
      guard let read = try AtomicFile.read(path) else { return TasksFileData() }
      text = read
    } catch {
      unreadable = true
      log("could not read tasks.json; the board stays in memory and the file is not written", error)
      return TasksFileData()
    }
    guard let value = OrderedJSON.parse(text) else {
      moveAside("is not JSON")
      return TasksFileData()
    }
    guard value.object != nil, value["tasks"]?.array != nil else {
      moveAside("is not a tasks file")
      return TasksFileData()
    }
    whole = true
    return TasksFileData.parse(value)
  }

  private mutating func moveAside(_ why: String) {
    let aside = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
    log("tasks.json \(why); moved to \(aside)", nil)
    do {
      try AtomicFile.rename(from: path, to: aside)
    } catch {
      unreadable = true
      log("could not move tasks.json aside; the file is not written", error)
    }
  }

  /// Whether the file now holds `data`: written to `tasks.json.tmp`, then renamed over the file.
  public func save(_ data: TasksFileData) -> Bool {
    if unreadable { return false }
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(data.fileText, to: path)
      return true
    } catch {
      log("could not save tasks.json", error)
      return false
    }
  }
}

/// The board (`TaskBoard` in store.ts). An actor: a create that waits for its files to be copied lets other changes
/// run meanwhile and checks the board again afterwards, as the TS does across its `await`.
public actor TaskBoard {
  private var file: TasksFile
  private var data: TasksFileData
  private let now: @Sendable () -> Double
  private let newId: @Sendable () -> String
  private let changed: @Sendable ([TaskCard]) -> Void
  private let attachments: any TaskAttachmentFiles

  /// Loads the file. `changed` is told every change, with the whole list; `now` and `newId` are the clock (epoch ms) and
  /// the ids of new cards.
  public init(
    file: TasksFile, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
    changed: @escaping @Sendable ([TaskCard]) -> Void, attachments: any TaskAttachmentFiles
  ) {
    var file = file
    let loaded = file.load()
    // A removed card's files stay for its undo; once the app starts again there is none, so they go (v1.275).
    if file.complete { attachments.collect(keeping: Set(loaded.tasks.map(\.id))) }
    self.file = file
    data = loaded
    self.now = now
    self.newId = newId
    self.changed = changed
    self.attachments = attachments
  }

  /// The board's file has been unreadable: changes live in memory only.
  public var memoryOnly: Bool { file.memoryOnly }

  public func list() -> [TaskCard] { data.tasks }

  /// The new card, or nil when `checkDraft` refuses it, its session is on another card, its position is not one, or one
  /// of its files cannot be copied. A draft without files is on the board when this returns; one with files once they
  /// are copied, and the board may have changed meanwhile.
  public func create(_ draft: TaskDraft) async -> TaskCard? {
    guard data.admits(draft) else { return nil }
    let id = newId()
    var copies: [String]?
    if let paths = draft.attachments, !paths.isEmpty {
      guard let made = await attachments.copy(id, paths) else { return nil }
      // Checked again: the parent may be gone, the project full or the session bound, since the copies began.
      guard data.admits(draft) else {
        attachments.discard(id)
        return nil
      }
      copies = made
    }
    // Nothing is awaited from here to the commit, so no other create takes this `seq` or is written over.
    let (next, card) = data.adding(draft, id: id, now: now(), attachments: copies)
    if commit(next) { return card }
    if card.attachments != nil { attachments.discard(card.id) }
    return nil
  }

  /// The changed card, or nil when it does not exist or the patch is refused (nothing changes then).
  public func update(_ id: String, _ patch: TaskPatch) -> TaskCard? {
    guard let change = data.updating(id, with: patch, now: now) else { return nil }
    return commit(change.data) ? change.card : nil
  }

  /// Removes the card and everything below it; the cards removed, as they were (none: no such card, or the save
  /// failed).
  public func remove(_ id: String) -> [TaskCard] {
    guard let change = data.removing(id) else { return [] }
    return commit(change.data) ? change.removed : []
  }

  /// Puts removed cards back as they were (undo of a delete, PRD F9 v1.252); false and nothing changes when
  /// `TasksFileData.restoring` refuses them.
  public func restore(_ cards: [TaskCard]) -> Bool {
    let attachments = self.attachments
    guard let next = data.restoring(cards, owns: { attachments.owns($0, $1) }) else { return false }
    return commit(next)
  }

  /// Makes `next` the board and saves it; when the save fails the board stays as it was and nobody is told of a change.
  private func commit(_ next: TasksFileData) -> Bool {
    if !file.save(next) && !file.memoryOnly { return false }
    data = next
    changed(data.tasks)
    return true
  }
}
