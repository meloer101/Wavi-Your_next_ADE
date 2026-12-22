// 笔记's state (PRD v1.371 ③, docs/prd/2026-12-20-design-task-list-notebook.md, Figma 167E / 167D): every project's
// pages through WaviCore's NoteStore (the only writer of `<userData>/notes/`), the page open in the editor and its text
// as typed, saved 0.5 s after the last change, when another page opens, when the page leaves the screen and when the
// app quits. The overview's 笔记 page and the menu bar panel share it, so the panel's ⏎ lands in the text the editor
// shows. 删除 has 撤销 (as 任务's delete); 「转成任务」 writes a 待办 card through TaskBoardModel.
import AppKit
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class NotebookModel {
  /// Every project's pages, last changed first.
  private(set) var pages: [NotePage] = []
  private(set) var loaded = false
  /// The page open in the editor.
  private(set) var selected: String?
  /// The open page's text as typed (ahead of its file until the save).
  private(set) var text = ""
  /// The editor's selection, which 「转成任务」 floats over (nil: nothing selected).
  var selection: NoteSelection?
  /// Changes each time the editor should take the keyboard (a new page).
  private(set) var focusCount = 0
  /// The workspace's projects in sidebar order, with their names.
  var projects: [(id: String, name: String)] = []
  /// A page the overview is asked to open (the menu bar panel's rows); its 笔记 page takes it.
  var openRequest: String?
  /// The undo bar: what was deleted, shown for 6 s.
  private(set) var undoText: String?
  /// 「转成任务」's answer, said where the button was for 3 s.
  private(set) var converted: String?
  /// Why the last change did not happen.
  var problem: String?

  let isPreview: Bool
  @ObservationIgnored private var store: NoteStore?
  @ObservationIgnored private var dirty = false
  /// The page 新建一页 made that has had no non-empty text saved yet: left blank, it goes.
  @ObservationIgnored private var freshPage: String?
  @ObservationIgnored private var saveTimer: Task<Void, Never>?
  @ObservationIgnored private var undoTimer: Task<Void, Never>?
  @ObservationIgnored private var convertedTimer: Task<Void, Never>?
  /// Deleted pages, the last one last (at most 20).
  @ObservationIgnored private var undoStack: [NotePage] = []
  @ObservationIgnored private var quitObserver: (any NSObjectProtocol)?
  @ObservationIgnored var now: () -> Double = WallClock.milliseconds

  /// The one notebook of the app: the overview's 笔记 page and the menu bar panel.
  static let shared = NotebookModel(preview: AppProfile.preview)

  static let saveDelay = Duration.milliseconds(500)
  static let maxUndo = 20

  init(preview: Bool) {
    isPreview = preview
  }

  /// Reads `<profile>/notes` once; the preview holds no pages.
  func open(userData: String) {
    guard !isPreview, store == nil else { return }
    let store = NoteStore.open(userData: userData)
    self.store = store
    pages = store.list()
    loaded = true
    quitObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { _ = self?.flush() }
    }
  }

  func page(_ id: String?) -> NotePage? { id.flatMap { id in pages.first { $0.id == id } } }

  /// One project's pages, last changed first.
  func pages(of project: String) -> [NotePage] { pages.filter { $0.projectId == project } }

  func projectName(_ id: String) -> String { projects.first { $0.id == id }?.name ?? id }

  // MARK: - The open page

  /// Opens a page in the editor (nil: none); the page left is saved first, and goes if it was a new page left empty.
  func select(_ id: String?) {
    guard id != selected else { return }
    guard leave() else { return }
    guard let id, let page = page(id) else {
      selected = nil
      text = ""
      return
    }
    // The file, not the list's copy: the panel may have added to it since.
    let fresh = store?.read(page.id, project: page.projectId) ?? page
    put(fresh)
    selected = id
    text = fresh.text
  }

  /// The editor's text changed: saved once typing pauses. Text typed into another page than the open one (the editor
  /// not yet showing the page just opened) is dropped.
  func edit(_ newText: String, page: String? = nil) {
    guard let selected, page.map({ $0 == selected }) ?? true else { return }
    let clean = newText.filter { $0 != "\0" }
    guard clean != text else { return }
    text = clean
    dirty = true
    saveTimer?.cancel()
    saveTimer = Task { [weak self] in
      try? await Task.sleep(for: Self.saveDelay)
      guard !Task.isCancelled else { return }
      _ = self?.flush()
    }
  }

  /// Saves the open page now when it has unsaved text; false when the save failed (the text stays unsaved).
  @discardableResult
  func flush() -> Bool {
    saveTimer?.cancel()
    saveTimer = nil
    guard dirty, let page = page(selected) else { return true }
    guard let store else { return false }
    if let saved = store.save(page.id, project: page.projectId, text: text) {
      dirty = false
      put(saved)
      if freshPage == page.id, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        freshPage = nil
      }
      problem = nil
      return true
    } else {
      problem = String(ui: "没能保存这一页")
      return false
    }
  }

  /// The page is left: saved, and removed only when it was made by 新建一页 and is still blank.
  private func leave() -> Bool {
    guard flush() else { return false }
    guard let page = page(selected), freshPage == page.id,
      text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return true }
    if store?.remove(page.id, project: page.projectId) != nil {
      pages.removeAll { $0.id == page.id }
      freshPage = nil
    }
    return true
  }

  /// 新建一页: an empty page in the project, open in the editor with the keyboard.
  func newPage(project: String) {
    guard let store, !project.isEmpty else { return }
    guard leave() else { return }
    guard let page = store.create(project: project) else {
      problem = String(ui: "没能新建这一页")
      return
    }
    put(page)
    selected = page.id
    text = ""
    freshPage = page.id
    focusCount += 1
  }

  /// The project a new page goes to: the open page's, else the one the last task went to.
  var newPageProject: String {
    page(selected)?.projectId ?? TaskNewDraft.rememberedProject(projects.map(\.id))
  }

  // MARK: - Delete and undo

  /// 删除 (the page list's menu): no confirmation; the bar offers 撤销.
  func remove(_ id: String) {
    guard let store, let page = page(id) else { return }
    if id == selected { flush() }
    guard let removed = store.remove(page.id, project: page.projectId) else {
      problem = String(ui: "没能删除这一页")
      return
    }
    pages.removeAll { $0.id == id }
    if freshPage == id { freshPage = nil }
    if id == selected {
      selected = nil
      text = ""
      dirty = false
      select(pages.first { $0.projectId == removed.projectId }?.id)
    }
    undoStack.append(removed)
    if undoStack.count > Self.maxUndo { undoStack.removeFirst(undoStack.count - Self.maxUndo) }
    let title = removed.title.isEmpty ? String(ui: "无标题") : removed.title
    showUndo(String(ui: "已删除「\(title)」"))
  }

  /// 撤销: the last deleted page comes back as it was and opens.
  func undo() {
    guard let page = undoStack.popLast() else { return }
    undoText = nil
    guard store?.restore(page) == true else {
      problem = String(ui: "没能撤销这次删除")
      return
    }
    put(page)
    select(page.id)
  }

  private func showUndo(_ text: String) {
    undoText = text
    undoTimer?.cancel()
    undoTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(6))
      guard !Task.isCancelled else { return }
      self?.undoText = nil
    }
  }

  // MARK: - The menu bar panel

  /// ⏎ with 笔记 picked: the text at the end of the page (nil: a new page with it); the page, or nil when it failed.
  @discardableResult
  func append(_ addition: String, to id: String?, project: String) -> NotePage? {
    guard let store else { return nil }
    let clean = addition.filter { $0 != "\0" }
    let made: NotePage?
    if let id, let page = page(id) {
      // The open page's unsaved text goes first: appending to the file under it would drop that text from the editor.
      if id == selected, !flush() { return nil }
      made = store.append(clean, to: page.id, project: page.projectId)
    } else {
      made = store.create(project: project, text: NoteText.appending(clean, to: ""))
    }
    guard let made else {
      problem = String(ui: "没能记到这一页")
      return nil
    }
    put(made)
    if made.id == selected { text = made.text }
    // A page with text added is no longer a 新建一页 page left blank: cleared later, it stays.
    if made.id == freshPage, !made.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { freshPage = nil }
    return made
  }

  // MARK: - 转成任务

  /// The selection becomes a 待办 card in the page's project (feature, no priority); the answer shows for 3 s.
  func makeTask(from selection: String) async -> TaskCard? {
    guard let page = page(selected), let split = NoteText.task(fromSelection: selection) else { return nil }
    let tasks = TaskBoardModel.shared
    await tasks.open(userData: AppProfile.dir)
    let card = await tasks.add(
      TaskDraft(
        projectId: page.projectId, title: split.title, body: split.body.isEmpty ? nil : split.body, kind: .feature))
    let answer = card.map { String(ui: "已转成任务 #\(Int($0.seq))") } ?? String(ui: "没能转成任务")
    converted = answer
    convertedTimer?.cancel()
    convertedTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      self?.converted = nil
    }
    return card
  }

  // MARK: -

  /// The page in the list, which stays last changed first.
  private func put(_ page: NotePage) {
    pages.removeAll { $0.id == page.id }
    pages = NoteText.ordered(pages + [page])
  }

  /// 刚刚 / 3 分钟前 / 2 小时前 / 昨天 / 12月16日 (Figma 167E).
  func ageText(_ page: NotePage) -> String {
    switch NoteText.age(modified: page.modified, now: now()) {
    case .justNow: String(ui: "刚刚")
    case .minutes(let n): String(ui: "\(n) 分钟前")
    case .hours(let n): String(ui: "\(n) 小时前")
    case .yesterday: String(ui: "昨天")
    case .day(let date): date.formatted(.dateTime.month().day())
    }
  }

  /// A page's title as the lists show it.
  static func shownTitle(_ page: NotePage) -> String {
    page.title.isEmpty ? String(ui: "无标题") : page.title
  }
}
