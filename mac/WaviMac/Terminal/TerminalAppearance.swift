// 设置 · 外观 · 终端 as the terminals draw it (src/renderer/terminal/appearance.ts, xterm-surface.ts `setAppearance`):
// the English family with the Chinese one cascaded after it and PingFang SC last (CJK takes two cells, and a glyph the
// Chinese family lacks never falls back to a Japanese face), the size ⌘+ / ⌘- step from, the line height, ligatures,
// and screen reader mode. Read from UserDefaults `appearance.*`, which AppearancePane writes; `current` follows every
// change, and `onChange` runs when what the terminals draw changed, so each terminal on screen redraws at once.
import AppKit
import WaviKit

struct TerminalAppearance: Equatable {
  var latinFont: String
  var cjkFont: String
  var fontSize: Int
  var lineHeight: Double
  var ligatures: Bool
  var screenReader: Bool

  /// The stored rows, each kept within the settings' limits (AppSettings.normalize), the defaults where unset.
  static func stored(_ defaults: UserDefaults = .standard) -> TerminalAppearance {
    let fallback = AppSettings.defaults.appearance
    func number(_ key: String, _ value: Double, _ range: ClosedRange<Double>) -> Double {
      guard let stored = (defaults.object(forKey: key) as? NSNumber)?.doubleValue else { return value }
      return min(max(stored, range.lowerBound), range.upperBound)
    }
    func family(_ key: String, _ value: String) -> String {
      let stored = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespaces) ?? ""
      return stored.isEmpty ? value : stored
    }
    return TerminalAppearance(
      latinFont: family("appearance.latinFont", fallback.latinFont),
      cjkFont: family("appearance.cjkFont", fallback.cjkFont),
      fontSize: Int(number("appearance.fontSize", fallback.fontSize, AppSettings.fontSizeRange).rounded()),
      lineHeight: number("appearance.lineHeight", fallback.lineHeight, AppSettings.lineHeightRange),
      ligatures: defaults.object(forKey: "appearance.ligatures") as? Bool ?? fallback.ligatures,
      screenReader: defaults.object(forKey: "appearance.screenReader") as? Bool ?? fallback.screenReader)
  }

  /// The terminal font at `size` points.
  @MainActor func font(size: Int) -> NSFont {
    let key = "\(latinFont)\u{0}\(cjkFont)\u{0}\(size)\u{0}\(ligatures)"
    if let font = Self.fonts[key] { return font }
    let points = CGFloat(size)
    let base = Self.family(latinFont, size: points) ?? NSFont.monospacedSystemFont(ofSize: points, weight: .regular)
    var attributes: [NSFontDescriptor.AttributeName: Any] = [
      .cascadeList: [cjkFont, Self.defaultCjk].reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        .map { NSFontDescriptor(fontAttributes: [.family: $0]) }
    ]
    // 连字 off: neither the common ligatures nor the contextual alternates programming fonts draw theirs with.
    if !ligatures {
      attributes[.featureSettings] = [
        [NSFontDescriptor.FeatureKey.typeIdentifier: kLigaturesType, .selectorIdentifier: kCommonLigaturesOffSelector],
        [.typeIdentifier: kContextualAlternatesType, .selectorIdentifier: kContextualAlternatesOffSelector],
      ]
    }
    let font = NSFont(descriptor: base.fontDescriptor.addingAttributes(attributes), size: points) ?? base
    Self.fonts[key] = font
    return font
  }

  private static let defaultCjk = "PingFang SC"

  /// JetBrains Mono as the Electron app ships it (`@fontsource-variable/jetbrains-mono`'s latin files, every weight and
  /// italics; `Fonts/`, OFL): registered for this process at launch, so the default English font is the same whether or
  /// not the user installed it. Characters outside the latin set fall back as they do in the Electron app.
  /// Synchronous, before the first window draws; an installed JetBrains Mono of the same name stays the one used. A
  /// file that cannot be registered is logged, and then the family is not offered as bundled (`bundledRegistered`).
  @MainActor static func registerBundledFonts(_ bundle: Bundle = .main) {
    let urls = bundle.urls(forResourcesWithExtension: "woff2", subdirectory: nil) ?? []
    var registered = !urls.isEmpty
    if urls.isEmpty { print("[fonts] no bundled JetBrains Mono in", bundle.bundlePath) }
    for url in urls {
      var error: Unmanaged<CFError>?
      guard !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) else { continue }
      let failure = error?.takeRetainedValue()
      // Registered already (an earlier call): the font is there.
      if let failure, CFErrorGetCode(failure) == CTFontManagerError.alreadyRegistered.rawValue { continue }
      registered = false
      print("[fonts] could not register \(url.lastPathComponent):", failure.map { "\($0)" } ?? "unknown error")
    }
    bundledRegistered = registered
  }

  /// Whether the bundled JetBrains Mono was registered (the English font menu lists it first only then).
  @MainActor private(set) static var bundledRegistered = false

  /// The bundled family as the settings store it (Electron's `BUNDLED_LATIN_FONT`), and as CoreText names it.
  static let bundledLatin = (stored: "JetBrains Mono Variable", family: "JetBrains Mono")
  @MainActor private static var fonts: [String: NSFont] = [:]

  /// An installed family's regular face; the bundled-in-Electron "JetBrains Mono Variable" also as "JetBrains Mono".
  private static func family(_ name: String, size: CGFloat) -> NSFont? {
    let manager = NSFontManager.shared
    for candidate in [name, FontLists.display(name)] {
      if let font = manager.font(withFamily: candidate, traits: [], weight: 5, size: size) { return font }
    }
    return nil
  }

  // MARK: Following the settings

  /// What the terminals draw now.
  @MainActor private(set) static var current = stored()
  /// Runs after `current` changed.
  @MainActor static var onChange: [(TerminalAppearance) -> Void] = []

  /// Starts following UserDefaults (once, at launch).
  @MainActor static func follow() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: nil
    ) { _ in
      // At once when the main thread changed the value (the menus and views that update after it read the new one).
      onMain {
        let next = stored()
        guard next != current else { return }
        current = next
        for handler in onChange { handler(next) }
      }
    }
  }

  @MainActor private static var observer: NSObjectProtocol?
}
