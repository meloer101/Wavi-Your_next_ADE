// Replays Vectors/i18n.json (src/shared/i18n.vectors.test.ts): 设置 · 外观 · 语言 against the system's languages.
import Testing

@testable import WaviKit

@Test func resolveLangMatchesTheTS() {
  for item in OrderedVectors.load("i18n").array ?? [] {
    let o = item.object
    let preference = o?["preference"]?.string.flatMap(AppSettings.Language.init(rawValue:)) ?? .system
    let preferred = (o?["preferred"]?.array ?? []).compactMap(\.string)
    let out: Lang = o?["out"]?.string == "zh" ? .zh : .en
    #expect(Lang.resolve(preference, preferred: preferred) == out, "\(preference) \(preferred)")
  }
}
