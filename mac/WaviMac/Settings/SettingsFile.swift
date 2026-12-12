// `<profile>/settings.json` for the settings panes that keep their values there (WaviCore SettingsStore; the Electron
// app's `getSettings` / `updateSettings`): one store for the app, read once, every change a patch written before the
// pane shows it.
import Foundation
import Observation
import WaviCore
import WaviKit
import os

@MainActor
@Observable
final class SettingsFile {
  static let shared = SettingsFile(path: NodePath.join(AppProfile.dir, "settings.json"))

  let store: SettingsStore
  /// What the file holds; the defaults until `load` has read it.
  private(set) var settings = AppSettings.defaults
  /// 设置 · 自动化 · 派活 as the file holds it, for readers off the main actor (DispatchService asks `toolsOn` from
  /// its own tasks).
  nonisolated static let dispatch = OSAllocatedUnfairLock(initialState: AppSettings.defaults.dispatch)

  init(path: String) {
    store = SettingsStore(path: path)
  }

  func load() async {
    show(await store.settings())
  }

  /// Applies a patch (sanitized as the file's own values are: `ports.base` clamped and rounded) and shows the result.
  func update(_ patch: OrderedJSON) async {
    show(await store.update(patch))
  }

  private func show(_ next: AppSettings) {
    settings = next
    Self.dispatch.withLock { $0 = next.dispatch }
  }
}
