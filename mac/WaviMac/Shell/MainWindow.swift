// The main window (Figma 138A / 138B / 138G / 138H): NavigationSplitView with the floating glass sidebar, the session
// screen (a transcript, or a terminal for a CLI session) or the overview in the detail column, and the right panel
// floating in the session screen. What it shows comes from the WorkspaceStore (PreviewData with `-WaviPreview`).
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
  /// The saved session has been put on screen once the workspace was read.
  @State private var restored = false
  private let launchScreen: ShellScreen
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(Terminals.self) private var terminals
  @Environment(GuiSessions.self) private var guis
  @Environment(\.openWindow) private var openWindow
  @Environment(Overlays.self) private var overlays

  init(store: WorkspaceStore, launch: LaunchPreview) {
    self.store = store
    launchScreen = launch.screen
    let session = launch.session ?? store.shell.worktrees.first?.tabs.first?.id
    let first: SidebarSelection = session.map { .session($0) } ?? .overview
    _selection = State(initialValue: launch.screen == .overview ? .overview : first)
    _selectedTab = State(initialValue: session ?? "")
    _inspector = State(initialValue: launch.inspector)
    _lastInspector = State(initialValue: launch.inspector ?? .files)
    let status = store.makeStatus()
    _status = State(initialValue: status)
    _sessionTabs = State(
      initialValue: SessionTabs(state: { store.shell }, status: status, onClose: { store.remove($0) }))
  }

  private var state: ShellState { store.shell }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns) {
      // The width has to sit on the column's own view: set inside Sidebar it was ignored and a fresh window opened
      // with a 148 pt sidebar.
      Sidebar(groups: state.groups, selection: $selection, columns: $columns)
        .navigationSplitViewColumnWidth(min: 220, ideal: 264, max: 360)
    } detail: {
      Group {
        if selection == .overview {
          OverviewBoard(tiles: tiles, model: overview, selection: $selection, selectedTab: $selectedTab)
        } else {
          session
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
        }
      }
    }
    .toolbar(removing: .title)
    .frame(minWidth: 960, minHeight: 600)
    .overlay(alignment: .top) {
      if overlays.palette {
        CommandPalette(
          state: state, closed: sessionTabs.closed, selection: $selection, selectedTab: $selectedTab,
          inspector: $inspector,
          columns: $columns, history: paletteHistory)
      }
    }
    // The worktree the right panel's + 新建会话 opened it on is preselected, and cleared when it closes.
    .sheet(isPresented: Bindable(overlays).newSession, onDismiss: { overlays.newSessionWorktree = nil }) {
      if store.isPreview {
        NewSessionSheet(state: state, project: state.group(of: selectedTab)?.id)
      } else {
        NewSessionSheet(source: guiSource, project: store.project(of: selectedTab)?.id) { request in
          guard let id = request.ui == .gui ? guis.create(request) : store.create(request) else { return }
          selectedTab = id
          selection = .session(id)
        }
      }
    }
    // Once the workspace is read, the session it was showing comes back (unless the overview was asked for).
    .onChange(of: store.loaded, initial: true) { _, loaded in
      guard loaded, !store.isPreview, !restored else { return }
      restored = true
      guard launchScreen != .overview, let id = store.activeSession ?? state.groups.lazy.flatMap(\.rows).first?.id
      else { return }
      selectedTab = id
      selection = .session(id)
    }
    .opensSettingsWindow()
    .modifier(SessionKeys(selection: $selection, selectedTab: $selectedTab))
    .environment(status)
    .environment(sessionTabs)
    .environment(\.chatWeight, chatWeight)
    .onAppear {
      sessionTabs.endTerminal = { [terminals, guis] id in
        if guis.isGui(id) { guis.close(id) } else { terminals.close(id) }
      }
      // The preview's statuses are drawn data: no process or hook changes them.
      if !store.isPreview {
        terminals.hooks.status = status
        guis.status = status
      }
      NotificationClicks.shared.openMain = { [openWindow] in openWindow(id: "main") }
    }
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
    return source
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

  /// The agent mark of the session shown.
  private var agent: AgentMarkKind {
    store.isPreview
      ? state.row(selectedTab)?.agent ?? .claude : store.session(selectedTab).map { AgentMarkKind($0.kind) } ?? .claude
  }

  /// The session screen with the right panel floating 8 pt inside the window's trailing and bottom edges (138H).
  private var session: some View {
    HStack(spacing: 0) {
      if store.isCLI(selectedTab) {
        // The launch-issue bar sits under the terminal (SessionErrorBar.tsx), when the session has one.
        VStack(spacing: 0) {
          if let request = store.spawnRequest(selectedTab) {
            TerminalPane(session: selectedTab, request: request)
          } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
              .task(id: selectedTab) { await store.prepare(selectedTab) }
          }
          LaunchIssueBar(session: selectedTab)
            .id(selectedTab)
          // Dispatch's confirm bar and held messages (139M): 8 under the terminal surface, at its width.
          DispatchBars(session: selectedTab, agent: agent)
            .id(selectedTab)
            .padding(.horizontal, 20)
            .padding(.top, -8)
            .padding(.bottom, 16)
        }
      } else if store.isPreview || store.session(selectedTab) != nil {
        SessionDetail(sessionID: selectedTab, agent: agent, inspectorOpen: inspector != nil)
      } else {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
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
    .onChange(of: selectedTab) { _, id in
      // A workspace's row stands for its worktree's tab shown last: it follows the tab.
      store.noteShown(id)
      if state.row(id) != nil, selection != .session(id) { selection = .session(id) }
    }
    .background {
      // ⇧⌘B toggles the right panel, as in the Electron app (SHORTCUTS['toggle-right-panel']).
      Button {
        inspector = inspector == nil ? lastInspector : nil
      } label: {
        EmptyView()
      }
      .keyboardShortcut("b", modifiers: [.command, .shift])
      .opacity(0)
      .accessibilityHidden(true)
    }
    .toolbar {
      SessionToolbar(
        worktree: state.worktree(of: selectedTab), selectedTab: $selectedTab, usage: state.usage, inspector: $inspector)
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
/// `-WaviAppearance light|dark` overrides the system appearance, `-WaviOverlay palette|newSession|settings` opens one. Release builds read none of them (mac/check.sh).
struct LaunchPreview {
  var screen = ShellScreen.session
  /// `-WaviSession <row id>`: the session shown first.
  var session: String?
  var inspector: InspectorView?
  var appearance: NSAppearance.Name?
  /// `-WaviOverlay palette|newSession|settings`: that overlay open at launch.
  var overlay: OverlayName?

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
        overlay: defaults.string(forKey: "WaviOverlay").flatMap(OverlayName.init(rawValue:)))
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
