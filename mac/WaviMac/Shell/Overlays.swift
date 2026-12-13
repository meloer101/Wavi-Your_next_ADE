// What opens over or beside the main window: the ⌘K palette (Figma 138E), the new-session sheet (138F) and the
// settings window (138N; `settings` is a request the window clears once open), and a clicked notification's session
// (`notice`, cleared the same way). One object in the environment, so the sidebar, the toolbar, the menus and the
// palette open them the same way.
import SwiftUI

@MainActor
@Observable
final class Overlays {
  var palette = false
  var newSession = false {
    didSet { noteSheet() }
  }
  /// The worktree folder the new-session sheet preselects as its workdir when it opens (the right panel's
  /// + 新建会话); the sheet clears it.
  var newSessionWorktree: String?
  /// The project the new-session sheet opens on (a project header's + and 新建会话…): chosen, with the 工作目录 it
  /// remembers; the sheet clears it.
  var newSessionProject: String?
  /// 看板 · GitHub's 交给 agent: the item's task the sheet opens with; the sheet clears it.
  var newSessionHand: HandTask?
  /// The project menu's 新建 leader…: the sheet opens with 作为 leader on; the sheet clears it.
  var newSessionLeader = false
  var settings = false
  /// ⇧⌘T's 定时任务 sheet over the main window.
  var schedules = false {
    didSet { noteSheet() }
  }
  /// The window a sheet opened in (AppWindows' key; nil: the main window): it stays there when another window takes
  /// the keyboard, and only that window's sheet clears the new-session sheet's preselection.
  private(set) var sheetWindow: String?
  /// The window with the keyboard, asked as a sheet opens (AppWindows.keyWindow; set by the app).
  @ObservationIgnored var keyWindow: () -> String? = { nil }
  /// A clicked system notification's tag (a session id, or StatusRules.overviewTag): the main window shows it, comes
  /// to the front and clears this.
  var notice: String?

  /// A sheet over the main window: the menus' window commands are off, as the Electron app's SHORTCUTS are.
  var sheetOpen: Bool { newSession || schedules }

  /// A sheet opening takes the window with the keyboard; the last one closing lets it go.
  private func noteSheet() {
    if !sheetOpen {
      sheetWindow = nil
    } else if sheetWindow == nil {
      sheetWindow = keyWindow()
    }
  }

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
