// Interface language (PRD §5 语言), the port of src/shared/i18n.ts's `Lang`. Logic that returns UI text takes the
// language as a parameter; the strings live in Resources/Localizable.xcstrings with the Chinese text as keys.
import Foundation

public enum Lang: Sendable {
  case zh
  case en

  var locale: Locale { Locale(identifier: self == .zh ? "zh-Hans" : "en") }
}

/// The catalog's text for `value` in `lang`; Chinese is the key itself. Looked up in the language's own `.lproj`,
/// opened once: a lookup in a locale of its own (`LocalizedStringResource(…, locale:, bundle: .atURL(…))`) reads the
/// whole table again every time, about 0.5 ms, and the git button's state alone made dozens per redraw.
func localized(_ value: String.LocalizationValue, _ lang: Lang) -> String {
  guard let table = lang.table else {
    return String(
      localized: LocalizedStringResource(value, locale: lang.locale, bundle: .atURL(Bundle.module.bundleURL)))
  }
  return String(localized: value, bundle: table, locale: lang.locale)
}

extension Lang {
  /// The compiled catalog of this language (`zh-Hans.lproj`, `en.lproj` in the module's bundle).
  fileprivate var table: Bundle? { self == .zh ? Self.tables.zh : Self.tables.en }

  private static let tables: (zh: Bundle?, en: Bundle?) = {
    func open(_ name: String) -> Bundle? {
      Bundle.module.path(forResource: name, ofType: "lproj").flatMap { Bundle(path: $0) }
    }
    return (open("zh-Hans"), open("en"))
  }()
}

extension Lang {
  /// `resolveLang` (src/shared/i18n.ts): 设置 · 外观 · 语言, with 跟随系统 the first of the system's preferred languages
  /// that is Chinese or English (by the tag's base, `zh-Hant-TW` → zh), else English. Replayed against
  /// Vectors/i18n.json (src/shared/i18n.vectors.test.ts).
  public static func resolve(_ preference: AppSettings.Language, preferred: [String]) -> Lang {
    switch preference {
    case .zh: return .zh
    case .en: return .en
    case .system: break
    }
    for tag in preferred {
      let base = JSText.string(tag.lowercased().utf16.prefix { $0 != 0x2D && $0 != 0x5F })
      if base == "zh" { return .zh }
      if base == "en" { return .en }
    }
    return .en
  }
}
