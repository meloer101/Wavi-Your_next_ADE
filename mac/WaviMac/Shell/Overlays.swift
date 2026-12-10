// What opens over or beside the main window: the ⌘K palette (Figma 138E), the new-session sheet (138F) and the
// settings window (138N; `settings` is a request the window clears once open), and a clicked notification's session
// (`notice`, cleared the same way). One object in the environment, so the sidebar, the toolbar, the menus and the
// palette open them the same way.
import SwiftUI

@MainActor
@Observable
final class Overlays {
  var palette = false
  var newSession = false
  /// The worktree folder the new-session sheet preselects as its workdir when it opens (the right panel's
  /// + 新建会话); the sheet clears it.
  var newSessionWorktree: String?
  var settings = false
  /// A clicked system notification's tag (a session id, or StatusRules.overviewTag): the main window shows it, comes
  /// to the front and clears this.
  var notice: String?

  init(launch: LaunchPreview = LaunchPreview()) {
    palette = launch.overlay == .palette
    newSession = launch.overlay == .newSession
    settings = launch.overlay == .settings
  }
}

/// The overlays' launch names (`-WaviOverlay palette`), Debug builds only.
enum OverlayName: String {
  case palette
  case newSession
  case settings
}

/// ⌘K, ⌘N and ⌘, in the app's menus (the Electron app's SHORTCUTS: 'command-palette', 'new-session', 'settings').
struct OverlayCommands: Commands {
  let overlays: Overlays

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("新建会话") { overlays.newSession = true }
        .keyboardShortcut("n")
    }
    CommandGroup(replacing: .appSettings) {
      Button("设置…") { overlays.settings = true }
        .keyboardShortcut(",")
    }
    CommandGroup(after: .sidebar) {
      Button("命令面板") { overlays.palette.toggle() }
        .keyboardShortcut("k")
    }
  }
}
