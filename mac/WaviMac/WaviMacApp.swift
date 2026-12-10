// The native Mac app (PRD §6.21): the main window shell (ROADMAP N3 unit 1), filled with preview data until WaviCore's
// models arrive; its CLI sessions are live terminals in the pty daemon (unit 2).
import SwiftUI

@main
struct WaviMacApp: App {
  private let launch: LaunchPreview
  @State private var terminals = Terminals()
  @State private var chats: ChatStore
  @State private var overlays: Overlays
  @State private var prompts: PromptStore

  init() {
    let launch = LaunchPreview.fromDefaults()
    self.launch = launch
    let chats = ChatStore()
    _chats = State(initialValue: chats)
    let prompts = PromptStore.preview(chats)
    _prompts = State(initialValue: prompts)
    let overlays = Overlays(launch: launch)
    _overlays = State(initialValue: overlays)
    NSApplication.shared.appearance = AppTheme.atLaunch(override: launch.appearance)
    NotificationClicks.install(overlays)
    Task.detached(priority: .background) { PastedImages.sweep() }
    #if DEBUG
      WindowSnapshot.scheduleIfRequested()
      KeyCheck.scheduleIfRequested(chats, session: launch.session ?? "cookie")
      PromptCheck.scheduleIfRequested(prompts, chats, session: launch.session ?? "cookie")
      PaletteCheck.scheduleIfRequested(chats, overlays)
      NewSessionCheck.scheduleIfRequested()
      OverviewCheck.scheduleIfRequested(chats)
      SettingsCheck.scheduleIfRequested(overlays, launch: launch)
      StatusCheck.scheduleIfRequested()
    #endif
  }

  var body: some Scene {
    Window("Wavi", id: "main") {
      MainWindow(state: ShellState.preview.prompted(), launch: launch)
        .environment(terminals)
        .environment(chats)
        .environment(overlays)
        .environment(prompts)
        .task { await terminals.connect() }
    }
    .defaultSize(width: 1440, height: 900)
    .windowToolbarStyle(.unified)
    .commands { OverlayCommands(overlays: overlays) }
    SettingsScene()
  }
}
