// Updates (PRD §6.21): Sparkle's standard controller checks Info.plist's SUFeedURL once a day and shows Sparkle's own
// window when there is a newer version; 检查更新… under 关于 in the app menu checks now (Sparkle's documented SwiftUI
// setup). A build without a feed or a key (Debug, a local Release build before the author's key) starts no updater and
// shows no item. mac/release.sh makes and signs what the feed lists.
import Sparkle
import SwiftUI
import WaviKit

@MainActor
@Observable
final class Updater {
  /// nil in a build that cannot update.
  static let shared = Updater()

  /// Sparkle's own answer: false while a check or an update is under way.
  private(set) var canCheck = false
  private let controller: SPUStandardUpdaterController
  @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

  private init?() {
    let info = Bundle.main.infoDictionary ?? [:]
    guard let feed = info["SUFeedURL"] as? String, !feed.isEmpty,
      let key = info["SUPublicEDKey"] as? String, !key.isEmpty
    else { return nil }
    controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) {
      [weak self] updater, _ in
      MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
    }
  }

  func check() { controller.checkForUpdates(nil) }
}

/// 检查更新… under 关于 in the app menu.
struct UpdateCommands: Commands {
  /// 设置 · 外观 · 界面语言: the menu is built again in the new language when it changes (AppLang).
  @AppStorage(AppLang.key) private var language = AppSettings.Language.system.rawValue

  var body: some Commands {
    let _ = language
    CommandGroup(after: .appInfo) {
      if let updater = Updater.shared {
        CheckForUpdatesButton(updater: updater)
      }
    }
  }
}

/// A view, so the item follows `canCheck` as it changes.
private struct CheckForUpdatesButton: View {
  let updater: Updater

  var body: some View {
    Button(String(ui: "检查更新…")) { updater.check() }
      .disabled(!updater.canCheck)
  }
}
