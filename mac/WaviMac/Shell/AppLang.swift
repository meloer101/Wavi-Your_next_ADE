// 设置 · 外观 · 界面语言 for the whole app (src/main/language.ts, through WaviCore's AppLanguage): 中文 or English
// whatever the system's languages, or 跟随系统. Every text the app writes reads it: `String(ui:)` for the catalog's
// strings, the windows' `\.locale` for SwiftUI's `Text`, `AppLang.lang` for the logic that takes a `Lang`. A change
// applies at once: the views that read it redraw, the menus are rebuilt. The language is also written to the app's
// `AppleLanguages`, so what AppKit draws itself (the app menu's Hide and Quit, the Edit menu's system items, the
// standard panels) follows from the next launch; the value found there first (a language picked for the app in System
// Settings) is kept aside and put back on 跟随系统.
import Foundation
import Observation
import Synchronization
import WaviCore
import WaviKit

@MainActor
@Observable
final class AppLang {
  static let shared = AppLang()

  /// The language now; a view whose text reads it (through `String(ui:)` or `lang`) redraws when it changes.
  private(set) var lang: Lang

  /// The language for code off the main thread: the last one set on it.
  nonisolated(unsafe) private(set) static var current: Lang = .zh

  /// The locale the catalog's text is looked up in.
  nonisolated static var locale: Locale { locale(current) }

  /// The current language, read from anywhere.
  nonisolated static var lang: Lang { current }

  nonisolated static func locale(_ lang: Lang) -> Locale { Locale(identifier: lang == .zh ? "zh-Hans" : "en") }

  static let key = "appearance.language"
  /// Set while `AppleLanguages` holds a value Wavi wrote.
  private static let wroteKey = "appearance.language.wroteAppleLanguages"
  /// The app's own `AppleLanguages` before Wavi wrote one, put back on 跟随系统.
  private static let previousKey = "appearance.language.previousAppleLanguages"
  /// The setting as last read: any other default changing leaves the language alone.
  @ObservationIgnored private var stored: String?

  @ObservationIgnored private var language: AppLanguage?
  @ObservationIgnored private var observer: NSObjectProtocol?

  private init() {
    let preference = Self.preference()
    Self.writeAppleLanguages(preference)
    stored = UserDefaults.standard.string(forKey: Self.key)
    let language = AppLanguage(settings: Self.settings(preference))
    lang = language.lang
    Self.current = language.lang
    self.language = language
  }

  /// Sets the language from the stored setting and starts following it. Call it first, before anything builds text.
  static func start() {
    let lang = shared
    guard lang.observer == nil else { return }
    lang.observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: nil
    ) { _ in
      // At once when the main thread changed the value (the menus and views that update after it read the new one).
      onMain { shared.settingsChanged() }
    }
  }

  private func settingsChanged() {
    // Writing AppleLanguages posts the change again, at once.
    guard let language, !Self.writing else { return }
    let raw = UserDefaults.standard.string(forKey: Self.key)
    guard raw != stored else { return }
    stored = raw
    let preference = Self.preference()
    // Even when the language stays (中文 → 跟随系统 on a Chinese system): AppleLanguages follows the setting.
    Self.writeAppleLanguages(preference)
    language.settingsChanged(Self.settings(preference))
    guard language.lang != lang else { return }
    Self.current = language.lang
    lang = language.lang
  }

  private static func preference() -> AppSettings.Language {
    UserDefaults.standard.string(forKey: key).flatMap(AppSettings.Language.init(rawValue:)) ?? .system
  }

  private static func settings(_ preference: AppSettings.Language) -> AppSettings {
    var settings = AppSettings.defaults
    settings.appearance.language = preference
    return settings
  }

  /// The app's `AppleLanguages` (its own defaults domain, as System Settings writes a per-app language).
  private static func writeAppleLanguages(_ preference: AppSettings.Language) {
    let defaults = UserDefaults.standard
    writing = true
    defer { writing = false }
    switch preference {
    case .zh, .en:
      let tag = preference == .zh ? "zh-Hans" : "en"
      let own = defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String]
      guard own != [tag] else { return }
      if !defaults.bool(forKey: wroteKey), let own { defaults.set(own, forKey: previousKey) }
      defaults.set(true, forKey: wroteKey)
      defaults.set([tag], forKey: "AppleLanguages")
    case .system:
      guard defaults.bool(forKey: wroteKey) else { return }
      defaults.removeObject(forKey: wroteKey)
      if let previous = defaults.stringArray(forKey: previousKey) {
        defaults.set(previous, forKey: "AppleLanguages")
        defaults.removeObject(forKey: previousKey)
      } else {
        defaults.removeObject(forKey: "AppleLanguages")
      }
    }
  }

  private static var writing = false
  private static var domain: String { Bundle.main.bundleIdentifier ?? "app.wavi.mac.dev" }
}

extension String {
  /// The app catalog's text for `resource` in 设置 · 外观's language (`AppLang`), whatever the system's. Inside a view's
  /// body it also makes the view redraw when the language changes.
  init(ui resource: LocalizedStringResource) {
    var resource = resource
    resource.locale = AppLang.locale
    if Thread.isMainThread { MainActor.assumeIsolated { _ = AppLang.shared.lang } }
    self = UIText.resolve(resource)
  }

  /// A catalog entry with its own key (`worktree.operation.merge`) and Chinese default.
  init(ui key: StaticString, defaultValue: String.LocalizationValue) {
    self.init(ui: LocalizedStringResource(key, defaultValue: defaultValue))
  }
}

/// The catalog's texts already looked up. Foundation reads the whole table again for every lookup in a locale of its
/// own (`LocalizedStringResource.locale`, which `String(ui:)` always sets), about 0.5 ms each; the menus, the toolbar and
/// the sidebar made hundreds per window update, most of a session switch's main-thread time. The same resource (key,
/// arguments, table, bundle, locale) always gives the same text.
enum UIText {
  private static let texts = Mutex<[String: String]>([:])
  /// Arguments vary (counts, names, times): the cache starts again past this many entries.
  private static let limit = 4096

  static func resolve(_ resource: LocalizedStringResource) -> String {
    let key = [
      resource.locale.identifier, resource.table ?? "", resource.key, String(describing: resource.bundle),
      String(describing: resource.defaultValue),
    ].joined(separator: "\u{1}")
    if let text = texts.withLock({ $0[key] }) { return text }
    let text = String(localized: resource)
    texts.withLock { texts in
      if texts.count >= limit { texts.removeAll(keepingCapacity: true) }
      texts[key] = text
    }
    return text
  }
}

/// Runs `work` on the main actor: now when on the main thread, else as soon as it is free.
nonisolated func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
  if Thread.isMainThread {
    MainActor.assumeIsolated(work)
  } else {
    DispatchQueue.main.async(execute: work)
  }
}
