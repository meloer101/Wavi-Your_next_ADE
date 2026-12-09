// The main window (Figma 138A / 138G): NavigationSplitView with the floating glass sidebar, the session screen or the
// overview in the detail column, and the right panel as the inspector.
import SwiftUI

struct MainWindow: View {
  let state: ShellState
  @State private var selection: SidebarSelection?
  @State private var selectedTab: String
  @State private var inspector: InspectorView?

  init(state: ShellState, launch: LaunchPreview) {
    self.state = state
    _selection = State(initialValue: launch.screen == .overview ? .overview : .session(state.tabs.first?.id ?? ""))
    _selectedTab = State(initialValue: state.tabs.first?.id ?? "")
    _inspector = State(initialValue: launch.inspector)
  }

  private var inspectorOpen: Binding<Bool> {
    Binding(get: { inspector != nil }, set: { if !$0 { inspector = nil } })
  }

  var body: some View {
    NavigationSplitView {
      Sidebar(groups: state.groups, selection: $selection)
    } detail: {
      if selection == .overview {
        OverviewBoard(tiles: state.board)
      } else {
        SessionDetail(inspectorOpen: inspector != nil)
          .toolbar {
            SessionToolbar(tabs: state.tabs, selectedTab: $selectedTab, usage: state.usage, inspector: $inspector)
          }
          .inspector(isPresented: inspectorOpen) {
            InspectorPanel(view: $inspector)
          }
      }
    }
    .toolbar(removing: .title)
    .frame(minWidth: 960, minHeight: 600)
  }
}

/// Preview state from launch arguments, so screenshots need no clicks: `-WaviScreen overview` opens the overview,
/// `-WaviInspector git` (any InspectorView raw value) opens the right panel on that view, `-WaviAppearance light|dark`
/// overrides the system appearance.
struct LaunchPreview {
  var screen = ShellScreen.session
  var inspector: InspectorView?
  var appearance: NSAppearance.Name?

  static func fromDefaults(_ defaults: UserDefaults = .standard) -> LaunchPreview {
    LaunchPreview(
      screen: defaults.string(forKey: "WaviScreen").flatMap(ShellScreen.init(rawValue:)) ?? .session,
      inspector: defaults.string(forKey: "WaviInspector").flatMap(InspectorView.init(rawValue:)),
      appearance: defaults.string(forKey: "WaviAppearance").flatMap {
        switch $0 {
        case "light": .aqua
        case "dark": .darkAqua
        default: nil
        }
      })
  }
}
