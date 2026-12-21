// What the user did to the sessions in this window (PRD v1.296 ④): closed ones, folded projects (shared by every
// window's sidebar, AppWindows.grouping), a close waiting for confirmation; and the window's session keys (⌘W, ⌃Tab / ⌃⇧Tab, ⇧⌘] / ⇧⌘[, ⌘1–⌘9, as the Electron app's
// menu-commands.ts and sidebar/shortcuts.ts). The sessions come from the WorkspaceStore, read each time; a close
// removes them from it.
import Observation
import SwiftUI
import WaviKit

@MainActor
@Observable
final class SessionTabs {
  /// Figma 74D: workflow runs whose phases are folded in the sidebar (by run key); not saved.
  var foldedRuns: Set<String> = []

  /// A workflow run's row folds or unfolds its phases.
  func toggleRun(_ rowId: String) {
    let key = String(rowId.dropFirst("workflow:".count))
    if foldedRuns.remove(key) == nil { foldedRuns.insert(key) }
  }

  /// Closed sessions: gone from the tabs, the sidebar and the badge.
  private(set) var closed: Set<String> = []
  /// Sidebar sections folded (a project's id, or a status group's `status:` id); their sessions are not counted by
  /// ⌘1–⌘9. Saved in the workspace with `groupByStatus` (SidebarGrouping's `save`).
  var collapsed: Set<String> {
    get { grouping.collapsed }
    set { grouping.collapsed = newValue }
  }
  /// The sidebar lists sessions by status (Figma 141H, PRD §3.3) instead of by project.
  var groupByStatus: Bool {
    get { grouping.groupByStatus }
    set { grouping.groupByStatus = newValue }
  }

  /// The workspace's saved grouping and folds, once it has loaded; changes are saved from then on.
  func restore(
    _ saved: (groupByStatus: Bool, collapsed: Set<String>),
    save: @escaping (_ groupByStatus: Bool, _ collapsed: Set<String>) -> Void
  ) {
    grouping.save = { _, _ in }
    grouping.groupByStatus = saved.groupByStatus
    grouping.collapsed = saved.collapsed
    grouping.save = save
  }
  /// Sessions whose close waits for the user to confirm it.
  var pendingClose: [String] = []
  /// The session whose tab is a field for its new name (重命名会话, a double click on the tab).
  var renaming: String?
  /// ⌘W and the tab steps of the window's shown session, for the menus; set by SessionKeys.
  @ObservationIgnored var closeShown: (() -> Void)?
  @ObservationIgnored var stepTab: ((Int) -> Void)?
  /// Ends a closed session's process and drops its terminal view (Terminals.close); set by the main window.
  @ObservationIgnored var endTerminal: (String) -> Void = { _ in }

  @ObservationIgnored private let shell: @MainActor () -> ShellState
  @ObservationIgnored private let status: StatusStore
  /// The grouping and folds every window's sidebar shares.
  @ObservationIgnored private let grouping: SidebarGrouping
  /// Told the sessions a close removes (the workspace forgets them).
  @ObservationIgnored private let onClose: @MainActor ([String]) -> Void
  /// A sidebar model's row as its worktree shows it (WorkspaceStore.shownRow), and the groups drawn open: what
  /// `sections` reads besides the rows it is given, so a list built from the sidebar model does not read `shell`.
  @ObservationIgnored private let shownRow: @MainActor (SessionRowState) -> SessionRowState
  @ObservationIgnored private let expanded: (@MainActor () -> Set<String>)?

  init(
    state: @escaping @MainActor () -> ShellState, status: StatusStore, grouping: SidebarGrouping = SidebarGrouping(),
    shownRow: @escaping @MainActor (SessionRowState) -> SessionRowState = { $0 },
    expanded: (@MainActor () -> Set<String>)? = nil, onClose: @escaping @MainActor ([String]) -> Void = { _ in }
  ) {
    shell = state
    self.status = status
    self.grouping = grouping
    self.shownRow = shownRow
    self.expanded = expanded
    self.onClose = onClose
  }

  private var state: ShellState { shell() }

  /// Every session in list order: the sidebar's rows, pinned rows first, then tabs no row lists.
  var all: [String] {
    let rows = state.pinned.map(\.id) + state.groups.flatMap { $0.rows.map(\.id) }
    let extra = state.worktrees.flatMap { $0.tabs.map(\.id) }.filter { !rows.contains($0) }
    return (rows + extra).filter { !closed.contains($0) }
  }

  func open(_ tabs: [SessionTabState]) -> [SessionTabState] { tabs.filter { !closed.contains($0.id) } }

  func open(_ groups: [ProjectGroupState]) -> [ProjectGroupState] {
    groups.map { ProjectGroupState(id: $0.id, name: $0.name, folder: $0.folder, rows: open($0.rows)) }
  }

  /// The rows without the closed sessions: a sidebar model's row loses its closed members, and goes when it has none.
  private func open(_ rows: [SessionRowState]) -> [SessionRowState] {
    rows.compactMap { row in
      guard !row.members.isEmpty else { return closed.contains(row.id) ? nil : row }
      let members = row.members.filter { !closed.contains($0.id) }
      guard var open = members.first else { return nil }
      open.worktreeId = row.worktreeId
      open.members = members
      return open
    }
  }

  /// The overview's cards without the closed sessions.
  func open(_ tiles: [BoardTileState]) -> [BoardTileState] { tiles.filter { !closed.contains($0.id) } }

  /// The sessions the sidebar shows, top to bottom: the pinned group first, then the projects or status groups.
  var visible: [String] {
    sections(state.groups, pinned: state.pinned).filter { !collapsed.contains($0.id) }.flatMap { $0.rows.map(\.id) }
  }

  /// The sidebar's sections: the pinned group first (hidden when empty, PRD v1.378), then a project each, or with
  /// `groupByStatus` one per status that has sessions, in the overview's order (sidebar/model.ts `buildStatusGroups`).
  /// Pinned rows never enter a status group. By status, a row moves when its session's status changes. By project a
  /// dispatched worktree's row goes under the row that started it and a session's members fold into one row unless
  /// its group is open (`withChildrenNested`); by status the rows are flat and only their own subagents, team and
  /// confirms fold under them. Given the sidebar model, by project it reads the shown tab of only the rows a dispatch
  /// links (their titles and the members' statuses are drawn), by status every row's (its status places it).
  func sections(_ groups: [ProjectGroupState], pinned: [SessionRowState] = []) -> [SidebarSection] {
    let groups = open(groups)
    let pinned = open(pinned)
    let runs = status.facts.workflows
    let lines = SessionGroups.sideItems(
      subagents: status.facts.subagents, runs: runs, teams: status.facts.teams, pending: pendingLines(),
      unread: Set(runs.keys.filter { status.live($0).glyph == .done }), folded: foldedRuns, lang: status.lang)
    let expanded = expanded?() ?? state.expandedGroups
    guard groupByStatus else {
      var out: [SidebarSection] = []
      if !pinned.isEmpty {
        out.append(SidebarSection(kind: .pinned, rows: nest(pinned, lines: lines, expanded: expanded, flat: false)))
      }
      out += groups.map {
        SidebarSection(kind: .project($0), rows: nest($0.rows, lines: lines, expanded: expanded, flat: false))
      }
      return out
    }
    let pinnedIds = Set(pinned.map(\.id))
    let pinnedShown = pinned.map(shownRow)
    let rows = groups.flatMap(\.rows).map(shownRow).filter { !pinnedIds.contains($0.id) }
    var out: [SidebarSection] = []
    if !pinnedShown.isEmpty {
      out.append(
        SidebarSection(kind: .pinned, rows: nest(pinnedShown, lines: lines, expanded: expanded, flat: true)))
    }
    out += SessionStatus.boardOrder.compactMap { glyph in
      let these = rows.filter { status.live($0.id).glyph == glyph }
      return these.isEmpty
        ? nil : SidebarSection(kind: .status(glyph), rows: nest(these, lines: lines, expanded: expanded, flat: true))
    }
    return out
  }

  /// `wavi run` starts waiting for 开始 (Figma 83B); DispatchHub's, set by the main window.
  @ObservationIgnored var confirms: () -> [PendingStart] = { [] }

  private func pendingLines() -> [String: [SideItem]] {
    let waiting = confirms().compactMap { confirm -> (childId: String, parentId: String, title: String)? in
      guard case .start(let ids, _, _, let plan) = confirm else { return nil }
      return (ids.childId, ids.parentId, plan.item.title)
    }
    return SessionGroups.pendingItems(waiting, lang: status.lang)
  }

  /// sidebar/model.ts `unitContext` + `withChildrenNested`: a row reports to the row of the worktree whose tab started
  /// one of its tabs (a cycle is cut), its lines are its tabs' lines (a plain subagent's ask told by its own tab), and its
  /// group is open when any of its tabs is listed in `expanded`.
  private func nest(_ rows: [SessionRowState], lines: [String: [SideItem]], expanded: Set<String>, flat: Bool)
    -> [SessionRowState]
  {
    var rowOf: [String: String] = [:]
    for row in rows { for tab in row.tabs.isEmpty ? [row.id] : row.tabs { rowOf[tab] = row.id } }
    var parent: [String: String] = [:]
    if !flat {
      for row in rows {
        for tab in row.tabs {
          if let by = row.dispatchedBy[tab], let up = rowOf[by], up != row.id {
            parent[row.id] = up
            break
          }
        }
      }
      for start in Array(parent.keys) {
        var seen: Set<String> = [start]
        var at = parent[start]
        while let up = at {
          if up == start {
            parent[start] = nil
            break
          }
          if seen.contains(up) { break }
          seen.insert(up)
          at = parent[up]
        }
      }
    }
    var items: [String: [SideItem]] = [:]
    for row in rows {
      var seen: Set<String> = []
      var merged: [SideItem] = []
      for tab in row.tabs.isEmpty ? [row.id] : row.tabs {
        let asking = status.facts.asking[tab] ?? []
        for var item in lines[tab] ?? [] where !seen.contains(item.id) {
          seen.insert(item.id)
          if item.kind == nil && item.attention == nil { item.attention = asking.contains(item.id) }
          merged.append(item)
        }
      }
      if !merged.isEmpty { items[row.id] = merged }
    }
    let open = Set(
      rows.filter { row in (row.tabs.isEmpty ? [row.id] : row.tabs).contains(where: expanded.contains) }.map(\.id))
    // Only a row a dispatch links needs its shown tab: its title is drawn against its dispatcher's, and its status is
    // counted in its dispatcher's fold row. Any other row's title and status do not change what is worked out here.
    let linked = Set(parent.keys).union(parent.values)
    var titles: [String: String] = [:]
    let sessions = rows.map { row in
      guard linked.contains(row.id) else {
        return NestSession(id: row.id, title: row.title, status: .idle, dispatcher: nil)
      }
      let shown = shownRow(row)
      titles[row.id] = shown.title
      return NestSession(
        id: row.id, title: shown.title, status: status.live(shown.id).glyph.stored, dispatcher: parent[row.id])
    }
    let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    return SessionGroups.nest(sessions, items: items, expanded: open).compactMap { nested in
      guard var row = byId[nested.id] else { return nil }
      row.depth = nested.depth
      row.shownTitle = nested.title == (titles[row.id] ?? row.title) ? nil : nested.title
      row.fold = nested.fold
      row.after = nested.after
      return row
    }
  }

  /// The open tabs of the worktree `id` is a tab of; empty when it is no tab.
  func tabs(of id: String) -> [String] {
    guard let worktree = state.worktrees.first(where: { $0.tabs.contains { $0.id == id } }) else { return [] }
    return open(worktree.tabs).map(\.id)
  }

  func title(_ id: String) -> String {
    state.row(id)?.title ?? state.worktrees.lazy.flatMap(\.tabs).first { $0.id == id }?.title ?? id
  }

  /// Closes `ids`, asking first when the close interrupts an agent (lifecycle.ts) or closes several at once
  /// (batch-actions.ts). Returns the session to show afterwards: `selected` itself when it stays open.
  func request(_ ids: [String], selected: String) -> String? {
    let ids = ids.filter { !closed.contains($0) }
    guard !ids.isEmpty else { return selected }
    let asks = ids.count > 1 || ids.contains { status.state($0).map { StatusRules.isActive($0.status) } ?? false }
    if asks {
      pendingClose = ids
      return selected
    }
    return close(ids, selected: selected)
  }

  /// Closes without asking. Returns the session to show: `selected`, or its neighbour when it was closed.
  func close(_ ids: [String], selected: String) -> String? {
    var shown: String? = selected
    var closing: [String] = []
    for id in ids where !closed.contains(id) {
      if id == shown { shown = TabRules.neighbour(closing: id, tabs: tabs(of: id), all: all) }
      closed.insert(id)
      status.forget(id)
      closing.append(id)
      endTerminal(id)
    }
    pendingClose = []
    if !closing.isEmpty { onClose(closing) }
    return shown
  }
}

/// One section of the sidebar: the pinned group, a project, or a status group.
struct SidebarSection: Identifiable {
  enum Kind {
    case pinned
    case project(ProjectGroupState)
    case status(SessionStatus)
  }

  let kind: Kind
  let rows: [SessionRowState]

  /// What `SessionTabs.collapsed` holds for it.
  var id: String {
    switch kind {
    case .pinned: Self.pinnedId
    case .project(let group): group.id
    case .status(let glyph): Self.statusId(glyph)
    }
  }

  /// The pinned group's id in `SessionTabs.collapsed` (and workspace.json's `pinnedCollapsed`).
  static let pinnedId = "pinned"
  static func statusId(_ glyph: SessionStatus) -> String { "status:" + glyph.stored.rawValue }
}

/// The session keys and the close confirmation, on each window; it also tells the status store which session is
/// being looked at (in the window with the keyboard, PRD F20 · 多窗口 “看得见”). A clicked notification is the main
/// window's to handle.
struct SessionKeys: ViewModifier {
  /// The window's panes: its shown session, its sidebar row, and while the main area is split (PRD F20) every pane's
  /// session on screen.
  let layout: PaneLayout
  /// Which window this is (AppWindows).
  var windowKey = AppWindows.main
  @Environment(AppWindows.self) private var windows: AppWindows?
  @Environment(SessionTabs.self) private var tabs
  @Environment(StatusStore.self) private var status
  @Environment(Overlays.self) private var overlays
  @Environment(\.appearsActive) private var active

  func body(content: Content) -> some View {
    content
      .background {
        // The keys work in the window itself; the menus show ⌘W and ⌃Tab / ⌃⇧Tab too (WindowMenus).
        Group {
          key("w", .command) { closeShown() }
          key(.tab, .control) { step(1) }
          // ⇧ turns Tab into back-tab and ] [ into } { (a key event's characters ignore every modifier but ⇧).
          key(KeyEquivalent("\u{19}"), [.control, .shift]) { step(-1) }
          key("}", [.command, .shift]) { step(1) }
          key("{", [.command, .shift]) { step(-1) }
          ForEach(1...9, id: \.self) { n in
            key(KeyEquivalent(Character("\(n)")), .command) { show(TabRules.nth(n, visible: tabs.visible)) }
          }
        }
        .opacity(0)
        .accessibilityHidden(true)
        // Behind an open ⌘K palette the session keys are off: ⌘W there must not close the session underneath.
        .disabled(overlays.palette)
        // What the window shows, read in its own view: a switch runs that, not these keys (ROADMAP P14).
        Isolated {
          Color.clear
            .onChange(of: viewing, initial: true) { _, viewing in
              // Only what the window with the keyboard shows counts; a window in the back does not take that over.
              guard viewing.focused || (windows?.keyWindow ?? AppWindows.main) == windowKey else { return }
              status.setViewing(shown: viewing.shown, focused: viewing.focused)
            }
        }
      }
      .alert(
        Text(confirmTitle), isPresented: confirming,
        actions: {
          Button(role: .destructive) {
            show(tabs.close(tabs.pendingClose, selected: selectedTab))
          } label: {
            Text(tabs.pendingClose.count > 1 ? "关闭 \(tabs.pendingClose.count) 个" : "关闭会话")
          }
          Button("取消", role: .cancel) { tabs.pendingClose = [] }
        },
        message: {
          Text(confirmMessage)
        }
      )
      // A badge set while the app was still launching does not show: set it again once the window is up.
      .onAppear {
        status.showBadge()
        tabs.closeShown = closeShown
        tabs.stepTab = step
      }
      .onChange(of: overlays.notice, initial: true) { _, tag in
        guard windowKey == AppWindows.main, let tag else { return }
        overlays.notice = nil
        openNotice(tag)
      }
      #if DEBUG
        .onAppear {
          StatusPreview.attach(
            .init(
              status: status, tabs: tabs,
              selection: Binding(get: { [layout] in layout.selection }, set: { [layout] in layout.selection = $0 }),
              selectedTab: Binding(get: { [layout] in layout.current }, set: { [layout] in layout.current = $0 })))
        }
      #endif
  }

  private struct Viewing: Equatable {
    let shown: Set<String>
    let focused: Bool
  }

  /// The window's sidebar row and shown session, read in the keys' actions and the viewing view only: as bindings they
  /// would run these keys on every switch (ROADMAP P14).
  private var selection: SidebarSelection? {
    get { layout.selection }
    nonmutating set { layout.selection = newValue }
  }

  private var selectedTab: String {
    get { layout.current }
    nonmutating set { layout.current = newValue }
  }

  /// The sessions the window shows: none on the overview, every pane's while split, else the shown one.
  private var viewing: Viewing {
    let panes = layout.split?.sessions ?? []
    return Viewing(
      shown: selection == .overview ? [] : panes.isEmpty ? [selectedTab] : Set(panes), focused: active)
  }

  private var confirming: Binding<Bool> {
    Binding(get: { !tabs.pendingClose.isEmpty }, set: { if !$0 { tabs.pendingClose = [] } })
  }

  private var confirmTitle: String {
    let ids = tabs.pendingClose
    if ids.count == 1 { return String(ui: "「\(tabs.title(ids[0]))」正在运行或等你处理，关闭会中断它。") }
    return String(ui: "关闭 \(ids.count) 个会话？")
  }

  private var confirmMessage: String {
    let ids = tabs.pendingClose
    guard ids.count > 1 else { return "" }
    let active = ids.count { status.state($0).map { StatusRules.isActive($0.status) } ?? false }
    let keeps = String(ui: "worktree 和分支都留着。")
    return active > 0 ? String(ui: "其中 \(active) 个正在运行或等你处理，关闭会中断它们。") + "\n" + keeps : keeps
  }

  private func key(_ key: KeyEquivalent, _ modifiers: EventModifiers, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { EmptyView() }.keyboardShortcut(key, modifiers: modifiers)
  }

  /// ⌘W: the session shown (the Electron app's closeActiveSession).
  private func closeShown() {
    show(tabs.request([selectedTab], selected: selectedTab))
  }

  private func step(_ delta: Int) {
    show(TabRules.step(tabs.tabs(of: selectedTab), from: selectedTab, by: delta))
  }

  /// A clicked notification: its session (when still open) or, for a merged one, the overview; the window comes to the
  /// front, out of the Dock when minimised.
  private func openNotice(_ tag: String) {
    // Shown in another window: that window comes forward with it.
    if let windows, tag != StatusRules.overviewTag, windows.reveal(tag, from: windowKey) {
      NSApp.activate()
      return
    }
    if tag == StatusRules.overviewTag {
      selection = .overview
    } else if tabs.all.contains(tag) {
      show(tag)
    }
    NSApp.activate()
    guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  /// Shows a session in the session screen; with none left, the welcome page (AppShell.tsx `EmptyMain`).
  private func show(_ id: String?) {
    guard let id else {
      // ⌘1–⌘9 with nothing to show keep the overview where it is.
      if tabs.all.isEmpty, selection != .overview { selection = nil }
      return
    }
    selectedTab = id
    selection = .session(id)
  }
}
