// The native Mac app (PRD §6.21): the main window shell (ROADMAP N3 unit 1), filled with preview data until WaviCore's
// models arrive.
import SwiftUI
import WaviCore

@main
struct WaviMacApp: App {
  private let launch = LaunchPreview.fromDefaults()

  init() {
    if let appearance = launch.appearance {
      NSApplication.shared.appearance = NSAppearance(named: appearance)
    }
    #if DEBUG
      WindowSnapshot.scheduleIfRequested()
    #endif
  }

  var body: some Scene {
    Window("Wavi", id: "main") {
      MainWindow(state: .preview, launch: launch)
    }
    .defaultSize(width: 1440, height: 900)
    .windowToolbarStyle(.unified)
  }
}
