// The sidebar (Figma 138A Sidebar, 141C–H): 总览 with the count of sessions waiting on you, 打开项目…, then a section per
// project (or per status, 141H) with its session rows, and 额度 / 定时任务 / 设置 at the bottom. A source list in
// NavigationSplitView's sidebar column, so the system draws the floating glass. The selection is the Session Row
// component's grey pill, not the list's accent highlight, and each section's chevron always shows. A project's header
// shows ＋ and … under the pointer (141C–D); a row's context menu has 重命名… / 归档 worktree… / 关闭会话 (141E); ⇧ and
// ⌘ clicks pick several rows, Esc drops the picks and ⌫ closes them (141F–G, sidebar/Sidebar.tsx). A row shown in a
// pane or another window, but not the selected one, has a hairline outline (PRD F20 · 多窗口); 移到新窗口 and a
// project's 在新窗口中打开 open windows of their own.
import SwiftUI
import WaviKit

/// What the sidebar selects: the overview or one session row.
enum SidebarSelection: Hashable {
  case overview
  case session(String)
}

struct Sidebar: View {
  let groups: [ProjectGroupState]
  @Binding var columns: NavigationSplitViewVisibility
  /// 打开项目…: the folder panel, then that project.
  let openProject: () -> Void
  /// The pinned rows, in pinned order (PRD v1.378); drawn above the projects.
  var pinned: [SessionRowState] = []
  @FocusState private var focused: Bool
  /// A row being dragged in the list: the drop line and the rows' frames (PRD v1.378).
  @State private var dragModel = SidebarDragModel()
  @State private var dragActions = SidebarDragActions()
  /// Rows picked with ⇧ / ⌘ clicks, and where the last pick was (the start of a ⇧ range).
  @State private var picked: Set<String> = []
  @State private var anchor: String?
  /// The project whose 移除项目 waits for the user to confirm it.
  @State private var removing: ProjectGroupState?
  @Environment(Overlays.self) private var overlays
  @Environment(SessionTabs.self) private var sessions
  @Environment(StatusStore.self) private var status
  @Environment(WorkspaceStore.self) private var store
  @Environment(GitButtons.self) private var gitButtons
  @Environment(Automation.self) private var automation
  /// The window's panes: a row drags into them (PRD F20).
  @Environment(PaneLayout.self) private var panes: PaneLayout?
  /// Every window's panes: which sessions are shown, a window of their own (PRD F20 · 多窗口).
  @Environment(AppWindows.self) private var windows: AppWindows?

  /// The rows ↑ / ↓ step through: 总览, then every session the sidebar shows.
  private var order: [SidebarSelection] { [.overview] + sessions.visible.map { .session($0) } }

  /// The window's selection (PaneLayout.selection). Not a binding, which runs the view holding it whenever its value
  /// changes: the list reads it only in its actions, the rows in their own views (ROADMAP P14).
  private var selection: SidebarSelection? {
    get { panes?.selection }
    nonmutating set { panes?.selection = newValue }
  }

  /// The shown session, "" on the overview.
  private var current: String {
    if case .session(let id)? = selection { id } else { "" }
  }

  /// The picks the sidebar still shows (a folded or closed row drops out).
  private var picks: [String] { sessions.visible.filter(picked.contains) }

  var body: some View {
    #if DEBUG
      let _ = ModelCheck.noteSidebar(sessions.open(groups), shown: store.shownRow)
    #endif
    ScrollViewReader { scroll in
      list
        // Read in its own view: a switch runs that, not the list (ROADMAP P14).
        .background {
          Isolated {
            Color.clear
              .onChange(of: panes?.selection) { _, row in
                guard case .session(let id)? = row else { return }
                let keys = Self.listKeys(groups, pinned: pinned)
                if let key = keys[id] { scroll.scrollTo(key) }
              }
          }
        }
    }
    .alert(
      Text(verbatim: removeTitle), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      actions: {
        Button("移除项目", role: .destructive) {
          if let group = removing { remove(group) }
        }
        Button("取消", role: .cancel) { removing = nil }
      })
  }

  /// The rows and what they show. A session switch does not run it: the rows read the selection and their worktree's
  /// shown tab themselves (OverviewItem, SessionItem, ShownRow), so only their pills and the rows whose worktree shows
  /// another tab change (ROADMAP P14).
  private var list: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.sidebar)
    #endif
    let sections = sessions.sections(groups, pinned: pinned)
    let keys = Self.listKeys(groups, pinned: pinned)
    let actions = connect(sections)
    return List {
      OverviewItem(layout: panes, value: attention) {
        picked = []
        select(.overview)
      }
      SidebarItem(selected: false, action: openProject) {
        SidebarNavLabel(title: "打开项目…", symbol: "folder", tinted: false)
          .padding(.vertical, 8)
      }
      .disabled(store.isPreview)
      // Figma 139N: a workspace with no project yet says so under 总览 (the welcome page has the way to open one).
      if groups.isEmpty {
        Text("还没有项目")
          .font(.system(size: 13))
          .foregroundStyle(.tertiary)
          .padding(.vertical, 8)
          // Lined up with the nav rows' symbols (139N: x 35, 8 in from where the list starts its rows).
          .padding(.leading, 11)
      }
      ForEach(sections) { section in
        Section {
          if !sessions.collapsed.contains(section.id) {
            ForEach(section.rows.map { KeyedRow(key: keys[$0.id] ?? $0.id, row: $0) }, id: \.key) { keyed in
              let row = keyed.row
              // 138A2 leaves 4 more between two sections than the system does, whose header height is fixed; it goes
              // under the section's last line, a row's members and lines included.
              let gap: CGFloat = row.id == section.rows.last?.id && section.id != sections.last?.id ? 4 : 0
              let trailing = row.fold == nil && row.after.isEmpty
              // The session and the lines under it are one row of the list: the sidebar list makes each of its rows
              // at least 40 high, which spread the 32 pt lines (Figma 142D: 30 + 2) 40 apart.
              ShownRow(row: row, store: store) { shown in
                VStack(alignment: .leading, spacing: 0) {
                  SessionItem(
                    id: shown.id, picked: picked.contains(shown.id), layout: panes, gapAbove: 2,
                    gapBelow: trailing ? gap : 0
                  ) {
                    click(shown.id)
                  } label: {
                    SessionRow(row: shown)
                      .padding(.leading, CGFloat(shown.depth) * SideLineRow.indent)
                  }
                  .walkFrame("row:\(shown.id)")
                  .sidebarRowDrag(shown.id, rowId: row.id, actions: actions, layout: panes)
                  .contextMenu {
                    rowMenu(shown.id, worktreeId: row.worktreeId ?? store.worktree(of: shown.id)?.id)
                  }
                  if let fold = shown.fold {
                    SidebarItem(selected: false, gapAbove: 2, gapBelow: shown.after.isEmpty ? gap : 0) {
                      store.toggleGroup(owner: shown.id, tabs: shown.tabs)
                    } label: {
                      MembersFoldRow(fold: fold)
                    }
                    .accessibilityAddTraits(.isButton)
                  }
                  ForEach(shown.after, id: \.id) { line in
                    SidebarItem(
                      selected: false, gapAbove: 2, gapBelow: line.id == shown.after.last?.id ? gap : 0, trailing: 2
                    ) {
                      // Figma 74D: a workflow run's row folds its phases; any other line selects its session.
                      if line.kind == .workflow {
                        sessions.toggleRun(line.id)
                      } else {
                        picked = []
                        select(.session(shownSession(line.sessionId)))
                      }
                    } label: {
                      SideLineRow(line: line)
                    }
                    .walkFrame("line:\(line.id)")
                  }
                }
              }
              .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
          }
        } header: {
          header(section)
        }
      }
    }
    .listStyle(.sidebar)
    // 138A2: 总览 at y 44 of the sidebar, 4 above where the system starts the list. Out 8 on each side (PRD v1.385): the
    // system's list leaves the pills 18 from the panel's edges, 138A2 has them 10 in.
    .padding(.top, -4)
    .padding(.horizontal, -8)
    .overlay(alignment: .topLeading) {
      Isolated { SidebarDropLine(model: dragModel) }
    }
    .background {
      // Esc ends a drag in PaneLayout (`cancelDrag`): its line goes with it.
      Isolated {
        Color.clear.onChange(of: panes?.drag) { _, drag in
          if drag == nil { dragModel.landing = nil }
        }
      }
    }
    .background { SidebarPanel().ignoresSafeArea() }
    // The rows are buttons so the selection can be the grey pill; the list keeps the keyboard focus and moves it.
    .focusable()
    .focused($focused)
    .defaultFocus($focused, true)
    // onKeyPress, not onMoveCommand: the list's table view takes the move commands before SwiftUI sees them.
    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
      step(press.key == .upArrow ? -1 : 1)
      return .handled
    }
    .onKeyPress(.escape) {
      guard !picked.isEmpty else { return .ignored }
      picked = []
      return .handled
    }
    .onKeyPress(keys: [.delete, .deleteForward]) { _ in
      let picks = self.picks
      guard picks.count > 1 else { return .ignored }
      close(picks)
      return .handled
    }
    .onAppear { focused = true }
    .contextMenu { groupingMenu }
    .safeAreaInset(edge: .bottom) { footer }
    .toolbar(removing: .sidebarToggle)
    .toolbar {
      // In full screen a collapsed sidebar's toolbar items stay in the toolbar, next to the detail's own toggle
      // (MainWindow.columnsView), so they are dropped with the column instead of left to the system.
      if columns != .detailOnly {
        // Two separate capsules 4 pt apart at the sidebar's trailing edge (138A Window/Button), not one shared glass.
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .primaryAction) {
          HStack(spacing: 4) {
            SidebarToggle(columns: $columns)
            WindowButton(title: "新建会话", symbol: "square.and.pencil") { overlays.newSession = true }
          }
          // 12 from the sidebar's trailing edge (138A2 Window/Button at x 216–252 of 264); the system puts them at 4.
          .padding(.trailing, 8)
        }
        .sharedBackgroundVisibility(.hidden)
      }
    }
  }

  /// The session a line hangs under, as its row's worktree shows it now: a line names its row by the sidebar model's
  /// row, the worktree's first tab.
  private func shownSession(_ rowId: String) -> String {
    groups.lazy.flatMap(\.rows).first { $0.id == rowId }.map { store.shownRow($0).id } ?? rowId
  }

  /// A row with the list's identity for it (`listKeys`).
  private struct KeyedRow {
    let key: String
    let row: SessionRowState
  }

  /// Each row's identity in the list, by the row's session and its worktree's other tabs: its worktree's folder, which
  /// stays when another of the worktree's tabs is shown, so the list redraws the row in place instead of removing it
  /// and inserting another (ROADMAP P14); the session itself for a row without a folder, or whose folder another row
  /// has too. Scrolling to a row goes by it too, from any of its tabs.
  private static func listKeys(_ groups: [ProjectGroupState], pinned: [SessionRowState] = []) -> [String: String] {
    let rows = pinned + groups.flatMap(\.rows)
    var folders: [String: Int] = [:]
    for row in rows { if let path = row.worktreePath { folders[path, default: 0] += 1 } }
    var keys: [String: String] = [:]
    for row in rows {
      let folder = row.worktreePath.flatMap { folders[$0] == 1 ? $0 : nil }
      let key = folder.map { "worktree:" + $0 } ?? row.id
      for id in [row.id] + row.members.map(\.id) where keys[id] == nil { keys[id] = key }
    }
    return keys
  }

  /// 额度, 定时任务 and 设置 (141C), on the 总览 row's icon column (138A2: each item 32 high, the last 10 above the
  /// sidebar's bottom; 8 further out than the frame since PRD v1.385, with the list).
  private var footer: some View {
    VStack(spacing: 0) {
      footerItem("额度", symbol: "gauge.with.needle", value: usage) {
        UserDefaults.standard.set(SettingsSection.usage.rawValue, forKey: SettingsWindow.sectionKey)
        overlays.settings = true
      }
      let scheduled = automation.schedules.count(where: \.enabled)
      footerItem("定时任务", symbol: "clock", value: scheduled > 0 ? "\(scheduled)" : nil) { overlays.schedules = true }
      footerItem("设置", symbol: "gearshape", value: nil) { overlays.settings = true }
    }
    .padding(.leading, 18)
    .padding(.trailing, 10)
    .padding(.bottom, 9)
  }

  private func footerItem(_ title: LocalizedStringKey, symbol: String, value: String?, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      SidebarNavLabel(title: title, symbol: symbol, tinted: false, value: value)
        // The value 10 in from the hover pane's edge, as 总览's count and the session rows' times sit in their pills.
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 32)
        .contentShape(.rect)
    }
    // The footer's labels start 8 in from the session pills; the pane reaches out to the pills' leading edge.
    .buttonStyle(StateButtonStyle(shape: .rounded(8), bleed: EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 0)))
  }

  /// 总览's count: the sessions waiting on you (Sidebar.tsx's board badge).
  private var attention: String? { status.attention > 0 ? "\(status.attention)" : nil }

  /// 额度's value: the most used plan window's percent (the toolbar meter's face without a session).
  private var usage: String? {
    guard
      case .window(let window, _)? = UsageMeter.face(session: "", kind: nil, now: Date().timeIntervalSince1970 * 1000)
    else { return nil }
    return UsageDisplay.percentText(window.percent)
  }

  // MARK: - Sections

  @ViewBuilder
  private func header(_ section: SidebarSection) -> some View {
    let expanded = !sessions.collapsed.contains(section.id)
    let toggle = {
      if expanded { sessions.collapsed.insert(section.id) } else { sessions.collapsed.remove(section.id) }
      picked.subtract(section.rows.flatMap { [$0.id] + $0.members.map(\.id) })
    }
    switch section.kind {
    case .pinned:
      SectionHeader(
        title: String(ui: "sidebar.pinned", defaultValue: "置顶"), count: nil, expanded: expanded, toggle: toggle
      )
      .walkFrame("section:pinned")
      .contextMenu { groupingMenu }
    case .project(let group):
      SectionHeader(title: group.name, count: nil, expanded: expanded, toggle: toggle) {
        projectMenu(group)
      } add: {
        newSession(in: group)
      }
      .walkFrame("section:\(group.id)")
      .contextMenu { projectMenu(group) }
    case .status(let glyph):
      SectionHeader(title: glyph.word, count: section.rows.count, expanded: expanded, toggle: toggle)
        .contextMenu { groupingMenu }
    }
  }

  /// 会话分组 (Figma 141H): by project or by status, on the list's and the status headers' context menu.
  @ViewBuilder
  private var groupingMenu: some View {
    Picker("会话分组", selection: Bindable(sessions).groupByStatus) {
      Text("项目").tag(false)
      Text("状态").tag(true)
    }
    .pickerStyle(.inline)
  }

  /// A project's … and context menu (141D; session-actions.ts `openProjectMenu`).
  @ViewBuilder
  private func projectMenu(_ group: ProjectGroupState) -> some View {
    Button("新建会话…") { newSession(in: group) }
      .keyboardShortcut("n")
    // 设置 · 自动化 · leader 会话, while the project has none (session-actions.ts `openProjectMenu`, Figma 148A).
    if automation.settings.dispatch.leader, !store.isPreview, store.leader(of: group.id) == nil {
      Button("新建 leader…") {
        overlays.newSessionLeader = true
        newSession(in: group)
      }
    }
    Button("在新窗口中打开") { windows?.openProject(group.id) }
      .disabled(store.isPreview || windows.map { $0.window(ofProject: group.id) == nil && !$0.canOpen } ?? true)
    Button("在 Finder 中显示") {
      if let folder = group.folder { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
    }
    .disabled(group.folder == nil)
    Button("复制路径") {
      guard let folder = group.folder else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(folder, forType: .string)
    }
    .disabled(group.folder == nil)
    Divider()
    Button("移除项目") { askRemove(group) }
      .disabled(store.isPreview)
  }

  private func newSession(in group: ProjectGroupState) {
    overlays.newSessionProject = group.id
    overlays.newSession = true
  }

  // MARK: - Rows

  /// A row's context menu (141E; session-actions.ts `openSessionContextMenu`); on one of several picked rows, closing
  /// them all (141F, `openPickedSessionsMenu`).
  @ViewBuilder
  private func rowMenu(_ id: String, worktreeId: String?) -> some View {
    // The picks only while this row is one of several: working them out reads every row's shown tab.
    let picks = picked.count > 1 && picked.contains(id) ? self.picks : []
    if picks.count > 1, picks.contains(id) {
      Button("关闭 \(picks.count) 个会话") { close(picks) }
    } else {
      Button("重命名…") {
        select(.session(id))
        sessions.renaming = id
      }
      .disabled(store.isPreview)
      if let worktreeId {
        let pinned = store.isPinned(worktreeId)
        Button(pinned ? String(ui: "取消置顶") : String(ui: "置顶")) {
          if pinned { store.unpinWorktree(worktreeId) } else { store.pinWorktree(worktreeId) }
        }
        .keyboardShortcut("p", modifiers: [.option, .command])
        .disabled(store.isPreview)
      }
      Button("移到新窗口") { windows?.moveToNewWindow(id) }
        .disabled(store.isPreview || windows?.canOpen != true)
      if let place = gitButtons.place(id), !place.isMain {
        Divider()
        Button("归档 worktree…") { Task { await gitButtons.archive(place) } }
      }
      Divider()
      Button("关闭会话") { close([id]) }
        .keyboardShortcut("w")
    }
  }

  // MARK: - Row drag (PRD v1.378)

  /// The rows a drag can land among, in drawn order, read from the sections (none while grouped by status: there a
  /// drag is only for the panes).
  private func dragRows(_ sections: [SidebarSection]) -> [SidebarDragRowInfo] {
    guard !sessions.groupByStatus else { return [] }
    var rows: [SidebarDragRowInfo] = []
    for section in sections where !sessions.collapsed.contains(section.id) {
      let group: SidebarDragGroup
      switch section.kind {
      case .pinned: group = .pinned
      case .project(let project): group = .project(project.id)
      case .status: continue
      }
      for row in section.rows {
        guard let worktree = row.worktreeId else { continue }
        rows.append(SidebarDragRowInfo(rowId: row.id, worktreeId: worktree, group: group, depth: row.depth))
      }
    }
    return rows
  }

  private func connect(_ sections: [SidebarSection]) -> SidebarDragActions {
    dragModel.rows = dragRows(sections)
    let ids = Set(dragModel.rows.map(\.rowId))
    dragModel.frames = dragModel.frames.filter { ids.contains($0.key) }
    let actions = dragActions
    actions.placed = { rowId, frame in
      dragModel.frames[rowId] = frame.width > 0 && frame.height > 0 ? frame : nil
    }
    actions.removed = { rowId in dragModel.frames[rowId] = nil }
    actions.dragged = { id, rowId, location in
      guard panes?.isCancelled(id) != true else {
        dragModel.landing = nil
        return
      }
      panes?.dragMoved(id, to: location)
      dragModel.landing = sidebarDrop(rowId, at: location)
    }
    actions.dropped = { id, rowId, location in
      dragModel.landing = nil
      if panes?.isCancelled(id) == true {
        panes?.dragEnded(id, at: .zero)
        return
      }
      if let drop = sidebarDrop(rowId, at: location) {
        dropRow(drop, rowId: rowId)
        panes?.endDrag()
        return
      }
      panes?.dragEnded(id, at: location)
    }
    return actions
  }

  private func sidebarDrop(_ rowId: String, at location: CGPoint) -> SidebarDrop? {
    SidebarDrag.drop(
      rowId: rowId, at: location, rows: dragModel.rows, frames: dragModel.frames,
      projectOf: { id in store.file.worktrees.first { $0.id == id }?.projectId })
  }

  private func dropRow(_ drop: SidebarDrop, rowId: String) {
    guard let dragged = dragModel.rows.first(where: { $0.rowId == rowId }) else { return }
    let worktree = dragged.worktreeId
    switch (dragged.group, drop.group) {
    case (.pinned, .pinned):
      store.pinWorktree(worktree, before: drop.anchor)
    case (.pinned, .project(let project)):
      guard store.file.worktrees.first(where: { $0.id == worktree })?.projectId == project else { return }
      store.unpinWorktree(worktree, before: drop.anchor)
    case (.project, .pinned):
      store.pinWorktree(worktree, before: drop.anchor)
    case (.project(let mine), .project(let target)):
      guard mine == target else { return }
      store.moveWorktree(worktree, before: drop.anchor)
    }
  }

  /// A click selects the row; with ⌘ it picks or unpicks it, with ⇧ it picks the rows from the last pick to it
  /// (Sidebar.tsx `pickSessions`). The shown row counts as picked when picking starts.
  private func click(_ id: String) {
    let flags = NSEvent.modifierFlags
    guard flags.contains(.shift) || flags.contains(.command) else {
      picked = []
      anchor = id
      // The keyboard follows the session into its terminal or composer (SplitArea), as the Electron app's does.
      selection = .session(id)
      return
    }
    picked = Self.pick(
      id, range: flags.contains(.shift), rows: sessions.visible, picked: picked, anchor: anchor, current: current)
    anchor = id
    focused = true
  }

  /// The picks after a ⇧ (`range`) or ⌘ click on `id` (sidebar/model.ts `pickSessions`): the shown row joins them when
  /// picking starts on another row; ⇧ adds the rows from the last click (else the shown row) to `id`, ⌘ toggles `id`.
  static func pick(
    _ id: String, range: Bool, rows: [String], picked: Set<String>, anchor: String?, current: String
  ) -> Set<String> {
    var next = picked.filter(rows.contains)
    if next.isEmpty, current != id, rows.contains(current) { next = [current] }
    guard range else {
      if next.contains(id) { next.remove(id) } else { next.insert(id) }
      return next
    }
    let start = anchor.flatMap(rows.firstIndex(of:)) ?? rows.firstIndex(of: current)
    if let start, let end = rows.firstIndex(of: id) {
      next.formUnion(rows[min(start, end)...max(start, end)])
    } else {
      next.insert(id)
    }
    return next
  }

  /// Closes rows, asking first when that interrupts an agent or closes several (SessionTabs.request); the picks stay
  /// for a cancelled confirmation, and closed rows leave them by themselves.
  private func close(_ ids: [String]) {
    guard let next = sessions.request(ids, selected: current) else {
      // The last session closed: nothing is left to show, so the welcome page (AppShell.tsx `EmptyMain`).
      selection = nil
      return
    }
    if next != current, !next.isEmpty { selection = .session(next) }
  }

  // MARK: - 移除项目

  /// Asks first only when the project has sessions running or waiting on you (lifecycle.ts `removeProjectConfirmation`).
  private func askRemove(_ group: ProjectGroupState) {
    let active = store.sessionIds(ofProject: group.id).count {
      status.state($0).map { StatusRules.isActive($0.status) } ?? false
    }
    if active > 0 { removing = group } else { remove(group) }
  }

  private var removeTitle: String {
    guard let group = removing else { return "" }
    let active = store.sessionIds(ofProject: group.id).count {
      status.state($0).map { StatusRules.isActive($0.status) } ?? false
    }
    return String(ui: "「\(group.name)」有 \(active) 个会话正在运行或等你处理，移除项目会中断它们。")
  }

  /// Ends the project's sessions, then drops it from the workspace (its folder stays on disk).
  private func remove(_ group: ProjectGroupState) {
    removing = nil
    let ids = store.sessionIds(ofProject: group.id)
    let next = sessions.close(ids, selected: current)
    store.removeProject(group.id)
    picked.subtract(ids)
    if ids.contains(current) { selection = next.map { .session($0) } ?? (sessions.visible.first.map { .session($0) }) }
  }

  private func select(_ row: SidebarSelection) {
    selection = row
    focused = true
  }

  private func step(_ offset: Int) {
    let rows = order
    guard let current = selection else {
      selection = rows.first
      return
    }
    // A session in a collapsed section is not in the order: the arrows leave it selected.
    guard let index = rows.firstIndex(of: current) else { return }
    picked = []
    let next = rows[min(max(index + offset, 0), rows.count - 1)]
    // The sidebar keeps the keyboard, so the next arrow steps on (the session's views do not take it as they show).
    // Only when the selection moves: at the first or last row nothing changes and nothing would clear it again.
    guard next != current else { return }
    if case .session(let id) = next { SessionFocus.sidebarKeeps = id }
    selection = next
  }
}

/// The 2 pt line where a dragged row would land (Figma 170D): the system accent, in the gap between two rows, in
/// the window's global space (the list's frames are).
private struct SidebarDropLine: View {
  let model: SidebarDragModel

  var body: some View {
    let drop = model.landing
    GeometryReader { proxy in
      if let drop {
        let origin = proxy.frame(in: .global).origin
        Capsule()
          .fill(Color.accentColor)
          .frame(width: drop.lineWidth, height: 2)
          .offset(x: drop.lineX - origin.x, y: drop.lineY - origin.y - 1)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The sidebar's small toolbar button (Figma Window/Button, Medium): a 36 × 24 Liquid Glass capsule around a symbol.
struct WindowButton: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13))
        .frame(width: 36, height: 24)
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)  // plain: the glass capsule is interactive glass, which draws its own hover and press
    .glassEffect(.regular.interactive(), in: .capsule)
    .help(Text(title))
    .accessibilityLabel(Text(title))
  }
}

/// Hides or shows the sidebar column; it replaces the system toggle so it can sit before 新建会话 (Figma 138A). The 显示
/// menu shows its ⌃⌘S too (WindowMenus).
struct SidebarToggle: View {
  @Binding var columns: NavigationSplitViewVisibility
  @Environment(Overlays.self) private var overlays

  var body: some View {
    let hidden = columns == .detailOnly
    WindowButton(title: hidden ? "显示侧栏" : "隐藏侧栏", symbol: "sidebar.left") {
      withAnimation { columns = hidden ? .all : .detailOnly }
    }
    // Not behind an open ⌘K palette.
    .keyboardShortcut(overlays.palette ? nil : KeyboardShortcut("s", modifiers: [.command, .control]))
  }
}

/// A sidebar row as a button on the Session Row component's selection pill: inset 10 from the list's sides (x 18–246 of
/// the 264 pt sidebar, 138A2), radius 8, filled with SidebarPanelStyle.selection.
private struct SidebarItem<Label: View>: View {
  let selected: Bool
  /// Shown in a pane or another window: a hairline round the pill (SessionRow.module.css `data-shown`).
  var outlined = false
  /// Empty space over and under the pill, part of the row (138A2's list leaves 2 between items).
  var gapAbove: CGFloat = 0
  var gapBelow: CGFloat = 0
  /// Between the label and the pill's trailing edge: 10 for a session's own rows, 2 for the lines under it, whose
  /// model or count ends 12 in from the list's edge (Figma 142D).
  var trailing: CGFloat = 10
  let action: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Button(action: action) {
      label
        .padding(.leading, 8)
        .padding(.trailing, trailing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: selected ? SidebarPanelStyle.selection : .clear), in: .rect(cornerRadius: 8))
        .overlay {
          if outlined { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1) }
        }
        .contentShape(.rect)
        // The list's rows start 8 from the sidebar's edges; the pill is 2 further in.
        .padding(.horizontal, 2)
        .padding(.top, gapAbove)
        .padding(.bottom, gapBelow)
    }
    // The pane sits on the pill, not on the gaps over and under it.
    .buttonStyle(
      StateButtonStyle(
        shape: .rounded(8), bleed: EdgeInsets(top: -gapAbove, leading: -2, bottom: -gapBelow, trailing: -2))
    )
    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A sidebar model's row as its worktree shows it (WorkspaceStore.shownRow), with what the list worked out for it (its
/// nesting, the title drawn, the fold and lines): reading the shown tab here, a switch that shows another tab of a
/// worktree runs this row, not the list (ROADMAP P14).
private struct ShownRow<Content: View>: View {
  let row: SessionRowState
  let store: WorkspaceStore
  @ViewBuilder let content: (SessionRowState) -> Content

  var body: some View {
    var shown = store.shownRow(row)
    shown.depth = row.depth
    shown.shownTitle = row.shownTitle
    shown.fold = row.fold
    shown.after = row.after
    return content(shown)
  }
}

/// A session's row: selected when the window shows it (or it is picked), outlined when another pane or window does.
/// Each row reads that here, so a switch runs the rows' pills, not the list.
private struct SessionItem<Label: View>: View {
  let id: String
  let picked: Bool
  /// The window's panes, whose `selection` is the selected row.
  let layout: PaneLayout?
  var gapAbove: CGFloat = 0
  var gapBelow: CGFloat = 0
  let action: () -> Void
  @ViewBuilder let label: Label
  /// Every window's panes: which sessions are shown (PRD F20 · 多窗口).
  @Environment(AppWindows.self) private var windows: AppWindows?

  var body: some View {
    let selected = picked || layout?.selection == .session(id)
    SidebarItem(
      selected: selected, outlined: !selected && windows?.shownAnywhere.contains(id) == true, gapAbove: gapAbove,
      gapBelow: gapBelow, action: action
    ) {
      label
    }
  }
}

/// 总览, selected on the board: the symbol takes the accent then, as the settings sections do (138G2).
private struct OverviewItem: View {
  let layout: PaneLayout?
  /// The sessions waiting on you.
  let value: String?
  let action: () -> Void

  var body: some View {
    let selected = layout?.selection == .overview
    SidebarItem(selected: selected, action: action) {
      SidebarNavLabel(title: "总览", symbol: "square.grid.2x2", tinted: selected, value: value)
        .padding(.vertical, 8)
    }
  }
}

/// 总览 and 设置: a symbol about 17 pt wide in a 22 pt box, 6 before a 13 pt medium title (138A2 Item).
private struct SidebarNavLabel: View {
  let title: LocalizedStringKey
  let symbol: String
  let tinted: Bool
  /// A count or percent at the trailing edge (141C: 总览's waiting sessions, 额度, 定时任务).
  var value: String?

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: symbol)
        .font(.system(size: 18))
        .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(nsColor: SidebarPanelStyle.label)))
        .frame(width: 22)
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
      if let value {
        Spacer(minLength: 4)
        Text(verbatim: value)
          .font(.system(size: 12))
          .monospacedDigit()
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
      }
    }
  }
}

/// A section's name with its chevron, which folds or unfolds its rows. A project's shows ＋ (新建会话) and … (its menu)
/// before the chevron under the pointer (141C); a status group's shows its count (141H).
private struct SectionHeader<Menu: View>: View {
  let title: String
  let count: Int?
  let expanded: Bool
  let toggle: () -> Void
  @ViewBuilder let menu: Menu
  var add: (() -> Void)?
  @State private var hovering = StateButtonStyle.hoverAll

  var body: some View {
    HStack(spacing: 0) {
      Button(action: toggle) {
        // In line with the rows' status glyphs (138A Section Header: x 34 in the window, the system puts it at 22).
        Text(verbatim: title)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.header))
          .padding(.leading, 12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)  // plain: the whole header row draws its hover pane (below)
      if let count {
        Text(verbatim: "\(count)")
          .monospacedDigit()
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
          .padding(.trailing, 4)
      }
      if let add {
        // Under the pointer only, but kept in the view tree: an open … menu stays when the pointer moves onto it.
        HStack(spacing: 0) {
          Button(action: add) {
            Image(systemName: "plus").frame(width: 20, height: 20).contentShape(.rect)
          }
          .buttonStyle(SectionHeader.iconStyle)
          .help(Text("新建会话"))
          .accessibilityLabel(Text("新建会话"))
          SwiftUI.Menu {
            menu
          } label: {
            Image(systemName: "ellipsis").frame(width: 20, height: 20).contentShape(.rect)
          }
          .menuStyle(.button)
          .buttonStyle(SectionHeader.iconStyle)
          .menuIndicator(.hidden)
          .fixedSize()
          .accessibilityLabel(Text("更多"))
        }
        .opacity(hovering ? 1 : 0)
        .allowsHitTesting(hovering)
      }
      // 138A2 Disclosure: ending at x 244 of the sidebar, in line with the rows' agent marks; a 20 pt box, so its hover
      // pane is the same square as + and …'s.
      Button(action: toggle) {
        Image(systemName: "chevron.down")
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
          .rotationEffect(.degrees(expanded ? 0 : -90))
          .frame(width: 20, height: 20)
          .contentShape(.rect)
      }
      .buttonStyle(SectionHeader.iconStyle)
      .accessibilityLabel(Text(expanded ? "折叠" : "展开"))
      // 18 from the edge: the row's pane ends on the session pills' edge, 2 past the chevron's box.
      .padding(.trailing, 18)
    }
    .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
    .font(.system(size: 11, weight: .bold))
    // 30 high, so the row's pane (24) holds the icons' own (20) with 2 around them.
    .frame(height: 30)
    // Hovering anywhere on the row lays one pane under all of it, + … and ⌄ included, on the session pills' edges (4
    // in from the title's frame, 2 past the chevron's box so its own pane has 2 around it on every side), 3 in from the
    // cell's top and bottom.
    // Before the lift, so the pane moves with what it holds and they stay centred in it.
    .background {
      if hovering {
        StatePane(shape: .rounded(6)).padding(.leading, 4).padding(.trailing, 16).padding(.vertical, 3)
      }
    }
    // The system's header row puts the name 2 pt low.
    .offset(y: -2)
    .onHover { hovering = $0 || StateButtonStyle.hoverAll }
  }

  /// + … ⌄ inside the row's pane: a 20 pt rounded square on their own 20 pt frames, so it sits whole inside the row's
  /// 24 pt pane with 2 around it (a round 24 pt pane stuck out of it).
  static var iconStyle: StateButtonStyle { StateButtonStyle(shape: .rounded(5)) }
}

extension SectionHeader where Menu == EmptyView {
  init(title: String, count: Int?, expanded: Bool, toggle: @escaping () -> Void) {
    self.init(title: title, count: count, expanded: expanded, toggle: toggle, menu: { EmptyView() }, add: nil)
  }
}

/// One session: status, title, agent mark; below, the current action and the time since it changed. Status, action
/// and time are the session's live status, so a change redraws this row only.
struct SessionRow: View {
  let row: SessionRowState
  @Environment(StatusStore.self) private var status
  @Environment(WorktreeServices.self) private var services
  @AppStorage(SessionRowDetails.key) private var details = true

  var body: some View {
    #if DEBUG
      let _ = StatusPreview.noteDrawn("row:\(row.id)")
    #endif
    let live = status.live(row.id)
    // Figma 164A (PRD v1.360): lines 4 apart; the second always what the session does or last said; the third, unless
    // 设置 · 外观 turns it off (164C), its worktree, PR and time. Without it the time ends the second line (164B).
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        StatusGlyph(status: live.glyph)
        Text(verbatim: row.shownTitle ?? row.title)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        AgentMark(agent: row.agent, size: 14)
      }
      .frame(height: 16)
      actionLine(live, time: !details)
      if details { detailLine(live) }
    }
    // Lines of 16, 14 and 14 with 4 between, 7 over and under.
    .padding(.vertical, 7)
    .overlay(alignment: .bottomLeading) {
      if let progress = Todos.progress(status.facts.todos[row.id] ?? []) { TodoLine(progress: progress) }
    }
  }

  /// The second line's text: what the session does now, else what it last said; 新会话 for an agent that has done
  /// neither yet, so the line is never empty.
  private func action(_ live: SessionLive) -> String {
    if !live.action.isEmpty { return live.action }
    return row.agent == .shell ? "" : String(ui: "新会话")
  }

  private func actionLine(_ live: SessionLive, time: Bool) -> some View {
    HStack(spacing: 6) {
      Text(verbatim: action(live))
        .foregroundStyle(
          live.glyph == .waiting
            ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(Color(nsColor: SidebarPanelStyle.secondary))
        )
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if time, let since = live.since {
        ElapsedText(since: since)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
      }
    }
    .font(.system(size: 11))
    .frame(height: 14)
    .padding(.leading, 22)
  }

  /// The third line: `定时 · ` / `leader · ` for a session a 定时任务 opened or that leads (Figma 142K, sidebar/model.ts
  /// `toRow`), the worktree's folder (the branch in the main checkout, whose folder is the project's name above), the
  /// PR's tag (141I), and the time on the right.
  private func detailLine(_ live: SessionLive) -> some View {
    HStack(spacing: 6) {
      Text(verbatim: place)
        .lineLimit(1)
        .truncationMode(.middle)
      if let path = row.worktreePath, let poll = services.prStatus(path), let pr = poll.pr {
        PrTag(pr: pr, error: poll.error?.message)
      }
      Spacer(minLength: 0)
      if let since = live.since { ElapsedText(since: since) }
    }
    .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
    .font(.system(size: 11))
    .frame(height: 14)
    .padding(.leading, 22)
  }

  private var place: String {
    let folder = row.mainCheckout ? nil : row.worktreePath.map { ($0 as NSString).lastPathComponent }
    let name = folder ?? row.branch
    if row.leader { return name.isEmpty ? "leader" : "leader · \(name)" }
    if row.scheduled { return String(ui: "定时 · \(name)") }
    return name
  }
}

/// 设置 · 外观 · 侧栏 · 会话显示 worktree 和时间 (Figma 164C, PRD v1.360): the session rows' third line, on by default.
/// The native app's own setting: the settings file shared with Electron has no such field.
enum SessionRowDetails {
  static let key = "appearance.sidebar.sessionDetails"
}

/// `#128 ✓` (PRD F16, pull-requests/PrTag.tsx): a PR's number, a mark for its checks while it is open or a draft, and
/// its state when it is not simply open; while the poll fails, `#128 ? 查询失败` in place of a state that may be stale.
/// Colour only on the checks mark, whose shape carries the meaning too; the full description is its tooltip and
/// accessible name.
struct PrTag: View {
  let pr: PullRequestInfo
  let error: String?

  var body: some View {
    let live = pr.state == .open || pr.state == .draft
    HStack(spacing: 3) {
      Text(verbatim: "#\(pr.number)")
        .monospacedDigit()
      if error != nil {
        Image(systemName: "questionmark.circle")
        Text("查询失败")
      } else {
        if live, let mark = Self.mark(pr.checks.state) {
          Image(systemName: mark.symbol).foregroundStyle(mark.tint)
        }
        if pr.state != .open { Text(verbatim: PullRequests.prStateLabel(pr.state, lang: AppLang.lang)) }
      }
    }
    .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
    .fixedSize()
    .help(Text(verbatim: description))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: description))
  }

  private var description: String {
    guard let error else { return PullRequests.prDescription(pr, lang: AppLang.lang) }
    return String(ui: "PR #\(String(pr.number)) · 查询失败：\(error)")
  }

  private static func mark(_ state: ChecksState) -> (symbol: String, tint: Color)? {
    switch state {
    case .none: nil
    case .passing: ("checkmark", .green)
    case .failing: ("xmark", .red)
    case .pending: ("circle.dashed", Color(nsColor: SidebarPanelStyle.tertiary))
    }
  }
}

/// The 1 pt line along the foot of a row whose agent keeps a todo list: as long as the share done (Figma 142C,
/// MetaChips.tsx `TodoLine`). Drawn under the pill's text, in the label's colour.
private struct TodoLine: View {
  let progress: TodoProgress

  var body: some View {
    GeometryReader { box in
      Rectangle()
        .fill(Color(nsColor: SidebarPanelStyle.label))
        .frame(width: box.size.width * CGFloat(progress.done) / CGFloat(max(progress.total, 1)), height: 1)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }
    .accessibilityHidden(true)
  }
}

/// `› N 个成员` and a small glyph and count per status, most urgent first (Figma 111G / 111H, sidebar/FoldRow.tsx): the
/// one row that stands for a session's members; a click opens or folds them and selects nothing.
private struct MembersFoldRow: View {
  let fold: FoldRow

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: fold.expanded ? "chevron.down" : "chevron.right")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
        .frame(width: 16)
      Text("\(fold.total) 个成员")
        .foregroundStyle(Color(nsColor: SidebarPanelStyle.secondary))
      HStack(spacing: 8) {
        ForEach(fold.counts, id: \.status) { count in
          HStack(spacing: 3) {
            StatusGlyph(status: StatusRules.glyph(count.status, phase: nil), size: 10)
              .frame(width: 12, height: 12)
            Text(verbatim: String(count.count)).monospacedDigit()
              .foregroundStyle(Color(nsColor: SidebarPanelStyle.secondary))
          }
        }
      }
      Spacer(minLength: 0)
    }
    .font(.system(size: 11))
    .frame(height: 18)
    .padding(.vertical, 6)
    .padding(.leading, SideLineRow.inset(fold.depth))
    .accessibilityElement(children: .combine)
    .accessibilityValue(Text(fold.expanded ? "已展开" : "已折叠"))
  }
}

/// A line under a session (Figma 44B / 83B / 82′F / 142D, sidebar/SubagentRow.tsx): a subagent (status · task · model),
/// a dispatched session waiting for 开始 (a dashed circle, 待开始), the agent team's `队伍 · N 人` line, or a teammate
/// with what it does on a second line. Display only: a click selects the session it hangs under.
struct SideLineRow: View {
  let line: SideRow
  /// A nested session row's indent per level.
  static let indent: CGFloat = 16

  /// Where a line's glyph column starts at `depth` (1 for a session's own lines): 10 in from its session's glyph.
  static func inset(_ depth: Int) -> CGFloat { 10 + CGFloat(max(depth - 1, 0)) * indent }

  var body: some View {
    // Figma 142D: a line of 14 in a 30 pt row; a teammate's two lines (14 and 13, 1 apart) in a 40 pt row.
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 6) {
        // The team's symbol is 24 wide, so its title starts 12 further in (142D 队伍 · 3 人).
        glyph.frame(width: line.kind == .team ? 28 : 16, height: 14)
        Text(verbatim: line.title)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.label))
          // A run's name is its script's (SubagentRow.module.css `[data-kind='workflow'] .title`: tabular figures).
          .font(line.kind == .workflow ? .system(size: 12).monospacedDigit() : .system(size: 12))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let right = line.right ?? (line.model.isEmpty ? nil : line.model) {
          Text(verbatim: right)
            .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
            // Tabular figures, so a run's and its phases' done / all line up (SubagentRow.module.css `.model`).
            .font(.system(size: 11).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
        }
      }
      .frame(height: 14)
      if let detail = line.detail {
        Text(verbatim: detail)
          .foregroundStyle(Color(nsColor: SidebarPanelStyle.secondary))
          .font(.system(size: 11))
          .lineLimit(1)
          .frame(height: 13)
          .padding(.leading, 22)
      }
    }
    .padding(.vertical, line.detail == nil ? 8 : 6)
    // Figma 74D: a run's phases sit one column in (SubagentRow.module.css `[data-kind='phase']`).
    .padding(.leading, Self.inset(line.depth) + (line.kind == .phase ? Self.indent : 0))
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var glyph: some View {
    switch line.kind {
    case .team:
      Image(systemName: "person.3")
        .font(.system(size: 11))
        .foregroundStyle(Color(nsColor: SidebarPanelStyle.secondary))
    case .pending:
      Circle()
        .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
        .foregroundStyle(Color(nsColor: SidebarPanelStyle.tertiary))
        .frame(width: 11, height: 11)
        .accessibilityLabel(Text("待开始"))
    default:
      StatusGlyph(
        status: StatusRules.glyph(line.glyph ?? (line.attention ? .needsYou : .running), phase: nil), size: 11)
    }
  }
}
