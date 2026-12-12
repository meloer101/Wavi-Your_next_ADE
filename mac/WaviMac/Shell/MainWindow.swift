// The main window (Figma 138A / 138B / 138G / 138H): NavigationSplitView with the floating glass sidebar, the session
// screen (a transcript, or a terminal for a CLI session) or the overview in the detail column, and the right panel
// floating in the session screen. What it shows comes from the WorkspaceStore (PreviewData with `-WaviPreview`). The
// session screen is split into panes (PaneLayout, PRD F20); with no session to show, the welcome page (PRD F18).
import SwiftUI
import WaviKit

struct MainWindow: View {
  let store: WorkspaceStore
  @State private var selection: SidebarSelection?
  @State private var selectedTab: String
  @State private var inspector: InspectorView?
  /// The view ⇧⌘B opens when the panel is closed: the last one shown, files at first (the Electron app's lastRightPanel).
  @State private var lastInspector: InspectorView
  @State private var panelWidth: CGFloat = 320
  @State private var columns = NavigationSplitViewVisibility.all
  @State private var overview = OverviewModel()
  @State private var status: StatusStore
  @State private var sessionTabs: SessionTabs
  /// 设置 · 外观's 字重, handed down to the chat (ChatWeight).
  @AppStorage(ChatWeight.key) private var chatWeight = 400
  /// 设置 · 外观's 对话字号 and 对话宽度, handed down to the chat (ChatSize, ChatColumn).
  @AppStorage(ChatSize.key) private var chatSize = AppSettings.defaults.appearance.chat.fontSize
  @AppStorage(ChatColumn.key) private var chatWidth = AppSettings.defaults.appearance.chat.width
  /// The saved session has been put on screen once the workspace was read.
  @State private var restored = false
  /// The main area's panes (PRD F20).
  @State private var panes = PaneLayout()
  /// ⌘F's find bar (one per window).
  @State private var find = TerminalFind()
  private let launchScreen: ShellScreen
  /// `-WaviSplit 139K`: the preview opens split (Debug builds only).
  private let launchSplit: String?
  private let launch: LaunchPreview
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(Terminals.self) private var terminals
  @Environment(GuiSessions.self) private var guis
  @Environment(\.openWindow) private var openWindow
  @Environment(Overlays.self) private var overlays
  @Environment(GitButtons.self) private var gitButtons
  @Environment(WorktreeServices.self) private var worktreeServices

  init(store: WorkspaceStore, launch: LaunchPreview) {
    self.store = store
    launchScreen = launch.screen
    launchSplit = launch.split
    self.launch = launch
    // `-WaviWelcome`: no session shown, the welcome page (Figma 139L / 139N).
    let session = launch.welcome ? nil : launch.session ?? store.shell.worktrees.first?.tabs.first?.id
    _selection = State(initialValue: launch.screen == .overview ? .overview : session.map { .session($0) })
    _selectedTab = State(initialValue: session ?? "")
    _inspector = State(initialValue: launch.inspector)
    _lastInspector = State(initialValue: launch.inspector ?? .files)
    let status = store.makeStatus()
    _status = State(initialValue: status)
    _sessionTabs = State(
      initialValue: SessionTabs(state: { store.shell }, status: status, onClose: { store.remove($0) }))
  }

  private var state: ShellState { store.shell }

  /// The shown session's agent for the usage meter; the preview draws its meter for Claude (Figma 139J).
  private var meterKind: AgentKind? {
    store.isPreview ? .agent(.claude) : store.session(selectedTab)?.kind
  }

  var body: some View {
    columnsView
      .toolbar(removing: .title)
      .frame(minWidth: 960, minHeight: 600)
      // A session dragged from the sidebar or by a pane's title follows the pointer over the whole window.
      .overlay { SessionDragGhost(layout: panes, store: store) }
      .environment(panes)
      .focusedSceneValue(\.paneLayout, selection == .overview || !listed(selectedTab) ? nil : panes)
      .focusedSceneValue(\.openProject, overlays.sheetOpen || overlays.palette ? nil : { opener.pick() })
      .focusedSceneValue(\.windowCommands, menuCommands)
      .overlay(alignment: .top) {
        if overlays.palette {
          CommandPalette(
            state: state, closed: sessionTabs.closed, selection: $selection, selectedTab: $selectedTab,
            commands: commands, opener: opener, project: paletteProject, context: paletteContext,
            history: paletteHistory)
        }
      }
      .sheet(isPresented: Bindable(overlays).schedules) { SchedulesSheet() }
      .background { zoomKey }
      // The board's 会话浮层: its scrim covers the whole window, sidebar included (PRD F9).
      .overlay {
        if selection == .overview, let id = overview.overlay {
          SessionOverlay(sessionId: id, close: { overview.overlay = nil }) { id in
            overview.overlay = nil
            selectedTab = id
            selection = .session(id)
          }
        }
      }
      // The worktree the right panel's + 新建会话 opened it on is preselected, and cleared when it closes.
      .sheet(
        isPresented: Bindable(overlays).newSession,
        onDismiss: {
          overlays.newSessionWorktree = nil
          overlays.newSessionHand = nil
        }
      ) {
        if store.isPreview {
          NewSessionSheet(state: state, project: state.group(of: selectedTab)?.id)
        } else {
          NewSessionSheet(source: guiSource, project: store.project(of: selectedTab)?.id) { request in
            let hand = overlays.newSessionHand
            guard let id = HandOff.create(request, hand: hand, store: store, terminals: terminals, guis: guis)
            else { return }
            selectedTab = id
            selection = .session(id)
          }
        }
      }
      // Once the workspace is read, the session it was showing comes back (unless the overview was asked for).
      .onChange(of: store.loaded, initial: true) { _, loaded in
        guard loaded, !store.isPreview, !restored else { return }
        restored = true
        sessionTabs.restore(store.savedSidebar) { store.noteSidebar(groupByStatus: $0, collapsed: $1) }
        guard launchScreen != .overview, let id = store.activeSession ?? state.groups.lazy.flatMap(\.rows).first?.id
        else { return }
        panes.restore(store.file.split)
        selectedTab = id
        selection = .session(id)
      }
      .opensSettingsWindow()
      .modifier(SessionKeys(selection: $selection, selectedTab: $selectedTab, panes: panes.split?.sessions ?? []))
      .modifier(BrowserRequests(inspector: $inspector, selectedTab: $selectedTab, selection: $selection))
      .environment(status)
      .environment(sessionTabs)
      .environment(find)
      .environment(\.chatWeight, chatWeight)
      // 设置 · 外观 · 界面语言: every Text in the window looks its string up in it.
      .environment(\.locale, AppLang.locale(AppLang.shared.lang))
      .environment(\.chatSize, chatSize)
      .environment(\.chatWidth, chatWidth)
      .onAppear {
        sessionTabs.endTerminal = { [terminals, guis] id in
          if guis.isGui(id) { guis.close(id) } else { terminals.close(id) }
        }
        // The preview's statuses are drawn data: no process or hook changes them.
        if !store.isPreview {
          terminals.hooks.status = status
          guis.status = status
          status.readScreen = { terminalScreen($0) ?? "" }
          status.needsFastTicks = { [terminals] in terminals.signals.schedule() }
          terminals.signals.isGui = { [guis] in guis.isGui($0) }
          terminals.signals.schedule()
          UsageModel.shared.status = status
          UsageModel.shared.write = { [terminals] id, data in
            if case .ready(let daemon) = terminals.phase { daemon.terminal(id).write(data) }
          }
          UsageModel.shared.start()
        } else {
          UsageModel.shared.showPreview()
          worktreeServices.showPreview(PreviewData.prStatuses)
        }
        NotificationClicks.shared.openMain = { [openWindow] in openWindow(id: "main") }
        let tab = $selectedTab
        panes.active = { tab.wrappedValue.isEmpty ? nil : tab.wrappedValue }
        panes.setActive = { tab.wrappedValue = $0 }
        #if DEBUG
          if let text = launch.find, !selectedTab.isEmpty {
            find.query = text
            find.open(selectedTab)
          }
          if launch.rename { sessionTabs.renaming = selectedTab }
          SplitCheck.layout = panes
          if launchSplit == "139K", let left = state.worktrees.first?.tabs.first?.id {
            // Figma 139K: the shown session, beside it a session above a new pane picking its session.
            let other = state.groups.lazy.flatMap(\.rows).map(\.id).first { $0 != left } ?? left
            panes.restore(
              .split(
                dir: .row,
                children: [
                  .pane(id: left),
                  .split(
                    dir: .column, children: [.pane(id: other), .pane(id: SplitNode.pickerPane)], sizes: [0.5, 0.5]),
                ], sizes: [0.5, 0.5]))
          }
        #endif
      }
      // Sessions closed or archived leave their panes (reconcileSplit).
      .onChange(of: listedIds) {
        let next = panes.reconcile(active: selectedTab, previous: selectedTab, listed: listed)
        if let next, next != selectedTab { selectedTab = next }
      }
      .onChange(of: panes.split) { previous, split in
        if restored { store.noteSplit(split, active: selectedTab) }
        // The split ended: every terminal goes back to the base size (font-zoom.ts `clearTerminalZoom`).
        if previous != nil, split == nil { TerminalZoom.resetAll() }
      }
      .onChange(of: selection) { _, row in
        if row == .overview { find.dismiss() }
      }
  }

  /// The sidebar column and the detail column.
  private var columnsView: some View {
    NavigationSplitView(columnVisibility: $columns) {
      // The width has to sit on the column's own view: set inside Sidebar it was ignored and a fresh window opened
      // with a 148 pt sidebar.
      Sidebar(groups: state.groups, selection: $selection, columns: $columns) { opener.pick() }
        .navigationSplitViewColumnWidth(min: 220, ideal: 264, max: 360)
    } detail: {
      Group {
        if selection == .overview {
          OverviewBoard(tiles: tiles, model: overview, selection: $selection, selectedTab: $selectedTab)
        } else if listed(selectedTab) {
          session
        } else if store.loaded {
          WelcomeView(store: store, opener: opener)
        } else {
          Color.clear
        }
      }
      .background(Color(nsColor: .sessionColumn).ignoresSafeArea())
      // The column's colour runs up under the toolbar, as in 138A / 138B, instead of the toolbar's own band.
      .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
      .toolbar {
        // With the sidebar hidden its toolbar items go with it, so the toggle comes back on the detail's side.
        if columns == .detailOnly {
          ToolbarItem(placement: .navigation) {
            SidebarToggle(columns: $columns)
          }
          .sharedBackgroundVisibility(.hidden)
          // What the hidden sidebar would show: how many sessions need you; pressing it shows the sidebar (F10).
          if status.attention > 0 {
            ToolbarItem(placement: .navigation) {
              Button {
                withAnimation { columns = .all }
              } label: {
                Text("\(status.attention) 个会话需要你")
                  .font(.system(size: 13, weight: .medium))
                  .padding(.horizontal, 6)
              }
              .help(Text("显示侧栏"))
            }
          }
        }
      }
    }
  }

  /// The menus' commands: none while the palette, a sheet or a close confirmation has the keyboard.
  private var menuCommands: WindowCommands? {
    let blocked = overlays.palette || overlays.sheetOpen || !sessionTabs.pendingClose.isEmpty
    return blocked ? nil : commands
  }

  /// ⌘= is the unshifted key under ⌘+: it does the same, without a second menu item (windows.ts).
  private var zoomKey: some View {
    let zoom = menuCommands?.zoom
    return Button {
      zoom?(.bigger)
    } label: {
      EmptyView()
    }
    .keyboardShortcut("=")
    .disabled(zoom == nil)
    .opacity(0)
    .accessibilityHidden(true)
  }

  /// What the menus and ⌘K can do now (WindowCommands).
  private var commands: WindowCommands {
    let onSession = selection != .overview && listed(selectedTab)
    let id = selectedTab
    let terminal = onSession && store.isCLI(id) && store.spawnRequest(id) != nil
    return WindowCommands(
      newTab: onSession && store.newTabRequest(like: id) != nil ? { newTab(like: id) } : nil,
      stepTab: onSession ? { step in sessionTabs.stepTab?(step) } : nil,
      closeSession: onSession ? { sessionTabs.closeShown?() } : nil,
      find: terminal ? { find.open(id) } : nil,
      toggleBoard: { selection = selection == .overview ? (listed(id) ? .session(id) : nil) : .overview },
      nextAttention: nextAttention.map { next in { show(next) } },
      rename: onSession && !store.isPreview ? { sessionTabs.renaming = id } : nil,
      gitNext: onSession ? { runGitStep(id) } : nil,
      toggleSidebar: { withAnimation { columns = columns == .detailOnly ? .all : .detailOnly } },
      toggleInspector: onSession ? { inspector = inspector == nil ? lastInspector : nil } : nil,
      zoom: terminal ? { TerminalZoom.step(id, $0) } : nil,
      schedules: { overlays.schedules = true })
  }

  /// The project ⌘K's new sessions start in: the shown session's, else the first (entries.ts `currentProject`).
  private var paletteProject: Project? {
    store.isPreview ? nil : store.project(of: selectedTab) ?? store.file.projects.first
  }

  /// What ⌘K's actions read of the window. The preview names its drawn project (Figma 140H).
  private var paletteContext: PaletteContext {
    let onSession = selection != .overview && listed(selectedTab)
    return PaletteContext(
      project: store.isPreview ? (state.group(of: selectedTab) ?? state.groups.first)?.name : paletteProject?.name,
      onBoard: selection == .overview, inspectorOpen: inspector != nil,
      git: onSession ? gitButtons.place(selectedTab).flatMap { gitButtons.state($0) } : nil)
  }

  /// ⌘J's session: after the shown one in the queue of sessions that need the user.
  private var nextAttention: String? {
    let sessions = sessionTabs.all.compactMap { id in status.state(id).map { (id: id, state: $0) } }
    return StatusRules.nextAttention(sessions, after: selection == .overview ? nil : selectedTab)
  }

  /// Shows a session in the session screen.
  private func show(_ id: String) {
    selectedTab = id
    selection = .session(id)
  }

  /// The tab strip's + menu: a new tab of `kind` in the worktree of `id`.
  private func startTab(like id: String, kind: AgentKind) {
    guard let request = store.newTabRequest(like: id, kind: kind) else { return }
    guard let created = request.ui == .gui ? guis.create(request) : store.create(request) else { return }
    show(created)
  }

  /// ⌘T: a tab of the same agent beside the session, CLI or GUI as it is.
  private func newTab(like id: String) {
    guard let request = store.newTabRequest(like: id) else { return }
    guard let created = request.ui == .gui ? guis.create(request) : store.create(request) else { return }
    show(created)
  }

  /// ⇧⌘M from the menu: the git button's step, as clicking it does; nothing while one runs or it cannot run.
  private func runGitStep(_ id: String) {
    guard let place = gitButtons.place(id), let state = gitButtons.state(place), gitButtons.running[place.path] == nil,
      state.primary.blocker == nil
    else { return }
    Task { await gitButtons.run(state.primary.id, place) }
  }

  /// What the right panel works on: the shown session's worktree and project.
  private var inspectorContext: InspectorContext {
    if store.isPreview {
      let group = state.group(of: selectedTab)
      // A drawn project has no folder (acme-web): the panel's views still need a root to key their drawn data on.
      let folder = group?.folder ?? group.map { "/Users/preview/code/\($0.name)" }
      return InspectorContext(
        sessionId: selectedTab, projectName: group?.name, projectRoot: folder, worktreePath: folder,
        branch: nil, baseBranch: nil, isMain: true, preview: true)
    }
    let worktree = store.worktree(of: selectedTab)
    let project = store.project(of: selectedTab)
    return InspectorContext(
      sessionId: selectedTab, projectName: project?.name,
      projectRoot: project?.rootPath, worktreePath: worktree?.path, branch: worktree?.branch,
      baseBranch: worktree?.baseBranch, isMain: worktree?.isMain ?? true, preview: false,
      worktrees: project.map { store.worktreeSessions($0.id) } ?? [])
  }

  /// What 新建会话 is opened with: 界面 offered, GUI sessions made by GuiSessions (PRD F23).
  private var guiSource: NewSessionSource {
    var source = store.newSessionSource(worktree: overlays.newSessionWorktree)
    source.guiSessions = true
    // 交给 agent (看板 · GitHub): the item's task fills 任务.
    source.hand = overlays.newSessionHand
    if source.hand != nil { source.firstMessage = true }
    return source
  }

  /// 自动领取 #N in the header: a click opens 看板 · GitHub on the issue's detail.
  private var autoClaimed: AutoClaimed? {
    AutoClaimed.of(session: selectedTab, records: gitButtons.issueRecords(), store: store) { root, number in
      selection = .overview
      overview.page = .github
      let gh = worktreeServices.gh
      Task { await overview.github.openItem(.init(root: root, kind: .issue, number: number), gh: gh) }
    }
  }

  /// ⌘K 历史: the workspace's archived worktrees (the preview's drawn with `-WaviPaletteHistory`).
  private var paletteHistory: [PaletteEntry] {
    #if DEBUG
      if store.isPreview { return PaletteHistoryPreview.requested ? PaletteHistoryPreview.entries() : [] }
    #endif
    return store.file.historyEntries(lang: WorktreeGit.lang)
  }

  /// The right panel's way back to the window: show a session, open the new-session sheet on a worktree.
  private var inspectorActions: InspectorActions {
    InspectorActions(
      select: { id in
        selectedTab = id
        selection = .session(id)
      },
      newSession: { [overlays] _, worktree in
        overlays.newSessionWorktree = worktree
        overlays.newSession = true
      })
  }

  /// The overview's cards; a workspace's carry each session's live status.
  private var tiles: [BoardTileState] {
    let open = sessionTabs.open(state.board)
    return store.isPreview ? open : open.map { $0.live(status.live($0.id)) }
  }

  /// The agent mark of a session.
  private func agent(_ id: String) -> AgentMarkKind {
    store.isPreview ? state.row(id)?.agent ?? .claude : store.session(id).map { AgentMarkKind($0.kind) } ?? .claude
  }

  /// Every session a tab or the sidebar lists, closed ones left out.
  private var listedIds: [String] {
    (state.worktrees.flatMap { $0.tabs.map(\.id) } + state.groups.flatMap { $0.rows.map(\.id) })
      .filter { !sessionTabs.closed.contains($0) }
  }

  /// Whether a session is listed (and so can be shown).
  private func listed(_ id: String) -> Bool {
    !id.isEmpty && !sessionTabs.closed.contains(id)
      && (state.row(id) != nil || state.worktrees.contains { $0.tabs.contains { $0.id == id } })
  }

  /// 打开项目: the project's session shown in this window.
  private var opener: ProjectOpener {
    let tab = $selectedTab
    let row = $selection
    return ProjectOpener(store: store, guis: guis) { id in
      tab.wrappedValue = id
      row.wrappedValue = .session(id)
    }
  }

  /// A session's screen: its terminal (the launch-issue bar under it) or its chat. In a split pane the terminal sits
  /// 4 pt inside the pane with its text 14 / 12 pt inside that (Figma 139K), and only the focused pane's takes the
  /// keyboard.
  @ViewBuilder
  private func sessionContent(_ id: String, inPane: Bool) -> some View {
    if store.isCLI(id) {
      // The launch-issue bar sits under the terminal (SessionErrorBar.tsx), when the session has one.
      VStack(spacing: 0) {
        if find.session == id {
          TerminalFindBar(session: id)
        }
        if let request = store.spawnRequest(id) {
          TerminalPane(
            session: id, request: request,
            inPane: inPane
              ? (EdgeInsets(top: 12, leading: 18, bottom: 16, trailing: 18), id == selectedTab && !panes.picking) : nil)
        } else {
          Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: id) { await store.prepare(id) }
        }
        LaunchIssueBar(session: id)
          .id(id)
        // Dispatch's confirm bar and held messages (139M): 8 under the terminal surface, at its width.
        DispatchBars(session: id, agent: agent(id))
          .id(id)
          .padding(.horizontal, 20)
          .padding(.top, -8)
          .padding(.bottom, 16)
      }
    } else if store.isPreview || store.session(id) != nil {
      SessionDetail(sessionID: id, agent: agent(id), inspectorOpen: inspector != nil)
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// The session screen with the right panel floating 8 pt inside the window's trailing and bottom edges (138H).
  private var session: some View {
    HStack(spacing: 0) {
      SplitArea(layout: panes, active: selectedTab, store: store) { id, inPane in
        sessionContent(id, inPane: inPane)
      }
      if inspector != nil {
        InspectorPanel(view: $inspector, width: $panelWidth, context: inspectorContext)
          .background(GitPanelAnchor())
          .environment(\.inspectorActions, inspectorActions)
          .padding(.top, 4)
          .padding([.trailing, .bottom], 8)
          .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
      }
    }
    .animation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3), value: inspector != nil)
    .onChange(of: inspector) { _, view in
      if let view { lastInspector = view }
    }
    // A sidebar row and a tab are two ways to pick the session shown: each follows the other.
    .onChange(of: selection) { _, row in
      if case .session(let id) = row, id != selectedTab { selectedTab = id }
    }
    .onChange(of: selectedTab) { previous, id in
      // A session shown that no pane has takes the focused pane (or the picker's): reconcileSplit.
      if let next = panes.reconcile(active: id, previous: previous, listed: listed), next != id {
        selectedTab = next
        return
      }
      // The find bar is the shown session's: another session shown closes it (TerminalSearch.tsx unmounts with its
      // terminal).
      if find.session != nil, find.session != id { find.dismiss() }
      // A workspace's row stands for its worktree's tab shown last: it follows the tab.
      store.noteShown(id)
      if restored { store.noteSplit(panes.split, active: id) }
      if state.row(id) != nil, selection != .session(id) { selection = .session(id) }
    }
    .background {
      // ⇧⌘B toggles the right panel, as in the Electron app (SHORTCUTS['toggle-right-panel']); the 显示 menu shows it.
      Button {
        inspector = inspector == nil ? lastInspector : nil
      } label: {
        EmptyView()
      }
      .keyboardShortcut("b", modifiers: [.command, .shift])
      .disabled(menuCommands?.toggleInspector == nil)
      .opacity(0)
      .accessibilityHidden(true)
    }
    .toolbar {
      SessionToolbar(
        worktree: state.worktree(of: selectedTab), selectedTab: $selectedTab, kind: meterKind,
        live: status.live(selectedTab), inspector: $inspector, status: status, commands: menuCommands,
        path: store.worktree(of: selectedTab)?.path, claimed: autoClaimed
      ) { kind in
        startTab(like: selectedTab, kind: kind)
      }
    }
    // The git button's result line under it, and the worktree's git state it follows.
    .modifier(
      GitButtonOverlay(session: selectedTab) { id in
        guard let id else {
          selection = .overview
          return
        }
        selectedTab = id
        selection = .session(id)
      })
  }
}

/// Preview state from launch arguments, so screenshots need no clicks (Debug builds only): `-WaviScreen overview`
/// opens the overview, `-WaviSession tabs` shows that session, `-WaviInspector git` (any InspectorView raw value) opens the right panel on that view,
/// `-WaviAppearance light|dark` overrides the system appearance, `-WaviOverlay palette|newSession|settings` opens one,
/// `-WaviWelcome projects|empty` shows the welcome page, `-WaviSplit 139K` splits the session screen. Release builds read
/// none of them (mac/check.sh).
struct LaunchPreview {
  var screen = ShellScreen.session
  /// `-WaviSession <row id>`: the session shown first.
  var session: String?
  var inspector: InspectorView?
  var appearance: NSAppearance.Name?
  /// `-WaviOverlay palette|newSession|settings`: that overlay open at launch.
  var overlay: OverlayName?
  /// `-WaviWelcome projects|empty`: the welcome page (139L; 139N with no project and no agent, WorkspaceStore).
  var welcome = false
  /// `-WaviSplit 139K`: the session screen split as Figma 139K draws it.
  var split: String?
  /// `-WaviFind <text>`: the find bar open on the shown session with that text (Figma 140G).
  var find: String?
  /// `-WaviRename YES`: the shown session's tab as the field for its name (Figma 140F).
  var rename = false

  static func fromDefaults() -> LaunchPreview {
    #if DEBUG
      let defaults = UserDefaults.standard
      return LaunchPreview(
        screen: defaults.string(forKey: "WaviScreen").flatMap(ShellScreen.init(rawValue:)) ?? .session,
        session: defaults.string(forKey: "WaviSession"),
        inspector: defaults.string(forKey: "WaviInspector").flatMap(InspectorView.init(rawValue:)),
        appearance: defaults.string(forKey: "WaviAppearance").flatMap {
          switch $0 {
          case "light": .aqua
          case "dark": .darkAqua
          default: nil
          }
        },
        overlay: defaults.string(forKey: "WaviOverlay").flatMap(OverlayName.init(rawValue:)),
        welcome: defaults.string(forKey: "WaviWelcome") != nil,
        split: defaults.string(forKey: "WaviSplit"),
        find: defaults.string(forKey: "WaviFind"),
        rename: defaults.bool(forKey: "WaviRename"))
    #else
      // The session screen, no panel, the system appearance: what a user sees.
      return LaunchPreview()
    #endif
  }
}

extension NSColor {
  /// The background of the column right of the sidebar (Figma 138A2 / 138B / 138G2): white, and in dark #1E1E1E, the
  /// system's dark window background, so the sidebar's panel reads apart from it.
  static let sessionColumn = NSColor.dynamic(
    light: .white, dark: NSColor(srgbRed: 30 / 255, green: 30 / 255, blue: 30 / 255, alpha: 1))
}
