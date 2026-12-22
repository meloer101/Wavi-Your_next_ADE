// The session screen's toolbar (Figma 138A): the worktree's session tabs on the leading side; on the trailing side
// 恢复后发送“继续” and the usage meter (Usage/, Figma 139J), the git split button, the `run` script and …, which opens
// into a column of icons down from itself (MoreBar.swift, Figma 156D): the six right-panel views, the paperclip and
// 移到新窗口.
// Toolbar items, so the system draws the glass and its shadows. A tab turns into a field
// for its name on a double click or 重命名… (Figma 140F); + opens the agent menu (141J), a tab's menu has 在右侧分屏
// and 移到新窗口 (141K), and a tab drags to reorder, into the panes (141L) or out of the window into a new one (142B). A
// tab another pane or window shows has a hairline outline (142A).
import SwiftUI
import WaviKit

/// What the toolbar asks of its window: one object for the window's life (MainWindow keeps it), its closures set as the
/// session screen is built, so a switch hands the toolbar the same inputs and does not rebuild it (ROADMAP P14).
@MainActor
final class ToolbarSource {
  /// What the window lists: every project in the main window, its project in a secondary one.
  var state: () -> ShellState = { ShellState(groups: [], worktrees: [], board: []) }
  /// The menus' commands now: nil while the palette, a sheet or a close confirmation is in front.
  var commands: () -> WindowCommands? = { nil }
  /// 自动领取 #N of a session (Figma 146E) for the header.
  var claimed: (String) -> AutoClaimed? = { _ in nil }
  /// Shows a session in this window.
  var show: (String) -> Void = { _ in }
  /// The + menu's choice: a new tab of that agent, in that 界面, in a session's worktree.
  var startTab: (String, AgentKind, SessionUi?) -> Void = { _, _, _ in }
  /// What the right panel's views work on, and what they may ask of the window (InspectorBar).
  var inspector: () -> InspectorContext? = { nil }
  var inspectorActions = InspectorActions()
  /// How much of a session's items fits beside the right panel's; full while the panel is closed.
  var room: (String) -> ToolbarRoom = { _ in .full }
}

/// The toolbar's content. Its inputs stay the same across switches and its body reads no session: each item reads the
/// shown session (`PaneLayout.current`) itself, so a switch updates only the items whose content changes.
struct SessionToolbar: ToolbarContent {
  let panes: PaneLayout
  /// The right panel's width and simulator.
  let panel: InspectorFrame
  let source: ToolbarSource
  let store: WorkspaceStore
  let status: StatusStore
  let dispatch: DispatchHub

  var body: some ToolbarContent {
    #if DEBUG
      let _ = SwitchCounts.note(.toolbar)
    #endif
    ToolbarItem(placement: .navigation) {
      ShownTabBar(panes: panes, source: source)
        .modifier(SessionRoom(panes: panes, source: source))
    }
    ShownChips(panes: panes, source: source)
    ToolbarSpacer(.flexible)
    ShownAlerts(panes: panes, store: store, status: status)
    ShownMeters(panes: panes, source: source, store: store, status: status, dispatch: dispatch)
    ToolbarItem(placement: .primaryAction) {
      // The git split button (GitButtonView.swift): two controls in one item, so the glass is one capsule with no
      // divider (Menu's own split style draws one).
      ShownGitButton(panes: panes)
        .modifier(SessionRoom(panes: panes, source: source))
    }
    ToolbarSpacer(.fixed, placement: .primaryAction)
    // The worktree's `run` script (PRD F4, Figma 144D / 144E), only when its `.tr/settings.toml` has one.
    ShownRunScript(panes: panes, source: source, store: store)
    ToolbarItem(placement: .primaryAction) {
      MoreButton(panes: panes, source: source)
    }
    ShownInspectorBar(panes: panes, panel: panel, source: source)
  }
}

extension EnvironmentValues {
  /// How many words the session's toolbar items have room for.
  @Entry var toolbarRoom = ToolbarRoom.full
}

/// Gives a session item its `toolbarRoom`.
private struct SessionRoom: ViewModifier {
  let panes: PaneLayout
  let source: ToolbarSource

  func body(content: Content) -> some View {
    content.environment(\.toolbarRoom, source.room(panes.current))
  }
}

extension ToolbarRoom {
  /// What a session's items have room for while its right panel is open: the row over the session column.
  @MainActor
  static func of(
    _ id: String, tabs: [SessionTabState], claimed: Bool, panes: PaneLayout, store: WorkspaceStore,
    status: StatusStore, dispatch: DispatchHub
  ) -> ToolbarRoom {
    let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    let titles = tabs.map { ($0.id, Double(($0.title as NSString).size(withAttributes: [.font: font]).width)) }
    // A tab is its title and 44 (glyph 16, gap 6, sides 10 and 12), 36 without one; + is 32, the strip's sides 4.
    let strip = titles.reduce(36) { $0 + 44 + $1.1 }
    let short = titles.reduce(36) { $0 + ($1.0 == id ? 44 + $1.1 : 36) }
    // About 138 each with its gap (/compact, measured).
    let chips = [
      claimed, UsageModel.shared.armed[id] != nil, UltracodeMarks.shared.on.contains(id), dispatch.isLeader(id),
      store.session(id)?.dispatchedBy != nil, status.facts.todos[id]?.isEmpty == false, CompactButton.shows(id),
      store.worktree(of: id).flatMap { ScriptRuns.shared.info($0.path)?.scripts.run } != nil,
    ].count { $0 }
    // With the sidebar hidden the window's own buttons and the sidebar's toggle are over the column too.
    let window = panes.outer.minX < 1 ? 130 + (status.attention > 0 ? 138 : 0) : 0
    return fitting(
      width: Double(panes.outer.width), tabs: strip, shortTabs: short, chips: Double(chips * 138 + window))
  }
}

/// The shown session's agent: the meter speaks for its vendor; the preview draws its meter for Claude (Figma 139J).
@MainActor
private func shownKind(_ id: String, _ store: WorkspaceStore) -> AgentKind? {
  store.isPreview ? .agent(.claude) : store.session(id)?.kind
}

/// The tabs of the shown session's worktree.
private struct ShownTabBar: View {
  let panes: PaneLayout
  let source: ToolbarSource

  var body: some View {
    SessionTabBar(
      tabs: source.state().worktree(of: panes.current).tabs,
      selection: Binding(get: { [panes] in panes.current }, set: { [panes] in panes.current = $0 })
    ) { [panes, source] kind, ui in
      source.startTab(panes.current, kind, ui)
    }
  }
}

/// After the tabs: 自动领取 #N in its own capsule (Figma 146E). Claude's /loop is drawn on its session's tab
/// (`LoopMark`, Figma 154B / 154C) and a 定时任务's session is marked in the sidebar only (PRD v1.345).
private struct ShownChips: ToolbarContent {
  let panes: PaneLayout
  let source: ToolbarSource

  var body: some ToolbarContent {
    if source.room(panes.current) > .bare, let claimed = source.claimed(panes.current) {
      ToolbarItem(placement: .navigation) { AutoClaimedChip(claimed: claimed) }
    }
  }
}

/// 恢复后发送“继续” while a plan limit stopped the shown session, and the note that its status follows the title only.
private struct ShownAlerts: ToolbarContent {
  let panes: PaneLayout
  let store: WorkspaceStore
  let status: StatusStore

  /// The shown agent is up and its status cannot follow its hooks (SessionHeader.tsx `agentUp && hooks ===
  /// 'unavailable'`): the toolbar says the status follows the title only.
  private func hooksDegraded(_ id: String) -> Bool {
    guard let kind = shownKind(id, store), kind != .shell, status.hooksHealth.degraded(id) else { return false }
    let phase = status.state(id)?.phase
    return phase != nil && phase != .notStarted && phase != .exited
  }

  var body: some ToolbarContent {
    let id = panes.current
    let now = Date().timeIntervalSince1970 * 1000
    // The shown session's live status: a change redraws 恢复后发送“继续” and the note.
    let _ = status.live(id).glyph
    if UsageModel.shared.armed[id] != nil || UsageModel.shared.limitStop(id, now: now) != nil {
      ToolbarItem(placement: .primaryAction) {
        LimitResumeButton(session: id)
      }
    }
    if hooksDegraded(id) {
      ToolbarItem(placement: .primaryAction) {
        Label("状态仅按标题判断", systemImage: "exclamationmark.circle")
          .labelStyle(.titleAndIcon)
          .font(.system(size: 13))
          .padding(.horizontal, 8)
          .help(Text("hooks 不可用，状态只能按终端标题判断"))
      }
      .sharedBackgroundVisibility(.hidden)
    }
  }
}

/// Ultracode's mark, a leader's `leader · 本小时叫醒 N 次` and a child's `由「…」派出`, the todo chip, the meter and
/// /compact (Figma 147N, 148C, 148E, 142C, 142F), each in its own capsule.
private struct ShownMeters: ToolbarContent {
  let panes: PaneLayout
  let source: ToolbarSource
  let store: WorkspaceStore
  let status: StatusStore
  let dispatch: DispatchHub

  var body: some ToolbarContent {
    if source.room(panes.current) > .bare { meters }
  }

  @ToolbarContentBuilder
  private var meters: some ToolbarContent {
    let id = panes.current
    let kind = shownKind(id, store)
    let now = Date().timeIntervalSince1970 * 1000
    // Figma 147N: Ultracode is on in the shown Claude terminal (read off its screen, UltracodeMarks).
    if kind == .agent(.claude), UltracodeMarks.shared.on.contains(id) {
      ToolbarItem(placement: .primaryAction) { UltracodeBadge() }
        .sharedBackgroundVisibility(.hidden)
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    if dispatch.isLeader(id) {
      ToolbarItem(placement: .primaryAction) { LeaderBadge(session: id) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    if store.session(id)?.dispatchedBy != nil {
      ToolbarItem(placement: .primaryAction) { DispatchedByChip(session: id, open: source.show) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    if status.facts.todos[id]?.isEmpty == false {
      ToolbarItem(placement: .primaryAction) { TodoChip(session: id) }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    if UsageMeter.face(session: id, kind: kind, now: now) != nil {
      ToolbarItem(placement: .primaryAction) {
        UsageMeter(session: id, kind: kind)
          .modifier(SessionRoom(panes: panes, source: source))
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
      if CompactButton.shows(id) {
        ToolbarItem(placement: .primaryAction) { CompactButton(session: id) }
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
    }
  }
}

/// The shown session's worktree's git button: a switch within the worktree hands it the same place, so it stays.
private struct ShownGitButton: View {
  let panes: PaneLayout
  @Environment(GitButtons.self) private var buttons

  var body: some View {
    GitSplitButton(place: buttons.place(panes.current))
  }
}

/// The worktree's `run` script (PRD F4, Figma 144D / 144E), only when its `.tr/settings.toml` has one.
private struct ShownRunScript: ToolbarContent {
  let panes: PaneLayout
  let source: ToolbarSource
  let store: WorkspaceStore

  var body: some ToolbarContent {
    let id = panes.current
    if source.room(id) > .bare, let path = store.worktree(of: id)?.path,
      ScriptRuns.shared.info(path)?.scripts.run != nil
    {
      ToolbarItem(placement: .primaryAction) {
        RunScriptButton(session: id) { [panes] in panes.current = $0 }
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
  }
}

/// The open right panel's tabs, actions and × over its block (Figma 174D).
private struct ShownInspectorBar: ToolbarContent {
  let panes: PaneLayout
  let panel: InspectorFrame
  let source: ToolbarSource

  var body: some ToolbarContent {
    let id = panes.current
    if let view = InspectorPanels.shared.view(id), let context = source.inspector() {
      ToolbarSpacer(.fixed, placement: .primaryAction)
      ToolbarItem(placement: .primaryAction) {
        InspectorBar(view: view, context: context, frame: panel, panes: panes) {
          InspectorPanels.shared.set(id, nil)
        }
        .environment(\.inspectorActions, source.inspectorActions)
      }
      .sharedBackgroundVisibility(.hidden)
    }
  }
}

/// … (Figma 156A / 156D, PRD v1.350 / v1.353): tinted while one of the right panel's views is open; a click opens its
/// column (MoreBar.swift) down from the button. The icons are built at the click, for the session shown then: the open view is
/// tinted, and 移到新窗口 is greyed when the window cannot move a session out now (the palette, a sheet or a close
/// confirmation in front, or no room for another window).
private struct MoreButton: View {
  let panes: PaneLayout
  let source: ToolbarSource
  /// Made once the button is on screen, as GitSplitButton's.
  @State private var anchor: MenuAnchor.Box?

  private static let views: [InspectorView] = [.browser, .git, .worktree, .files, .terminal, .simulator]

  var body: some View {
    let anchor = anchor ?? MenuAnchor.Box()
    let open = InspectorPanels.shared.view(panes.current)
    Button {
      MoreBar.show(slots(), from: anchor.view)
      // Its 浏览器 is one click away.
      BrowserPages.shared.warmUp()
    } label: {
      Label("更多", systemImage: "ellipsis")
    }
    .background(MenuAnchor(box: anchor))
    .tint(open.map(Self.views.contains) == true ? .accentColor : .primary)
    .foregroundStyle(.tint)
    .onAppear {
      if self.anchor == nil { self.anchor = anchor }
      #if DEBUG
        MoreBarCheck.button = anchor
      #endif
    }
    #if DEBUG
      .task {
        // `-WaviMoreBar YES`: the column opens 2 s after the button shows, for the screenshot (156D); `-WaviMoreBar 0.9`:
        // after that many seconds, so a snapshot catches it opening.
        guard let raw = UserDefaults.standard.string(forKey: "WaviMoreBar") else { return }
        try? await Task.sleep(for: .seconds(Double(raw) ?? 2))
        MoreBar.show(slots(), from: anchor.view)
      }
    #endif
  }

  private func slots() -> [MoreBarSlot] {
    let id = panes.current
    let shown = InspectorPanels.shared.view(id)
    let moveOut = source.commands()?.moveToNewWindow
    let views = Self.views.map { view in
      MoreBarSlot(title: String(ui: view.title), symbol: view.symbol, tinted: shown == view) {
        let panels = InspectorPanels.shared
        panels.set(id, panels.view(id) == view ? nil : view)
      }
    }
    return views + [
      MoreBarSlot(
        title: String(ui: "添加文件或文件夹"), help: String(ui: "添加文件或文件夹 · 也可以拖进终端，或 ⌘V 粘贴截图"),
        symbol: "paperclip"
      ) {
        if !id.isEmpty { TerminalFileInput.pick(session: id) }
      },
      MoreBarSlot(title: String(ui: "移到新窗口"), symbol: "macwindow.badge.plus", enabled: moveOut != nil) {
        moveOut?()
      },
    ]
  }
}

/// The worktree's open sessions as tabs in one glass capsule, the selected one on the segmented control's fill, then +
/// (Figma 138A Tab Bar). Each tab's glyph is the session's live status. + opens the agent menu (141J); a tab drags
/// along the strip to reorder (a 2 pt line marks where it lands, Tabs.tsx) and off it into the panes (141L).
struct SessionTabBar: View {
  let tabs: [SessionTabState]
  @Binding var selection: String
  /// A new tab in this worktree with that agent, in that 界面 (nil for 终端).
  let start: (AgentKind, SessionUi?) -> Void
  @Environment(SessionTabs.self) private var sessions
  @Environment(WorkspaceStore.self) private var store
  @Environment(PaneLayout.self) private var panes: PaneLayout?
  @Environment(AppWindows.self) private var windows: AppWindows?
  /// Each tab's place in the strip.
  @State private var frames: [String: CGRect] = [:]
  /// A tab being dragged along the strip: where it would land (an index among the tabs).
  @State private var landing: (id: String, index: Int)?
  /// What a tab does, the same object every time: a tab's inputs change only when its own look does, so a switch
  /// redraws the two tabs whose selection changed, not every tab (ROADMAP P14).
  @State private var actions = TabActions()
  /// Where + pops its menu up from.
  @State private var anchor = MenuAnchor.Box()

  static let space = "tabStrip"

  var body: some View {
    let open = sessions.open(tabs)
    // Shown in another pane or window (Tabs.tsx `elsewhere`): outlined (142A).
    let elsewhere = (windows?.shownAnywhere ?? Set(panes?.shown(panes?.active()) ?? [])).subtracting([selection])
    let actions = connect(open)
    HStack(spacing: 0) {
      ForEach(open) { tab in
        SessionTab(
          tab: tab, selected: tab.id == selection, elsewhere: elsewhere.contains(tab.id), alone: open.count < 2,
          panes: panes, canMoveOut: windows?.canOpen == true, actions: actions)
      }
      newTabMenu
    }
    .padding(.horizontal, 2)
    .coordinateSpace(.named(Self.space))
    .overlay(alignment: .topLeading) {
      if let landing, let x = edge(landing.index, open: open) {
        Capsule()
          .fill(.tint)
          .frame(width: 2, height: 20)
          .offset(x: x - 1, y: 6)
          .allowsHitTesting(false)
      }
    }
  }

  /// The tabs' actions as of this update (they act on the strip as it is drawn now).
  private func connect(_ open: [SessionTabState]) -> TabActions {
    actions.select = { selection = $0 }
    actions.close = { ids in
      if let next = sessions.request(ids, selected: selection) { selection = next }
    }
    actions.moveOut = { id in windows?.moveToNewWindow(id) }
    actions.placed = { id, frame in frames[id] = frame }
    actions.dragged = { id, point in dragged(id, at: point, open: open) }
    actions.dropped = { id, point in dropped(id, at: point) }
    return actions
  }

  /// + (PRD F4 入口): NewTabMenu, a GUI | CLI segment over the agents, under the button.
  private var newTabMenu: some View {
    Button {
      openNewTabMenu()
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 13, weight: .medium))
        .frame(width: 32, height: 32)
        .contentShape(.circle)
    }
    .buttonStyle(.stateIcon)
    .background(MenuAnchor(box: anchor))
    .fixedSize()
    .disabled(store.newTabRequest(like: selection) == nil && !store.isPreview)
    .help(Text("新建会话"))
    .accessibilityLabel(Text("新建会话"))
  }

  private func openNewTabMenu() {
    guard let view = anchor.view else { return }
    let session = store.isPreview ? nil : store.session(selection)
    let current = store.isPreview ? AgentKind.agent(.claude) : (session?.kind ?? .shell)
    let currentUi: SessionUi? = current == .shell ? nil : (session?.ui ?? .cli)
    NewTabMenu.popUp(
      in: view, current: current, currentUi: currentUi,
      ui: NewTabMenu.firstUi(current: currentUi, project: store.project(of: selection)?.id), agents: store.agents,
      start: start)
  }

  // MARK: - Dragging (Tabs.tsx, split/drag.ts)

  /// Within 12 pt of the strip a drag reorders; past that it is a session dragged into the panes.
  private func inBand(_ point: CGPoint) -> Bool {
    let height = frames.values.map(\.maxY).max() ?? 32
    return point.y >= -12 && point.y <= height + 12
  }

  private func dragged(_ id: String, at point: CGPoint, open: [SessionTabState]) {
    // Esc ended this drag: the rest of the gesture does nothing.
    if panes?.isCancelled(id) == true {
      landing = nil
      return
    }
    if inBand(point) || panes == nil {
      panes?.endDrag()
      landing = (id, index(at: point.x, open: open))
    } else if let window = NSApp.keyWindow, let pointer = window.pointerInContent {
      landing = nil
      panes?.dragMoved(id, to: pointer)
    }
  }

  private func dropped(_ id: String, at point: CGPoint) {
    let was = landing
    landing = nil
    if panes?.isCancelled(id) == true {
      panes?.dragEnded(id, at: .zero)
    } else if inBand(point) || panes == nil {
      panes?.endDrag()
      if let was { store.moveTab(id, to: was.index) }
    } else if let window = NSApp.keyWindow, let pointer = window.pointerInContent {
      panes?.dragEnded(id, at: pointer)
    } else {
      panes?.endDrag()
    }
  }

  /// The index a tab lands at for a pointer at `x`: before the first tab whose middle is right of it.
  private func index(at x: CGFloat, open: [SessionTabState]) -> Int {
    open.firstIndex { (frames[$0.id]?.midX ?? .infinity) > x } ?? open.count
  }

  /// Where the landing line goes for `index`.
  private func edge(_ index: Int, open: [SessionTabState]) -> CGFloat? {
    if index < open.count { return frames[open[index].id]?.minX }
    return open.last.flatMap { frames[$0.id]?.maxX }
  }
}

/// What the strip's tabs do (SessionTabBar sets the closures each time it is drawn).
@MainActor
private final class TabActions {
  var select: (String) -> Void = { _ in }
  var close: ([String]) -> Void = { _ in }
  var moveOut: (String) -> Void = { _ in }
  /// A tab's place in the strip.
  var placed: (String, CGRect) -> Void = { _, _ in }
  /// A tab dragged to a point in the strip's space, and let go there.
  var dragged: (String, CGPoint) -> Void = { _, _ in }
  var dropped: (String, CGPoint) -> Void = { _, _ in }
}

/// One tab: the live status glyph and the title. Under the pointer the glyph's place shows × (PRD v1.296 turns the
/// tab's agent mark into ×; 138's tab draws no mark, so × takes the glyph's place and the tab keeps its width).
private struct SessionTab: View {
  let tab: SessionTabState
  /// The selected tab is darker than the capsule in both appearances (Figma 138′, PRD v1.333): #141414 on the dark
  /// capsule, #E6E6E6 on the light one. Fixed components: a system fill is lighter than the glass in dark.
  static let selectedFill = NSColor.dynamic(
    light: NSColor(srgbRed: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE6 / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255, alpha: 1))
  let selected: Bool
  /// Shown in another pane or window: a hairline outline (142A).
  let elsewhere: Bool
  /// The only open tab of its worktree: 关闭其他会话 is greyed. An input, not read from the workspace here, which would
  /// run every tab again whenever the workspace's sidebar model changes, a switch included (ROADMAP P14).
  let alone: Bool
  let panes: PaneLayout?
  /// 移到新窗口 is offered: there can be several windows.
  let canMoveOut: Bool
  let actions: TabActions
  @State private var hovering = false
  @Environment(\.toolbarRoom) private var room
  @Environment(StatusStore.self) private var status
  @Environment(SessionTabs.self) private var sessions
  @Environment(WorkspaceStore.self) private var store

  var body: some View {
    #if DEBUG
      let _ = StatusPreview.noteDrawn("tab:\(tab.id)")
    #endif
    Group {
      if sessions.renaming == tab.id {
        TabNameField(title: tab.title) { name, refocus in
          sessions.renaming = nil
          if let name { store.renameSession(tab.id, name) }
          // ↵ / Esc: the keyboard back to the shown session's terminal, not left in the toolbar.
          if refocus && selected {
            let cli = store.isCLI(tab.id)
            DispatchQueue.main.async { focusSessionView(tab.id, cli: cli) }
          }
        }
      } else {
        button
          // Dragged into the panes, the tab steps back while the chip follows the pointer (141L).
          .opacity(panes?.drag?.id == tab.id ? 0.4 : 1)
          .walkFrame("tab:\(tab.id)")
      }
    }
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(SessionTabBar.space))
    } action: { [actions, id = tab.id] in
      actions.placed(id, $0)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 4, coordinateSpace: .named(SessionTabBar.space))
        .onChanged { [actions, id = tab.id] in actions.dragged(id, $0.location) }
        .onEnded { [actions, id = tab.id] in actions.dropped(id, $0.location) }
    )
  }

  private func close(_ ids: [String]) { actions.close(ids) }

  /// Its title is drawn: the selected tab's gives way last.
  private var titled: Bool { room > (selected ? .bare : .glyphs) }

  private var button: some View {
    Button { [actions, id = tab.id] in
      actions.select(id)
    } label: {
      HStack(spacing: 6) {
        StatusGlyph(status: status.live(tab.id).glyph)
          .opacity(hovering ? 0 : 1)
        if titled {
          Text(verbatim: tab.title)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
          LoopMark(session: tab.id)
        }
      }
      .padding(.leading, 10)
      .padding(.trailing, titled ? 12 : 10)
      .frame(height: 32)
      .background {
        if selected {
          Capsule().fill(Color(nsColor: Self.selectedFill))
        } else if elsewhere {
          Capsule().strokeBorder(.separator, lineWidth: 1)
        }
      }
      .contentShape(.capsule)
    }
    .buttonStyle(.stateChip)
    .help(Text(verbatim: tab.title))
    .accessibilityLabel(Text(verbatim: tab.title))
    .overlay(alignment: .leading) {
      if hovering {
        Button {
          close([tab.id])
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 16, height: 16)
            .contentShape(.rect)
        }
        .buttonStyle(.stateIcon)
        .padding(.leading, 10)
        .help(Text("关闭会话"))
        .accessibilityLabel(Text("关闭会话"))
      }
    }
    .onHover { hovering = $0 }
    .simultaneousGesture(
      TapGesture(count: 2).onEnded {
        if !store.isPreview { sessions.renaming = tab.id }
      }
    )
    // 141K (tab-actions.ts `openTabContextMenu`).
    .contextMenu {
      Button("重命名") { sessions.renaming = tab.id }
        .disabled(store.isPreview)
      Button("在右侧分屏") { panes?.splitTabRight(tab.id) }
        .keyboardShortcut("d")
        .disabled(panes == nil)
      Button("移到新窗口") { [actions, id = tab.id] in actions.moveOut(id) }
        .disabled(!canMoveOut || store.isPreview)
      Divider()
      Button("关闭会话") { close([tab.id]) }
        .keyboardShortcut("w")
      Button("关闭其他会话") { [sessions, id = tab.id] in close(sessions.tabs(of: id).filter { $0 != id }) }
        .disabled(alone)
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// A tab as a field for the session's name (Figma 140F): it has the keyboard and the whole name selected as soon as it
/// shows, so typing replaces the name; ↵ or a click elsewhere saves it, Esc keeps the old one (Tabs.tsx). An AppKit
/// field, since `@FocusState` did not bring the keyboard to a field in the toolbar. The toolbar stretches a bezeled
/// field to its glass, which pushed the focus ring past the glass; so the field draws no bezel, the capsule and its
/// hairline are drawn here, 24 pt high and inset from the strip's ends, and the system focus ring follows the capsule
/// inside the glass. `done` gets the typed name (nil for Esc) and whether the keyboard should go back to the session
/// (↵ and Esc; a click elsewhere gave it to what was clicked).
private struct TabNameField: View {
  let title: String
  let done: (_ name: String?, _ refocus: Bool) -> Void

  var body: some View {
    NameField(title: title, done: done)
      .frame(width: max(120, title.reduce(32) { $0 + ($1.isASCII ? 8 : 14) }), height: 24)
      .background(Capsule().fill(Color(nsColor: .textBackgroundColor)))
      .overlay(Capsule().strokeBorder(.separator, lineWidth: 1))
      .padding(.horizontal, 4)
      .frame(height: 32)
  }
}

private struct NameField: NSViewRepresentable {
  let title: String
  let done: (String?, Bool) -> Void

  func makeNSView(context: Context) -> FocusedTextField {
    let field = FocusedTextField(string: title)
    field.cell = CenteredCell(textCell: title)
    field.font = .systemFont(ofSize: 13, weight: .medium)
    field.isEditable = true
    field.isBezeled = false
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .exterior
    field.placeholderString = title
    field.lineBreakMode = .byClipping
    field.cell?.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: FocusedTextField, context: Context) {
    context.coordinator.done = done
  }

  /// The whole capsule, not the text's own height: the focus ring goes round the field's bounds.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusedTextField, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 120, height: proposal.height ?? 24)
  }

  func makeCoordinator() -> Coordinator { Coordinator(done: done) }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var done: (String?, Bool) -> Void
    private var ended = false

    init(done: @escaping (String?, Bool) -> Void) { self.done = done }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)): end(textView.string, refocus: true)
      case #selector(NSResponder.cancelOperation(_:)): end(nil, refocus: true)
      default: return false
      }
      return true
    }

    /// The field lost the keyboard: a click elsewhere, Tab, or the window closing.
    func controlTextDidEndEditing(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      end(field.stringValue, refocus: false)
    }

    private func end(_ name: String?, refocus: Bool) {
      guard !ended else { return }
      ended = true
      done(name, refocus)
    }
  }
}

/// Takes the keyboard, with its text selected, when it first comes into a window (not again when the toolbar moves it,
/// which would select what was typed); its focus ring is a capsule round its bounds.
private final class FocusedTextField: NSTextField {
  private var focusedOnce = false

  override var focusRingMaskBounds: NSRect { bounds }

  override func drawFocusRingMask() {
    let radius = bounds.height / 2
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, !focusedOnce else { return }
    focusedOnce = true
    // A turn later: a menu that chose 重命名 has closed by then and gives the keyboard back first.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window, window.makeFirstResponder(self) else { return }
      self.currentEditor()?.selectAll(nil)
    }
  }
}

/// The text, and the field editor over it, centred in the capsule's height and clear of its round ends.
private final class CenteredCell: NSTextFieldCell {
  override func titleRect(forBounds rect: NSRect) -> NSRect {
    let inset = rect.insetBy(dx: 8, dy: 0)
    let height = min(inset.height, cellSize(forBounds: inset).height)
    return NSRect(x: inset.minX, y: inset.minY + (inset.height - height) / 2, width: inset.width, height: height)
  }

  override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
    super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
  }

  override func edit(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?
  ) {
    super.edit(
      withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
  }

  override func select(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int,
    length selLength: Int
  ) {
    super.select(
      withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart,
      length: selLength)
  }
}
