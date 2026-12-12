// Several windows (PRD F20 · 多窗口; the Electron app's src/shared/window-layout.ts and the window half of
// src/renderer/state/workspace.ts): the main window and up to 8 secondary ones, each with its own panes (PaneLayout:
// the split and the session with the keyboard) and sidebar (a secondary window lists only its project and folds on its
// own), over one workspace and one set of terminals and chats. A session is shown in one window at most: showing it in
// one takes it out of the others, and picking one another window shows brings that window forward instead. Closing a
// secondary window only drops its panes: its sessions keep running and stay in the sidebar. The secondary windows are
// saved with the workspace (`windows` in workspace.json, WaviKit's PersistedWindow) and come back at the next launch;
// ⌘Q keeps them, the red button forgets them. The windows on screen are SwiftUI's (`SecondaryScene`); this model is
// what they draw, so the checks drive it without any window.
import AppKit
import SwiftUI
import WaviKit

@MainActor
@Observable
final class AppWindows {
  static let main = WindowLayout.mainWindow

  /// A secondary window as this run keeps it (window-layout.ts `SecondaryWindow`).
  struct Record: Hashable {
    let key: String
    /// The project the window is for: its sidebar lists only this project. Nil = every project.
    var projectId: String?
    var sidebarCollapsed: Bool
    /// Its normal frame, in Electron's coordinates (workspace.json's), once it has one.
    var bounds: WindowBounds?
    var fullScreen: Bool
  }

  /// What the main window is asked to do for a secondary one (the overview, the right panel, the schedules live only
  /// there, PRD F20 · 键盘和菜单).
  enum MainRequest: Equatable {
    case overview
    case inspector
  }

  /// The main window's panes.
  let main = PaneLayout()
  /// The secondary windows, in the order they opened.
  private(set) var records: [Record] = []
  /// Each secondary window's panes, by key.
  private(set) var secondary: [String: PaneLayout] = [:]
  /// The window with the keyboard (its menus, sheets and ⌘K act there).
  var keyWindow = AppWindows.main
  /// The sidebar's grouping and folded sections, the same in every window (workspace.ts `sidebarGroupBy`).
  let grouping = SidebarGrouping()
  /// The last thing a secondary window asked of the main window, and a count so the same thing twice is two asks.
  private(set) var mainRequest: (request: MainRequest, count: Int)?

  @ObservationIgnored let store: WorkspaceStore
  /// Opens a secondary window, or brings it forward (SwiftUI's openWindow; set by the main window).
  @ObservationIgnored var present: (String) -> Void = { _ in }
  /// Brings the main window forward (opened again when it was closed).
  @ObservationIgnored var presentMain: () -> Void = {}
  /// Closes a secondary window that is on screen (its NSWindow).
  @ObservationIgnored var dismiss: (String) -> Void = { key in
    NSApp.windows.first { $0.identifier?.rawValue == AppWindows.identifier(key) }?.close()
  }
  /// The window's frame when none is known: the key window's, as a new window is offset from it.
  @ObservationIgnored var keyFrame: () -> WindowBounds? = {
    (NSApp.keyWindow ?? NSApp.mainWindow).map { WindowGeometry.electron($0.frame) }
  }
  /// The app is quitting (AppDelegate's `applicationShouldTerminate`): windows closing now are kept for the next launch.
  @ObservationIgnored var quitting = false
  /// The windows have been restored from the workspace as read: only from then on is a change saved (before it, the
  /// store holds no workspace yet). Once per launch: a main window opened again does not restore them again.
  @ObservationIgnored private(set) var restored = false
  /// A save of the panes waiting out `saveDelay` (a split hairline dragged changes them on every move).
  @ObservationIgnored private var pendingSave: Task<Void, Never>?
  static let saveDelay = Duration.milliseconds(300)

  init(store: WorkspaceStore) {
    self.store = store
    configure(main, key: Self.main)
  }

  // MARK: - Reading

  /// A window's panes; nil for a window that is gone.
  func layout(_ key: String) -> PaneLayout? { key == Self.main ? main : secondary[key] }

  func record(_ key: String) -> Record? { records.first { $0.key == key } }

  /// Every window, the main one first.
  var keys: [String] { [Self.main] + records.map(\.key) }

  /// Every session shown in some window (`shownAnywhere`).
  var shownAnywhere: Set<String> {
    Set(keys.flatMap { key in layout(key).map { $0.shown($0.active()) } ?? [] })
  }

  /// Another secondary window can open (window-layout.ts `MAX_WINDOWS`): at 8, 移到新窗口 is off and a session dragged
  /// past the window's edge does not offer a new window.
  var canOpen: Bool { records.count < PersistedWindow.maxWindows }

  /// A secondary window's title: its project's name.
  func title(_ key: String) -> String {
    guard let id = record(key)?.projectId else { return "Wavi" }
    return store.file.projects.first { $0.id == id }?.name ?? "Wavi"
  }

  /// The window the project has, if any.
  func window(ofProject id: String) -> String? { records.first { $0.projectId == id }?.key }

  // MARK: - Sessions across windows

  /// Takes a session out of every window but `key` (it is about to be shown there, `takeFromOthers`).
  func claim(_ id: String, for key: String) {
    for other in keys where other != key {
      guard let layout = layout(other) else { continue }
      let view = layout.view
      let next = view.without(id)
      if next != view { layout.load(next) }
    }
  }

  /// A session picked in window `from` (a sidebar row, ⌘1–9, ⌘J, ⌘K, a notification): when another window shows it,
  /// that window comes forward with the keyboard on it and true is returned (`setActiveSession`); otherwise nothing.
  @discardableResult
  func reveal(_ id: String, from: String) -> Bool {
    let other = keys.first { key in
      key != from && layout(key).map { $0.shown($0.active()).contains(id) } == true
    }
    guard let other, let layout = layout(other) else { return false }
    layout.setActive(id)
    keyWindow = other
    if other == Self.main { presentMain() } else { present(other) }
    return true
  }

  /// Asks the main window for something only it has, bringing it forward.
  func askMain(_ request: MainRequest) {
    mainRequest = (request, (mainRequest?.count ?? 0) + 1)
    keyWindow = Self.main
    presentMain()
  }

  // MARK: - Opening and closing windows

  /// Opens a secondary window that takes the keyboard (`openWindow`): it shows `session` (taken from wherever it was
  /// shown) or, for a project window, the first of the project's sessions no window shows, else nothing. At most 8.
  /// Returns its key.
  @discardableResult
  func open(project: String?, session: String? = nil, bounds: WindowBounds? = nil, sidebarCollapsed: Bool = false)
    -> String?
  {
    guard canOpen else { return nil }
    let shown = shownAnywhere
    let first =
      session
      ?? project.flatMap { project in
        store.sessionIds(ofProject: project).first { !shown.contains($0) && isListed($0) }
      }
    let key = WindowLayout.newKey()
    let layout = PaneLayout()
    configure(layout, key: key)
    secondary[key] = layout
    records.append(
      Record(
        key: key, projectId: project, sidebarCollapsed: sidebarCollapsed, bounds: bounds ?? offsetFrame(),
        fullScreen: false))
    if let first {
      claim(first, for: key)
      layout.load(PaneView(activeSessionId: first))
    }
    keyWindow = key
    persist()
    present(key)
    return key
  }

  /// 把这一格移到新窗口 / 移到新窗口 / a pane dragged out of its window (split/commands.ts `moveSessionToNewWindow`): a
  /// window of its own for the session, at `bounds` (under the pointer for a drag; offset from its window otherwise), of
  /// about its pane's size, sidebar folded. The session leaves the window that showed it.
  @discardableResult
  func moveToNewWindow(_ id: String, bounds: WindowBounds? = nil) -> String? {
    guard store.isPreview || store.session(id) != nil else { return nil }
    let width = max(Self.minSize.width, bounds?.width ?? Self.newSize.width)
    let height = max(Self.minSize.height, bounds?.height ?? Self.newSize.height)
    let origin = bounds ?? offsetFrame()
    let frame = origin.map { WindowBounds(x: $0.x, y: $0.y, width: width, height: height) }
    return open(project: store.project(of: id)?.id, session: id, bounds: frame, sidebarCollapsed: true)
  }

  /// 在新窗口中打开 (session-actions.ts `openProjectInNewWindow`): the project's own window, brought forward when it has
  /// one, else a new one beside the key window on the first of its sessions no window shows; a project with no session
  /// at all gets a new Claude Code session there. Returns the window's key.
  @discardableResult
  func openProject(_ id: String) -> String? {
    guard store.file.projects.contains(where: { $0.id == id }) else { return nil }
    if let existing = window(ofProject: id) {
      keyWindow = existing
      present(existing)
      return existing
    }
    guard let key = open(project: id) else { return nil }
    if store.sessionIds(ofProject: id).isEmpty {
      let request = NewSessionRequest(project: id, plan: .current, agent: .agent(.claude), ui: nil, task: nil)
      if let session = store.create(request) {
        layout(key)?.load(PaneView(activeSessionId: session))
        persist()
      }
    }
    return key
  }

  /// 文件 › 在新窗口中打开项目… (⇧⌘O): the folder panel, then that folder as a project in its own window.
  func pickProjectForNewWindow() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = String(ui: "打开")
    panel.begin { [weak self] response in
      guard response == .OK, let url = panel.url else { return }
      MainActor.assumeIsolated {
        guard let self, let project = self.store.addProject(url.path) else { return }
        self.openProject(project)
      }
    }
  }

  /// A secondary window was closed (`closeWindow`): its panes go, its sessions keep running and stay listed. Closing
  /// while the app quits keeps it for the next launch.
  func close(_ key: String) {
    guard !quitting, records.contains(where: { $0.key == key }) else { return }
    records.removeAll { $0.key == key }
    secondary[key] = nil
    if keyWindow == key { keyWindow = Self.main }
    persist()
  }

  /// A secondary window moved, resized or went in or out of full screen.
  func noteFrame(_ key: String, bounds: WindowBounds?, fullScreen: Bool) {
    guard let at = records.firstIndex(where: { $0.key == key }) else { return }
    var record = records[at]
    // A window put back at its saved frame can come back a point off once rounded: that is no move to save.
    if let bounds, !Self.near(bounds, record.bounds) { record.bounds = bounds }
    record.fullScreen = fullScreen
    guard record != records[at] else { return }
    records[at] = record
    persist()
  }

  /// ⌘B / the sidebar toggle in a secondary window: its own sidebar folds.
  func setSidebarCollapsed(_ key: String, _ collapsed: Bool) {
    guard let at = records.firstIndex(where: { $0.key == key }), records[at].sidebarCollapsed != collapsed else {
      return
    }
    records[at].sidebarCollapsed = collapsed
    persist()
  }

  /// Every secondary window in step after a workspace change (`reconcileWindows`, `fillProjectWindow`): the windows of
  /// removed projects close, panes of sessions no longer listed close, and a project window left showing nothing shows
  /// another of its sessions no window shows. The main window reconciles its own panes.
  func reconcile() {
    let projects = Set(store.file.projects.map(\.id))
    for record in records {
      if let project = record.projectId, !projects.contains(project) {
        records.removeAll { $0.key == record.key }
        secondary[record.key] = nil
        if keyWindow == record.key { keyWindow = Self.main }
        dismiss(record.key)
        continue
      }
      guard let layout = secondary[record.key] else { continue }
      var view = layout.view
      for id in view.shown where !isListed(id) { view = view.without(id) }
      if view.split == nil, view.activeSessionId.map(isListed) != true, let project = record.projectId {
        let shown = shownAnywhere
        view.activeSessionId = store.sessionIds(ofProject: project).first { !shown.contains($0) && isListed($0) }
      }
      if view != layout.view { layout.load(view) }
    }
    persist()
  }

  // MARK: - Saving and restoring

  /// Saves every window's panes with the workspace: the main window's as the file's `split` / `activeSessionId`, the
  /// others as `windows` (`serializeWindows`). A save still waiting (`persistSoon`) is done by this one.
  func persist() {
    pendingSave?.cancel()
    pendingSave = nil
    guard restored, store.loaded else { return }
    let windows = records.map { record in
      PersistedWindow.saving(
        key: record.key, projectId: record.projectId, view: secondary[record.key]?.view ?? .empty,
        sidebarCollapsed: record.sidebarCollapsed, bounds: record.bounds, fullScreen: record.fullScreen)
    }
    store.noteWindows(main: main.view, windows: windows)
  }

  /// Saves the panes once they have stopped changing for `saveDelay`.
  func persistSoon() {
    pendingSave?.cancel()
    pendingSave = Task { [weak self] in
      try? await Task.sleep(for: Self.saveDelay)
      guard !Task.isCancelled else { return }
      self?.persist()
    }
  }

  /// The app quits: windows closing from now on are kept, and a save still waiting is done now.
  func quit() {
    quitting = true
    if pendingSave != nil { persist() }
  }

  /// The windows a launch starts with, from the workspace as read (`restoreWindows`): the main window's panes, then
  /// each secondary window's, the main window with the keyboard. `present` opens the secondary windows. Once per launch:
  /// later calls (the main window closed and opened again) change nothing.
  func restore(_ file: WorkspaceFile, present presenting: Bool = true) {
    guard !restored else { return }
    defer { restored = true }
    main.load(PaneView(split: file.split, activeSessionId: file.activeSessionId))
    records = []
    secondary = [:]
    for window in file.windows {
      let layout = PaneLayout()
      configure(layout, key: window.key)
      layout.load(window.view)
      secondary[window.key] = layout
      records.append(
        Record(
          key: window.key, projectId: window.projectId, sidebarCollapsed: window.sidebarCollapsed,
          bounds: window.bounds, fullScreen: window.fullScreen))
    }
    keyWindow = Self.main
    if presenting { for record in records { present(record.key) } }
  }

  // MARK: - Internals

  /// window-layout.ts's limits for a secondary window and the size a session moves to (split/commands.ts NEW_WINDOW).
  static let minSize = (width: 720.0, height: 480.0)
  static let newSize = (width: 1100.0, height: 760.0)

  /// Two frames within a point of each other on every side, as rounded to whole points.
  static func near(_ a: WindowBounds, _ b: WindowBounds?) -> Bool {
    guard let b else { return false }
    return [(a.x, b.x), (a.y, b.y), (a.width, b.width), (a.height, b.height)].allSatisfy {
      abs($0.0.rounded() - $0.1.rounded()) <= 1
    }
  }

  /// The identifier of a secondary window's NSWindow, to find it again.
  static func identifier(_ key: String) -> String { "wavi-window:" + key }

  /// The pane hooks every window's panes have: what they show leaves the other windows, and a pane dropped outside the
  /// window or moved by the menu opens a window of its own.
  private func configure(_ layout: PaneLayout, key: String) {
    layout.claim = { [weak self] id in self?.claim(id, for: key) }
    layout.moveOut = { [weak self] id, bounds in
      guard let self else { return }
      moveToNewWindow(id, bounds: bounds)
    }
    layout.changed = { [weak self] in self?.persistSoon() }
    layout.canMoveOut = { [weak self] in self?.canOpen ?? false }
  }

  /// A new window's frame offset 48 from the key window's (session-actions.ts), at the new window's size.
  private func offsetFrame() -> WindowBounds? {
    keyFrame().map {
      WindowBounds(x: $0.x + 48, y: $0.y + 48, width: Self.newSize.width, height: Self.newSize.height)
    }
  }

  /// Listed in the sidebar: a session of the workspace not in an archived worktree.
  private func isListed(_ id: String) -> Bool {
    if store.isPreview {
      return store.shell.row(id) != nil || store.shell.worktrees.contains { $0.tabs.contains { $0.id == id } }
    }
    guard let worktree = store.worktree(of: id) else { return false }
    return worktree.archived == nil
  }
}

/// The sidebar's grouping and folded sections, shared by every window's sidebar (SessionTabs reads and writes them):
/// by project or by status, and the projects and status groups folded. Saved in the workspace through `save`.
@MainActor
@Observable
final class SidebarGrouping {
  var collapsed: Set<String> = [] {
    didSet { if collapsed != oldValue { save(groupByStatus, collapsed) } }
  }
  var groupByStatus = false {
    didSet { if groupByStatus != oldValue { save(groupByStatus, collapsed) } }
  }
  @ObservationIgnored var save: (_ groupByStatus: Bool, _ collapsed: Set<String>) -> Void = { _, _ in }
}

/// Electron's screen coordinates (workspace.json's `bounds`: origin at the primary display's top-left) for a window
/// frame, and back.
enum WindowGeometry {
  static func electron(_ frame: NSRect) -> WindowBounds {
    let rect = WindowCoordinates.electron(frame)
    return WindowBounds(
      x: rect.x.rounded(), y: rect.y.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
  }

  static func appKit(_ bounds: WindowBounds) -> NSRect {
    WindowCoordinates.appKit(WindowRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height))
  }
}

extension ShellState {
  /// What a project window's sidebar and tabs list: that project's rows and worktrees.
  func only(project id: String?) -> ShellState {
    guard let id else { return self }
    let kept = groups.filter { $0.id == id }
    let rows = Set(kept.flatMap { $0.rows.map(\.id) })
    let trees = worktrees.filter { $0.tabs.contains { rows.contains($0.id) } }
    let sessions = Set(trees.flatMap { $0.tabs.map(\.id) })
    return ShellState(
      groups: kept, worktrees: trees, board: board.filter { sessions.contains($0.id) }, expandedGroups: expandedGroups)
  }
}
