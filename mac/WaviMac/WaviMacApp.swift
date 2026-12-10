// The native Mac app (PRD §6.21): the main window shell (ROADMAP N3 unit 1), filled with preview data until WaviCore's
// models arrive; its CLI sessions are live terminals in the pty daemon (unit 2).
import SwiftUI

@main
struct WaviMacApp: App {
  private let launch: LaunchPreview
  @State private var terminals = Terminals()
  @State private var chats: ChatStore
  @State private var overlays: Overlays

  init() {
    let launch = LaunchPreview.fromDefaults()
    self.launch = launch
    let chats = ChatStore()
    _chats = State(initialValue: chats)
    let overlays = Overlays(launch: launch)
    _overlays = State(initialValue: overlays)
    NSApplication.shared.appearance = AppTheme.atLaunch(override: launch.appearance)
    Task.detached(priority: .background) { PastedImages.sweep() }
    #if DEBUG
      WindowSnapshot.scheduleIfRequested()
      KeyCheck.scheduleIfRequested(chats, session: launch.session ?? "cookie")
      SettingsCheck.scheduleIfRequested(overlays, launch: launch)
    #endif
  }

  var body: some Scene {
    Window("Wavi", id: "main") {
      MainWindow(state: .preview, launch: launch)
        .environment(terminals)
        .environment(chats)
        .environment(overlays)
        .task { await terminals.connect() }
    }
    .defaultSize(width: 1440, height: 900)
    .windowToolbarStyle(.unified)
    .commands { OverlayCommands(overlays: overlays) }
    SettingsScene()
  }
}
