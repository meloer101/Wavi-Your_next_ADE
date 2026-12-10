// The interface language of the app's own text (menu, dialogs, notifications): the port of src/main/language.ts.
// 设置 · 外观 · 语言, with 跟随系统 resolved against the system's preferred languages (`WAVI_LANG` stands in for them, as
// the e2e runs pin it). The app tells it each settings change; `onChange` runs after the language changed (the app
// rebuilds its menu there and tells its windows). Electron's IPC (`IPC.appLanguage`, the windows' broadcast) has no
// counterpart: SwiftUI reads `lang`.
import Foundation
import WaviKit

@MainActor
public final class AppLanguage {
  /// The system's preferred languages, most preferred first.
  public typealias SystemLanguages = @Sendable () -> [String]

  public private(set) var lang: Lang
  private let systemLanguages: SystemLanguages
  private let onChange: @MainActor (Lang) -> Void

  /// Sets the language from the stored setting. Make it before anything builds text: the menu, the first window.
  public init(
    settings: AppSettings, systemLanguages: @escaping SystemLanguages = AppLanguage.systemLanguages(),
    onChange: @escaping @MainActor (Lang) -> Void = { _ in }
  ) {
    self.systemLanguages = systemLanguages
    self.onChange = onChange
    lang = Lang.resolve(settings.appearance.language, preferred: systemLanguages())
  }

  /// `WAVI_LANG` when set, else `Locale.preferredLanguages` (`app.getPreferredSystemLanguages()`).
  public nonisolated static func systemLanguages(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> SystemLanguages {
    if let pinned = environment["WAVI_LANG"], !pinned.isEmpty { return { [pinned] } }
    return { Locale.preferredLanguages }
  }

  /// A settings change: the language is resolved again, and `onChange` runs only when it is a different one.
  public func settingsChanged(_ settings: AppSettings) {
    let next = Lang.resolve(settings.appearance.language, preferred: systemLanguages())
    if next == lang { return }
    lang = next
    onChange(next)
  }
}
