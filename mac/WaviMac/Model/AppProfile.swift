// Where the native app keeps its data (PRD §6.21): its own profile, `~/Library/Application Support/<bundle id>/`
// (workspace.json, settings.json, the pty daemon), never one of the Electron app's (`Wavi`, `Wavi Dev`, `Terminal
// Reborn`). The Electron app's profile is only read, once, by the first-run import (WorkspaceImport). In Debug builds
// `-WaviProfile <dir>` puts the profile elsewhere (checks never touch the real one, and import nothing from it) and
// `-WaviPreview` draws the preview data instead of a workspace.
import Foundation
import WaviCore

enum AppProfile {
  /// The profile directory.
  static let dir: String = {
    #if DEBUG
      if let dir = UserDefaults.standard.string(forKey: "WaviProfile"), dir.hasPrefix("/") { return dir }
    #endif
    let bundle = Bundle.main.bundleIdentifier ?? "app.wavi.mac.dev"
    return (Profile.appData as NSString).appendingPathComponent(bundle)
  }()

  /// The installed Electron app's profile, read by the first-run import only. A Debug profile given by `-WaviProfile`
  /// imports only from `-WaviElectronProfile <dir>`, and otherwise starts empty: a check's throwaway profile never takes
  /// the user's projects (the split check's first run found the author's four projects in its profile and would have
  /// opened sessions in them).
  static var electron: String {
    #if DEBUG
      let defaults = UserDefaults.standard
      if defaults.string(forKey: "WaviProfile") != nil {
        return defaults.string(forKey: "WaviElectronProfile")
          ?? (dir as NSString).appendingPathComponent("no-electron-import")
      }
    #endif
    return (Profile.appData as NSString).appendingPathComponent("Wavi")
  }

  /// `-WaviPreview`: the window shows PreviewData instead of the workspace (a flag without a value, so it is read from
  /// the arguments: the argument domain skips a key without one). Release builds never do.
  static let preview: Bool = {
    #if DEBUG
      ProcessInfo.processInfo.arguments.contains("-WaviPreview")
    #else
      false
    #endif
  }()
}
