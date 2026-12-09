// The main window (Figma 138A / 138G / 138H): NavigationSplitView with the floating glass sidebar, the session screen
// or the overview in the detail column, and the right panel floating in the session screen.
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
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(state: ShellState, launch: LaunchPreview) {
    self.state = state
    _selection = State(initialValue: launch.screen == .overview ? .overview : .session(state.tabs.first?.id ?? ""))
    _selectedTab = State(initialValue: state.tabs.first?.id ?? "")
    _inspector = State(initialValue: launch.inspector)
    _lastInspector = State(initialValue: launch.inspector ?? .files)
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
          OverviewBoard(tiles: state.board)
        } else {
          session
        }
      }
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
  }

  /// The project of the session selected in the sidebar.
  private var project: String? {
    state.groups.first { group in group.rows.contains { selection == .session($0.id) } }?.name
  }

  /// The session screen with the right panel floating 8 pt inside the window's trailing and bottom edges (138H).
  private var session: some View {
    HStack(spacing: 0) {
      SessionDetail(inspectorOpen: inspector != nil)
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
      SessionToolbar(tabs: state.tabs, selectedTab: $selectedTab, usage: state.usage, inspector: $inspector)
    }
  }
}

/// Preview state from launch arguments, so screenshots need no clicks (Debug builds only): `-WaviScreen overview`
/// opens the overview, `-WaviInspector git` (any InspectorView raw value) opens the right panel on that view,
/// `-WaviAppearance light|dark` overrides the system appearance. Release builds read none of them (mac/check.sh).
struct LaunchPreview {
  var screen = ShellScreen.session
  var inspector: InspectorView?
  var appearance: NSAppearance.Name?

  static func fromDefaults() -> LaunchPreview {
    #if DEBUG
      let defaults = UserDefaults.standard
      return LaunchPreview(
        screen: defaults.string(forKey: "WaviScreen").flatMap(ShellScreen.init(rawValue:)) ?? .session,
        inspector: defaults.string(forKey: "WaviInspector").flatMap(InspectorView.init(rawValue:)),
        appearance: defaults.string(forKey: "WaviAppearance").flatMap {
          switch $0 {
          case "light": .aqua
          case "dark": .darkAqua
          default: nil
          }
        })
    #else
      // The session screen, no panel, the system appearance: what a user sees.
      return LaunchPreview()
    #endif
  }
}
