// 笔记's store (PRD v1.371 ③, docs/prd/2026-12-20-design-task-list-notebook.md): `<userData>/notes/<projectId>/
// <pageId>.md`, one file per page, its text the page. The app is the only writer and reads through this, as TaskBoard
// keeps tasks.json. Writes go to a temp file renamed over the page, so a crash never leaves half a page; a page that is
// not UTF-8 text is moved aside (`<pageId>.md.bad-<ms>`, as tasks.json is) and not listed, so nothing writes over it.
// A removed project's folder stays. What a title is and the pages' order are WaviKit's (NoteText).
import Foundation
import WaviKit

public final class NoteStore: Sendable {
  /// `<userData>/notes`.
  public let root: String
  private let now: @Sendable () -> Double
  private let newId: @Sendable () -> String
  private let log: @Sendable (String, (any Error)?) -> Void

  public init(
    root: String, now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    newId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[notes] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    self.root = root
    self.now = now
    self.newId = newId
    self.log = log
  }

  /// The store of a profile: `<userData>/notes`.
  public static func open(userData: String) -> NoteStore {
    NoteStore(root: (userData as NSString).appendingPathComponent("notes"))
  }

  // MARK: - Reading

  /// Every project's pages, last changed first.
  public func list() -> [NotePage] {
    let projects = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
    return NoteText.ordered(projects.filter(NoteText.isSafeName).flatMap(listUnordered))
  }

  /// One project's pages, last changed first.
  public func list(project: String) -> [NotePage] { NoteText.ordered(listUnordered(project)) }

  private func listUnordered(_ project: String) -> [NotePage] {
    guard NoteText.isSafeName(project) else { return [] }
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(project))) ?? []
    return names.compactMap { name in
      guard name.hasSuffix(".md") else { return nil }
      return read(String(name.dropLast(3)), project: project)
    }
  }

  /// The page, or nil: no such page, or it was damaged (and is moved aside now).
  public func read(_ id: String, project: String) -> NotePage? {
    guard NoteText.isSafeName(id), NoteText.isSafeName(project) else { return nil }
    let path = file(id, project)
    let data: Data
    do {
      data = try Data(contentsOf: URL(fileURLWithPath: path))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    } catch {
      log("could not read \(path)", error)
      return nil
    }
    guard let text = String(data: data, encoding: .utf8), !text.utf16.contains(0) else {
      moveAside(path, "is not text")
      return nil
    }
    return NotePage(id: id, projectId: project, text: text, modified: modified(path))
  }

  // MARK: - Writing

  /// A new page with `text` (empty: an empty file), or nil when it cannot be written.
  public func create(project: String, text: String = "") -> NotePage? {
    guard NoteText.isSafeName(project) else { return nil }
    var id = newId()
    // An id that is taken (a test's clock, a stale file) gets another.
    while FileManager.default.fileExists(atPath: file(id, project)) { id = newId() }
    return write(NotePage(id: id, projectId: project, text: text, modified: now()))
  }

  /// The page now holds `text`; nil when the page is not there any more (deleted meanwhile) or the write failed.
  public func save(_ id: String, project: String, text: String) -> NotePage? {
    guard NoteText.isSafeName(id), FileManager.default.fileExists(atPath: file(id, project)) else { return nil }
    return write(NotePage(id: id, projectId: project, text: text, modified: now()))
  }

  /// The menu bar panel's ⏎: `addition` on a line of its own at the end of the page (NoteText.appending).
  public func append(_ addition: String, to id: String, project: String) -> NotePage? {
    guard let page = read(id, project: project) else { return nil }
    return save(id, project: project, text: NoteText.appending(addition, to: page.text))
  }

  /// Removes the page; the page as it was (for the undo), or nil when there was none or it could not be removed.
  public func remove(_ id: String, project: String) -> NotePage? {
    guard let page = read(id, project: project) else { return nil }
    do {
      try FileManager.default.removeItem(atPath: file(id, project))
      return page
    } catch {
      log("could not remove \(file(id, project))", error)
      return nil
    }
  }

  /// Puts a removed page back as it was, its time included (the undo of a delete); false when a page with its id is
  /// there again or the write fails.
  public func restore(_ page: NotePage) -> Bool {
    guard NoteText.isSafeName(page.id), !FileManager.default.fileExists(atPath: file(page.id, page.projectId))
    else { return false }
    return write(page) != nil
  }

  /// Writes the page's text, then gives its file the page's time: the order is the store's clock, not the disk's.
  private func write(_ page: NotePage) -> NotePage? {
    guard NoteText.isSafeName(page.projectId), page.text.utf16.count <= NoteText.maxText else { return nil }
    let path = file(page.id, page.projectId)
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(page.text, to: path)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: page.modified / 1000)], ofItemAtPath: path)
      return NotePage(id: page.id, projectId: page.projectId, text: page.text, modified: modified(path))
    } catch {
      log("could not save \(path)", error)
      return nil
    }
  }

  // MARK: - Files

  private func folder(_ project: String) -> String { (root as NSString).appendingPathComponent(project) }

  private func file(_ id: String, _ project: String) -> String {
    (folder(project) as NSString).appendingPathComponent(id + ".md")
  }

  /// The file's modification time in whole epoch ms.
  private func modified(_ path: String) -> Double {
    let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    return ((date ?? Date()).timeIntervalSince1970 * 1000).rounded(.down)
  }

  private func moveAside(_ path: String, _ why: String) {
    let aside = "\(path).bad-\(OrderedJSON.number(now()).stringify())"
    log("\(path) \(why); moved to \(aside)", nil)
    do {
      try AtomicFile.rename(from: path, to: aside)
    } catch {
      log("could not move \(path) aside", error)
    }
  }
}
