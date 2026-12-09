// Interface language (PRD §5 语言), the port of src/shared/i18n.ts's `Lang`. Logic that returns UI text takes the
// language as a parameter; the strings live in Resources/Localizable.xcstrings with the Chinese text as keys.
import Foundation

public enum Lang: Sendable {
  case zh
  case en

  var locale: Locale { Locale(identifier: self == .zh ? "zh-Hans" : "en") }
}

/// The catalog's text for `value` in `lang`; Chinese is the key itself.
func localized(_ value: String.LocalizationValue, _ lang: Lang) -> String {
  String(
    localized: LocalizedStringResource(
      value, locale: lang.locale, bundle: .atURL(Bundle.module.bundleURL)))
}
