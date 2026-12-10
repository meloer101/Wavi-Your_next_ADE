// `<profile>/settings.json` for the settings panes that keep their values there (WaviCore SettingsStore; the Electron
// app's `getSettings` / `updateSettings`): one store for the app, read once, every change a patch written before the
// pane shows it.
import Foundation
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class SettingsFile {
  static let shared = SettingsFile(path: NodePath.join(AppProfile.dir, "settings.json"))

  let store: SettingsStore
  /// What the file holds; the defaults until `load` has read it.
  private(set) var settings = AppSettings.defaults

  init(path: String) {
    store = SettingsStore(path: path)
  }

  func load() async {
    settings = await store.settings()
  }

  /// Applies a patch (sanitized as the file's own values are: `ports.base` clamped and rounded) and shows the result.
  func update(_ patch: OrderedJSON) async {
    settings = await store.update(patch)
  }
}
