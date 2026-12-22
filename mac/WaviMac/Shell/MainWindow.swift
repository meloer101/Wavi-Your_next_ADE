// The main window (Figma 138A / 138B / 138G / 138H): NavigationSplitView with the floating glass sidebar, the session
// screen (a transcript, or a terminal for a CLI session) or the overview in the detail column, and the right panel's
// block in the session screen. What it shows comes from the WorkspaceStore (PreviewData with `-WaviPreview`). The
// session screen is split into panes (PaneLayout, PRD F20); with no session to show, the welcome page (PRD F18).
// A secondary window (PRD F20 · 多窗口, `key` other than the main window's) is the same layout over its own panes: the
// sidebar lists only its project and folds on its own, its overview shows that project's sessions, it has its own
// right panel (ROADMAP N6 G2), and with no session shown it says so. Sheets and ⌘K open in the window with the
// keyboard (AppWindows.keyWindow).
import SwiftUI
import WaviKit

struct MainWindow: View {
  let store: WorkspaceStore
  let windows: AppWindows
  /// Which window this is: AppWindows.main, or a secondary window's key.
  let key: String
  /// This window's panes, the session with the keyboard (its shown session) and the sidebar's selection. A switch
  /// changes only these, and `body` reads none of them: the views built in `Isolated` and ShownFollowers read them, so
  /// a switch runs those, not the window and everything in it (ROADMAP P14).
  private let panes: PaneLayout
  /// The right panel's width and simulator, for its block and its toolbar items.
  @State private var panelFrame = InspectorFrame()
  @State private var columns = NavigationSplitViewVisibility.all
  @State private var overview = OverviewModel()
  @State private var status: StatusStore
  @State private var sessionTabs: SessionTabs
  /// 设置 · 外观's 字重, handed down to the chat (ChatWeight).
  @AppStorage(ChatWeight.key) private var chatWeight = 400
  /// 设置 · 外观's 对话字号 and 对话宽度, handed down to the chat (ChatSize, ChatColumn).
  @AppStorage(ChatSize.key) private var chatSize = ChatSize.standard
  /// 设置 · 外观's 对话 行高, handed down to the messages (ChatLineHeight).
  @AppStorage(ChatLineHeight.key) private var chatLineHeight = ChatLineHeight.standard
  @AppStorage(ChatColumn.key) private var chatWidth = AppSettings.defaults.appearance.chat.width
  /// 设置 · 外观's 对话 英文字体 / 中文字体, handed down to the messages (ChatTypeface).
  @AppStorage(ChatTypeface.latinKey) private var chatLatinFont = ChatTypeface.defaultLatin
  @AppStorage(ChatTypeface.cjkKey) private var chatCJKFont = ChatTypeface.defaultCJK
  /// The saved session has been put on screen once the workspace was read.
  @State private var restored = false
  /// ⌘F's find bar (one per window).
  @State private var find = TerminalFind()
  /// What the toolbar reads of the window (ToolbarSource).
  @State private var toolbar = ToolbarSource()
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
  @Environment(DispatchHub.self) private var dispatch

  init(store: WorkspaceStore, windows: AppWindows, key: String = AppWindows.main, launch: LaunchPreview) {
    self.store = store
    self.windows = windows
    self.key = key
    let panes = windows.layout(key) ?? PaneLayout()
    self.panes = panes
    launchScreen = launch.screen
    launchSplit = launch.split
    self.launch = launch
    let main = key == AppWindows.main
    #if DEBUG
      SwitchCounts.note(.windowInit)
    #endif
    // The first row once per window: read here on every init, the shown session would be followed by the scene that
    // makes this view, which would then make the whole window again on every switch.
    if !panes.selectionStarted {
      panes.selectionStarted = true
      let session = main ? panes.active() ?? Self.firstSession(store, launch) : panes.active()
      panes.selection = main && launch.screen == .overview ? .overview : session.map { .session($0) }
      if main, let view = launch.inspector { InspectorPanels.shared.launch(view, on: session) }
    }
    _columns = State(initialValue: windows.record(key)?.sidebarCollapsed == true ? .detailOnly : .all)
    let status = store.makeStatus()
    _status = State(initialValue: status)
    _sessionTabs = State(
      initialValue: SessionTabs(
        state: { [windows] in main ? store.shell : store.shell.only(project: windows.record(key)?.projectId) },
        status: status, grouping: windows.grouping, shownRow: { store.shownRow($0) },
        expanded: { store.sidebar.expandedGroups }, onClose: { DispatchHub.close($0, store: store) }))
  }

  /// The session the preview shows first; none with `-WaviWelcome` (the welcome page, Figma 139L / 139N).
  private static func firstSession(_ store: WorkspaceStore, _ launch: LaunchPreview) -> String? {
    launch.welcome ? nil : launch.session ?? store.shell.worktrees.first?.tabs.first?.id
  }

  private var isMain: Bool { key == AppWindows.main }

  /// This window has the keyboard: its sheets and ⌘K show here.
  private var isKey: Bool { windows.keyWindow == key }

  /// The sidebar's selection, kept in the window's panes.
  private var selection: SidebarSelection? {
    get { panes.selection }
    nonmutating set { panes.selection = newValue }
  }

  private var rowBinding: Binding<SidebarSelection?> {
    Binding(get: { [panes] in panes.selection }, set: { [panes] in panes.selection = $0 })
  }

  /// The session with the keyboard ("" for none), kept in the window's panes.
  private var selectedTab: String {
    get { panes.current }
    nonmutating set { panes.current = newValue }
  }

  /// The right panel's view: the shown session's own (InspectorPanels), so each window's is its own.
  private var inspector: InspectorView? {
    get { InspectorPanels.shared.view(selectedTab) }
    nonmutating set { InspectorPanels.shared.set(selectedTab, newValue) }
  }

  private var tabBinding: Binding<String> {
    Binding(get: { [panes] in panes.current }, set: { [panes] in panes.current = $0 })
  }

  /// What the window lists: every project in the main window, its project in a secondary one.
  private var state: ShellState { isMain ? store.shell : store.shell.only(project: windows.record(key)?.projectId) }

  /// The same without the shown tabs, what the sidebar's list is built from: a session switch does not change it.
  private var sidebarState: ShellState {
    isMain ? store.sidebar : store.sidebar.only(project: windows.record(key)?.projectId)
  }

  /// How AppWindows opens the secondary windows and brings the main one forward (SwiftUI's openWindow).
  private func connectWindows() {
    windows.present = { [openWindow] key in openWindow(id: SecondaryScene.id, value: key) }
    windows.presentMain = { [openWindow] in
      openWindow(id: "main")
      NSApp.activate()
    }
  }

  /// A sheet's flag, shown only in the window the sheet opened in.
  private func inSheetWindow(_ flag: ReferenceWritableKeyPath<Overlays, Bool>) -> Binding<Bool> {
    Binding(
      get: { [overlays, key] in overlays[keyPath: flag] && (overlays.sheetWindow ?? AppWindows.main) == key },
      set: { [overlays] in overlays[keyPath: flag] = $0 })
  }

  /// The window's columns with its overlays and sheets (`body` adds what it does when things change).
  private var overlaid: some View {
    columnsView
      .toolbar(removing: .title)
      .navigationTitle(isMain ? "Wavi" : windows.title(key))
      .frame(minWidth: isMain ? 960 : AppWindows.minSize.width, minHeight: isMain ? 600 : AppWindows.minSize.height)
      // The window's place among the windows: its key, the keyboard, its frame (WindowTracker).
      .background(WindowTracker(key: key, windows: windows, panes: panes))
      // Its sheets sit in its middle (PRD v1.329).
      .background(CentredSheets())
      // A session dragged from the sidebar or by a pane's title follows the pointer over the whole window.
      .overlay { SessionDragGhost(layout: panes, store: store) }
      .environment(panes)
      .environment(\.windowKey, key)
      .focusedSceneValue(\.openProject, overlays.sheetOpen || overlays.palette ? nil : { opener.pick() })
      .overlay(alignment: .top) {
        if overlays.palette && isKey {
          Isolated {
            CommandPalette(
              state: state, closed: sessionTabs.closed, selection: rowBinding, selectedTab: tabBinding,
              commands: commands, opener: opener, project: paletteProject, context: paletteContext,
              history: paletteHistory)
          }
        }
      }
      .background { followers }
      // The board's 会话浮层: its scrim covers the whole window, sidebar included (PRD F9).
      .overlay {
        Isolated {
          if selection == .overview, overview.layout != nil {
            SessionOverlay(model: overview, board: tiles.map(\.id)) { id in
              overview.overlay = nil
              show(id)
            }
          }
        }
      }
      // The worktree the right panel's + 新建会话 opened it on is preselected, and cleared when it closes.
      .sheet(
        isPresented: inSheetWindow(\.newSession),
        onDismiss: {
          overlays.newSessionWorktree = nil
          overlays.newSessionProject = nil
          overlays.newSessionHand = nil
          overlays.newSessionLeader = false
        }
      ) {
        if store.isPreview {
          NewSessionSheet(state: state, project: overlays.newSessionProject ?? state.group(of: selectedTab)?.id)
        } else {
          NewSessionSheet(source: guiSource, project: sheetProject) { request in
            let hand = overlays.newSessionHand
            let made =
              request.leader
              ? DispatchHub.createLeader(request, store: store)
              : HandOff.create(request, hand: hand, store: store, terminals: terminals, guis: guis)
            guard let id = made else { return }
            show(id)
          }
        }
      }
      .sheet(isPresented: inSheetWindow(\.schedules)) { SchedulesSheet() }
  }

  var body: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.window)
    #endif
    overlaid
      // Once the workspace is read, the session it was showing comes back (unless the overview was asked for).
      // The main window brings back every window's panes and opens the secondary windows.
      .onChange(of: store.loaded, initial: true) { _, loaded in
        guard isMain, loaded, !store.isPreview, !restored else { return }
        restored = true
        sessionTabs.restore(store.savedSidebar) { store.noteSidebar(groupByStatus: $0, collapsed: $1) }
        // The windows come back once per launch, not again when the main window is closed and opened; they are
        // opened as they come back, so `present` is set first (this can run before `onAppear`).
        let launching = !windows.restored
        connectWindows()
        windows.restore(store.file)
        // A main window emptied by moving its last pane to another window stays empty.
        let first = launching && store.file.windows.isEmpty ? state.groups.lazy.flatMap(\.rows).first?.id : nil
        guard let id = panes.active() ?? first else { return }
        selectedTab = id
        if launchScreen != .overview { selection = .session(id) }
      }
      .only(isMain) { $0.opensSettingsWindow() }
      .modifier(SessionKeys(layout: panes, windowKey: key))
      // A link or another view asked for the right panel: the window showing the session answers, else the one with
      // the keyboard.
      .modifier(BrowserRequests(open: openPanel, answers: { [windows, key] in windows.panelWindow(for: $0) == key }))
      .modifier(InspectorRequests(open: openPanel, answers: { [windows, key] in windows.panelWindow(for: $0) == key }))
      .environment(status)
      .environment(sessionTabs)
      .environment(find)
      .environment(\.chatWeight, chatWeight)
      // 设置 · 外观 · 界面语言: every Text in the window looks its string up in it.
      .environment(\.locale, AppLang.locale(AppLang.shared.lang))
      .environment(\.chatSize, chatSize)
      .environment(\.chatLineHeight, chatLineHeight)
      .environment(\.chatWidth, chatWidth)
      .environment(\.chatLatinFont, chatLatinFont)
      .environment(\.chatCJKFont, chatCJKFont)
      .onAppear {
        sessionTabs.endTerminal = { [terminals, guis, dispatch] id in
          if guis.isGui(id) { guis.close(id) } else { terminals.close(id) }
          // What Wavi kept about it (a leader's `wavi tell`, a 定时任务 waiting for 开始, its report queue) goes too.
          dispatch.forget([id])
        }
        sessionTabs.confirms = { [dispatch] in dispatch.confirms }
        // A session shown: the workspace notes it and the sidebar highlights its row, in the switch's own update.
        panes.shown = { [store, isMain, weak panes] id in
          guard !id.isEmpty, let panes else { return }
          store.noteShown(id, main: isMain)
          if store.shell.row(id) != nil, panes.selection != .overview, panes.selection != .session(id) {
            panes.selection = .session(id)
          }
        }
        guard isMain else { return }
        connectWindows()
        if store.isPreview, panes.current.isEmpty, let first = Self.firstSession(store, launch) {
          panes.current = first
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
          UsageModel.shared.io = { [terminals] id in terminals.sendIO(id) }
          UsageModel.shared.screen = { [terminals] id in terminals.sendScreen(id, scrollback: 0) }
          UsageModel.shared.start()
        } else {
          UsageModel.shared.showPreview()
          worktreeServices.showPreview(PreviewData.prStatuses)
        }
        NotificationClicks.shared.openMain = { [openWindow] in openWindow(id: "main") }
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
            panes.load(
              PaneView(
                split: .split(
                  dir: .row,
                  children: [
                    .pane(id: left),
                    .split(
                      dir: .column, children: [.pane(id: other), .pane(id: SplitNode.pickerPane)], sizes: [0.5, 0.5]),
                  ], sizes: [0.5, 0.5]),
                activeSessionId: panes.active()))
          }
        #endif
      }
      .onChange(of: panes.split) { previous, split in
        // The split ended: every terminal goes back to the base size (font-zoom.ts `clearTerminalZoom`).
        if previous != nil, split == nil, windows.keys.allSatisfy({ windows.layout($0)?.split == nil }) {
          TerminalZoom.resetAll()
        }
      }
      .onChange(of: columns) { _, now in
        if !isMain { windows.setSidebarCollapsed(key, now == .detailOnly) }
      }
  }

  /// What the window does when its shown session, its sidebar row or the sessions listed change, and the menus' and
  /// keys' commands, which read them.
  private var followers: some View {
    ShownFollowers(
      panes: panes, commands: { menuCommands },
      paneCommands: { selection == .overview || !listed(selectedTab) ? nil : panes },
      listed: { listedIds },
      listedChanged: {
        // Sessions closed or archived leave their panes (reconcileSplit), in every window (the main window keeps the
        // secondary ones in step, drawn or not).
        let next = panes.reconcile(active: selectedTab, previous: selectedTab, listed: listed)
        if let next, next != selectedTab { selectedTab = next }
        if isMain { windows.reconcile() }
      },
      rowChanged: { row in
        if row == .overview { find.dismiss() }
      },
      tabChanged: { previous, id in
        // Picked here but shown in another window: that window comes forward with it, this one stays as it was
        // (workspace.ts `setActiveSession`).
        if !id.isEmpty, windows.reveal(id, from: key) {
          selectedTab = previous
          selection = previous.isEmpty ? nil : .session(previous)
          return
        }
        // A session shown that no pane has takes the focused pane (or the picker's): reconcileSplit.
        if let next = panes.reconcile(active: id, previous: previous, listed: listed), next != id {
          selectedTab = next
          return
        }
        // The find bar is the shown session's: another session shown closes it (TerminalSearch.tsx unmounts with its
        // terminal).
        if find.session != nil, find.session != id { find.dismiss() }
        // A workspace's row stands for its worktree's tab shown last: it follows the tab (`panes.shown`, set in the
        // switch's own update).
      },
      tabShown: { id in
        // `-WaviInspector`: the launch's view follows the shown session until a view is chosen (InspectorPanels.launch).
        if isMain, !id.isEmpty, let view = launch.inspector { InspectorPanels.shared.launch(view, on: id) }
        // A session shown opens the groups above it, so its row is not folded away (workspace.ts `expandGroups`).
        guard !id.isEmpty, !sessionTabs.groupByStatus else { return }
        let sessions = store.file.sessions.map { GroupSession(id: $0.id, status: .idle, dispatchedBy: $0.dispatchedBy) }
        store.expandGroups(SessionGroups.ancestors(sessions, id))
      })
  }

  /// A request for the right panel (InspectorPanels', BrowserPages'): its session first, then the view on it.
  private func openPanel(_ session: String?, _ view: InspectorView?) {
    if let session, session != selectedTab { show(session) }
    inspector = view
  }

  /// The sidebar column and the detail column, each built in its own view (`Isolated`): what they read of the
  /// workspace and the shown session runs them again, not the window.
  private var columnsView: some View {
    NavigationSplitView(columnVisibility: $columns) {
      // The width has to sit on the column's own view: set inside Sidebar it was ignored and a fresh window opened
      // with a 148 pt sidebar.
      Isolated {
        Sidebar(
          groups: sidebarState.groups, columns: $columns, openProject: { opener.pick() },
          pinned: sidebarState.pinned)
      }
      .navigationSplitViewColumnWidth(min: 220, ideal: 264, max: 360)
    } detail: {
      Isolated { detail }
        // A node or a report in a chat shows that session (Figma 148G / 148H). Set here, where it is made once: on each
        // session's view it would be a new closure every switch, a change that runs through every chat the session
        // screen keeps off screen (SplitArea).
        .environment(\.openSession) { target in show(target) }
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
    // The terminals keep their size while hiding or showing the sidebar (⌃⌘S, the toolbar buttons) changes the detail
    // column's width, and take the final one at its end (TerminalWidthAnimation).
    .transaction(value: columns) { TerminalWidthAnimation.beginSplit(&$0) }
  }

  /// The detail column: the overview, the session screen, or what shows with no session.
  @ViewBuilder
  private var detail: some View {
    #if DEBUG
      let _ = SwitchCounts.note(.detail)
    #endif
    if selection == .overview {
      OverviewBoard(tiles: tiles, model: overview, selection: rowBinding, selectedTab: tabBinding)
    } else if listed(selectedTab) {
      session
    } else if !isMain {
      SecondaryEmpty(project: windows.record(key)?.projectId == nil ? nil : windows.title(key))
    } else if store.loaded {
      WelcomeView(store: store, opener: opener)
    } else {
      Color.clear
    }
  }

  /// The menus' commands: none while the palette, a sheet or a close confirmation has the keyboard.
  private var menuCommands: WindowCommands? {
    let blocked = overlays.palette || overlays.sheetOpen || !sessionTabs.pendingClose.isEmpty
    return blocked ? nil : commands
  }

  /// What the menus and ⌘K can do now (WindowCommands).
  private var commands: WindowCommands {
    let onSession = selection != .overview && listed(selectedTab)
    let id = selectedTab
    let pinTarget: String? = {
      guard !store.isPreview, case .session(let row)? = selection else { return nil }
      return store.worktree(of: row)?.id
    }()
    let terminal = onSession && store.isCLI(id) && store.spawnRequest(id) != nil
    let board: () -> Void = {
      selection = selection == .overview ? (listed(id) ? .session(id) : nil) : .overview
    }
    let panel: () -> Void = {
      inspector = inspector == nil ? InspectorPanels.shared.last : nil
    }
    return WindowCommands(
      newTab: onSession && store.newTabRequest(like: id) != nil ? { newTab(like: id) } : nil,
      stepTab: onSession ? { step in sessionTabs.stepTab?(step) } : nil,
      closeSession: onSession ? { sessionTabs.closeShown?() } : nil,
      find: terminal ? { find.open(id) } : nil,
      toggleBoard: board,
      // Read when pressed: the statuses are not observed, so a target taken when the menus were built is stale (or
      // missing, the item off) by the time ⌘J is pressed (menu-commands.ts `jumpToNextAttention` reads it then too).
      nextAttention: {
        if let next = nextAttention { show(next) }
      },
      rename: onSession && !store.isPreview ? { sessionTabs.renaming = id } : nil,
      gitNext: onSession ? { runGitStep(id) } : nil,
      toggleSidebar: { withAnimation { columns = columns == .detailOnly ? .all : .detailOnly } },
      toggleInspector: onSession ? panel : nil,
      zoom: terminal ? { TerminalZoom.step(id, $0) } : nil,
      schedules: { overlays.schedules = true },
      moveToNewWindow: onSession && !store.isPreview && windows.canOpen ? { windows.moveToNewWindow(id) } : nil,
      openProjectInWindow: store.isPreview ? nil : { windows.pickProjectForNewWindow() },
      pinSelected: pinTarget.map { worktree in
        {
          if store.isPinned(worktree) { store.unpinWorktree(worktree) } else { store.pinWorktree(worktree) }
        }
      }, pinnedSelected: pinTarget.map { store.isPinned($0) } ?? false)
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

  /// The tab strip's + menu: a new tab of `kind` in the worktree of `id`, in the 界面 its segment chose.
  private func startTab(like id: String, kind: AgentKind, ui: SessionUi?) {
    guard let request = store.newTabRequest(like: id, kind: kind, ui: ui) else { return }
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
        sessionId: selectedTab, projectRoot: folder, worktreePath: folder,
        branch: nil, baseBranch: nil, isMain: true, preview: true)
    }
    let worktree = store.worktree(of: selectedTab)
    let project = store.project(of: selectedTab)
    return InspectorContext(
      sessionId: selectedTab, projectRoot: project?.rootPath, worktreePath: worktree?.path, branch: worktree?.branch,
      baseBranch: worktree?.baseBranch, isMain: worktree?.isMain ?? true, preview: false,
      worktrees: project.map { store.worktreeSessions($0.id) } ?? [])
  }

  /// The project 新建会话 opens on: the project header's, else the shown session's.
  private var sheetProject: String? { overlays.newSessionProject ?? store.project(of: selectedTab)?.id }

  /// What 新建会话 is opened with: 界面 offered, GUI sessions made by GuiSessions (PRD F23).
  private var guiSource: NewSessionSource {
    var source = store.newSessionSource(worktree: overlays.newSessionWorktree)
    source.guiSessions = true
    // 作为 leader (PRD F21 v1.198), on when the project menu's 新建 leader… opened the sheet.
    source.leader = dispatch.leaderOffer(store, on: overlays.newSessionLeader)
    // 交给 agent (看板 · GitHub): the item's task fills 任务.
    source.hand = overlays.newSessionHand
    return source
  }

  /// 自动领取 #N of a session, for the header: a click opens 看板 · GitHub on the issue's detail.
  private func autoClaimed(_ id: String) -> AutoClaimed? {
    AutoClaimed.of(session: id, records: gitButtons.issueRecords(), store: store) { root, number in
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
      select: { id in show(id) },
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

  /// Every session a tab or the sidebar lists (of every project, whichever window this is), closed ones left out. A
  /// set: a tab shown in its worktree's row changes the rows' order, not which sessions are listed.
  private var listedIds: Set<String> {
    let all = store.shell
    return Set(all.worktrees.flatMap { $0.tabs.map(\.id) } + all.groups.flatMap { $0.rows.map(\.id) })
      .subtracting(sessionTabs.closed)
  }

  /// Whether a session is listed (and so can be shown).
  private func listed(_ id: String) -> Bool {
    let all = store.shell
    return !id.isEmpty && !sessionTabs.closed.contains(id)
      && (all.row(id) != nil || all.worktrees.contains { $0.tabs.contains { $0.id == id } })
  }

  /// 打开项目: the project's session shown in this window.
  private var opener: ProjectOpener {
    ProjectOpener(store: store, guis: guis) { [panes] id in
      panes.current = id
      panes.selection = .session(id)
    }
  }

  /// A session's screen: its terminal (the launch-issue bar under it) or its chat. In a split pane the terminal sits
  /// 4 pt inside the pane with its text 8 pt inside that (Figma 139K, PRD v1.387), and only the focused pane's takes the
  /// keyboard.
  @ViewBuilder
  private func sessionContent(_ id: String, inPane: Bool, shown: Bool) -> some View {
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
              ? (EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12), id == selectedTab && !panes.picking) : nil)
        } else if terminals.isHeld(id), let attach = store.attachRequest(id) {
          // Held across the relaunch: its screen comes back at once; the launch is prepared behind it.
          TerminalPane(
            session: id, request: attach, prepared: false,
            inPane: inPane
              ? (EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12), id == selectedTab && !panes.picking) : nil
          )
          // Its preparation gave up: the attach that waited for it ends, and the launch issue shows as before.
          .task(id: id) { if await store.prepare(id) { terminals.launchGaveUp(id) } }
        } else {
          Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: id) { await store.prepare(id) }
        }
        LaunchIssueBar(session: id)
          .id(id)
        // The setup script failed or was not run (Figma 144C).
        SetupStrip(session: id)
        // Claude's agent team under the lead's terminal (Figma 142E).
        TeamStrip(session: id)
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
        // Dispatch's confirm bar and held messages (139M): 8 under the terminal surface, at its width.
        DispatchBars(session: id, agent: agent(id))
          .id(id)
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
      }
    } else if store.isPreview || store.session(id) != nil {
      // Kept off screen (SplitArea), a chat is laid out for its own right panel, as it will be when shown again.
      SessionDetail(
        sessionID: id, agent: agent(id),
        inspectorOpen: shown ? inspector != nil : InspectorPanels.shared.view(id) != nil, shown: shown)
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// The toolbar's way into the window, its closures as of this update: the same object every time, so the toolbar's
  /// inputs do not change with the shown session (ToolbarSource).
  private var toolbarSource: ToolbarSource {
    toolbar.state = { state }
    toolbar.commands = { menuCommands }
    toolbar.claimed = { id in autoClaimed(id) }
    toolbar.show = { id in show(id) }
    toolbar.startTab = { id, kind, ui in startTab(like: id, kind: kind, ui: ui) }
    toolbar.inspector = { inspectorContext }
    toolbar.inspectorActions = inspectorActions
    toolbar.room = { id in
      guard InspectorPanels.shared.view(id) != nil else { return .full }
      return ToolbarRoom.of(
        id, tabs: sessionTabs.open(state.worktree(of: id).tabs), claimed: autoClaimed(id) != nil, panes: panes,
        store: store, status: status, dispatch: dispatch)
    }
    return toolbar
  }

  /// The session screen with the right panel's block 8 pt inside the window's trailing and bottom edges (174D).
  private var session: some View {
    HStack(spacing: 0) {
      SplitArea(
        layout: panes, active: selectedTab, store: store,
        keeps: { id in listed(id) && !store.isCLI(id) && !windows.shownAnywhere.contains(id) }
      ) { id, inPane, shown in
        sessionContent(id, inPane: inPane, shown: shown)
      }
      if inspector != nil {
        InspectorPanel(view: inspector, frame: panelFrame, context: inspectorContext, panes: panes)
          .background(GitPanelAnchor())
          .environment(\.inspectorActions, inspectorActions)
          .padding(.top, 4)
          .padding([.trailing, .bottom], InspectorFrame.margin)
          .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
      }
    }
    // The terminals keep their size while this animation changes the column's width, and take the final one at its
    // end (TerminalWidthAnimation).
    .transaction(value: inspector != nil) { TerminalWidthAnimation.begin(&$0) }
    .animation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3), value: inspector != nil)
    .toolbar {
      SessionToolbar(
        panes: panes, panel: panelFrame, source: toolbarSource, store: store, status: status, dispatch: dispatch)
    }
    // The git button's result line under it, and the worktree's git state it follows.
    .modifier(
      GitButtonOverlay(session: selectedTab) { id in
        guard let id else {
          selection = .overview
          return
        }
        show(id)
      })
  }
}

/// A view whose content is built in its own body, so what the content reads (the shown session, the workspace) is
/// observed by this view and runs it again, not the view that holds it (ROADMAP P14).
struct Isolated<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View { content() }
}

/// What follows the window's shown session (PaneLayout.current), its sidebar row (PaneLayout.selection) and the
/// sessions listed, read in this view so that a switch runs it, not MainWindow's `body` (ROADMAP P14): the menus' and
/// the panes' commands, ⌘= and ⇧⌘B (hidden buttons; the 显示 menu shows ⇧⌘B, as SHORTCUTS['toggle-right-panel'] in
/// the Electron app), and the window's answers to a switch.
private struct ShownFollowers: View {
  let panes: PaneLayout
  /// The menus' commands now; nil while the palette, a sheet or a close confirmation has the keyboard.
  let commands: () -> WindowCommands?
  /// The panes the split's menu items act on: none on the overview or with no session shown.
  let paneCommands: () -> PaneLayout?
  let listed: () -> Set<String>
  let listedChanged: () -> Void
  let rowChanged: (SidebarSelection?) -> Void
  /// The previous and the new shown session.
  let tabChanged: (String, String) -> Void
  /// The shown session, also as the window appears.
  let tabShown: (String) -> Void

  var body: some View {
    let commands = commands()
    #if DEBUG
      let _ = SwitchCounts.note(.followers)
      let _ = SwitchCounts.publish(commands, for: panes)
    #endif
    ZStack {
      // ⌘= is the unshifted key under ⌘+: it does the same, without a second menu item (windows.ts).
      Button {
        commands?.zoom?(.bigger)
      } label: {
        EmptyView()
      }
      .keyboardShortcut("=")
      .disabled(commands?.zoom == nil)
      Button {
        commands?.toggleInspector?()
      } label: {
        EmptyView()
      }
      .keyboardShortcut("b", modifiers: [.command, .shift])
      .disabled(commands?.toggleInspector == nil)
    }
    .opacity(0)
    .accessibilityHidden(true)
    .focusedSceneValue(\.paneLayout, paneCommands())
    .focusedSceneValue(\.windowCommands, commands)
    .onChange(of: listed()) { listedChanged() }
    .onChange(of: panes.selection) { _, row in rowChanged(row) }
    .onChange(of: panes.current) { previous, id in tabChanged(previous, id) }
    .onChange(of: panes.current, initial: true) { _, id in tabShown(id) }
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

/// A secondary window with no session shown (SecondaryShell.tsx's title; its hint left out, PRD F20 · 多窗口).
private struct SecondaryEmpty: View {
  /// The window's project; nil for a window of every project.
  let project: String?

  var body: some View {
    Text(project.map { String(ui: "\($0) 没有在这里显示的会话") } ?? String(ui: "这个窗口没有在显示的会话"))
      .font(.system(size: 13, weight: .semibold))
      .multilineTextAlignment(.center)
      .padding(.horizontal, 24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

extension View {
  /// The modifier only where `on` holds (fixed for a view's life, so its identity does not change).
  @ViewBuilder
  func only(_ on: Bool, _ apply: (Self) -> some View) -> some View {
    if on { apply(self) } else { self }
  }
}

extension NSColor {
  /// The background of the column right of the sidebar (Figma 138A2 / 138B / 138G2): white, and in dark #181818
  /// (PRD v1.361: one step darker than the system's #1E1E1E window background, which read grey), still lighter than
  /// the sidebar's panel so the two read apart. The terminal's background follows it.
  static let sessionColumn = NSColor.dynamic(
    light: .white, dark: NSColor(srgbRed: 24 / 255, green: 24 / 255, blue: 24 / 255, alpha: 1))
}
