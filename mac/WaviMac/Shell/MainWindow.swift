// The main window (Figma 138A / 138B / 138G / 138H): NavigationSplitView with the floating glass sidebar, the session
// screen (a transcript, or a terminal for a CLI session) or the overview in the detail column, and the right panel
// floating in the session screen.
import SwiftUI

struct MainWindow: View {
  let state: ShellState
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
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(Terminals.self) private var terminals
  @Environment(\.openWindow) private var openWindow
  @Environment(Overlays.self) private var overlays

  init(state: ShellState, launch: LaunchPreview) {
    self.state = state
    let session = launch.session ?? state.worktrees[0].tabs[0].id
    _selection = State(initialValue: launch.screen == .overview ? .overview : .session(session))
    _selectedTab = State(initialValue: session)
    _inspector = State(initialValue: launch.inspector)
    _lastInspector = State(initialValue: launch.inspector ?? .files)
    let status = StatusStore.preview(state)
    _status = State(initialValue: status)
    _sessionTabs = State(initialValue: SessionTabs(state: state, status: status))
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns) {
      // The width has to sit on the column's own view: set inside Sidebar it was ignored and a fresh window opened
      // with a 148 pt sidebar.
      Sidebar(groups: state.groups, selection: $selection, columns: $columns)
        .navigationSplitViewColumnWidth(min: 220, ideal: 264, max: 360)
    } detail: {
      Group {
        if selection == .overview {
          OverviewBoard(
            tiles: sessionTabs.open(state.board), model: overview, selection: $selection, selectedTab: $selectedTab)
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
          columns: $columns)
      }
    }
    .sheet(isPresented: Bindable(overlays).newSession) {
      NewSessionSheet(state: state, project: state.group(of: selectedTab)?.id)
    }
    .opensSettingsWindow()
    .modifier(SessionKeys(selection: $selection, selectedTab: $selectedTab))
    .environment(status)
    .environment(sessionTabs)
    .environment(\.chatWeight, chatWeight)
    .onAppear {
      sessionTabs.onClose = { [terminals] in terminals.close($0) }
      NotificationClicks.shared.openMain = { [openWindow] in openWindow(id: "main") }
    }
  }

  /// The project of the session shown.
  private var project: String? { state.group(of: selectedTab)?.name }

  /// The session screen with the right panel floating 8 pt inside the window's trailing and bottom edges (138H).
  private var session: some View {
    HStack(spacing: 0) {
      if let row = state.row(selectedTab), row.cli {
        TerminalPane(session: row.id, folder: state.group(of: row.id)?.folder)
      } else {
        SessionDetail(
          sessionID: selectedTab, agent: state.row(selectedTab)?.agent ?? .claude, inspectorOpen: inspector != nil)
      }
      if inspector != nil {
        InspectorPanel(view: $inspector, width: $panelWidth, project: project)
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
