// 设置 · 外观 (Figma 138N; src/renderer/settings/AppearancePane.tsx, PRD v1.263 / v1.267): the interface language and
// theme, the terminal's type, the chat's size, weight and width, screen reader mode. The theme applies at once and the
// chat weight to every transcript row and composer on screen; the other rows are kept (UserDefaults `appearance.*`, defaults as
// AppSettings.defaults) until the views they set read them.
import AppKit
import SwiftUI
import WaviKit

/// The app's theme: 跟随系统 follows macOS, 浅色 / 深色 stay fixed (PRD v1.267).
enum AppTheme {
  static let key = "appearance.theme"

  static var stored: AppSettings.Theme {
    UserDefaults.standard.string(forKey: key).flatMap(AppSettings.Theme.init(rawValue:)) ?? .system
  }

  static func appearance(_ theme: AppSettings.Theme) -> NSAppearance? {
    switch theme {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }

  /// Switches the app's appearance while it runs. Each window gets it too: with only NSApp's changed, the toolbar's
  /// glass kept the look it was made with (light capsules on a dark window after 浅色 → 深色).
  @MainActor
  static func apply(_ appearance: NSAppearance?) {
    NSApp.appearance = appearance
    for window in NSApp.windows { window.appearance = appearance }
  }

  /// The appearance at launch: a Debug build's `-WaviAppearance` wins over the stored theme.
  static func atLaunch(override: NSAppearance.Name?, stored: AppSettings.Theme = stored) -> NSAppearance? {
    override.flatMap(NSAppearance.init(named:)) ?? appearance(stored)
  }
}

/// The chat's weight: 细 300, 常规 400, 中等 500 (PRD v1.267; 138N draws two, the PRD wins). The main window reads the
/// stored value and hands it down as `chatWeight`, so a change redraws every row that uses it.
enum ChatWeight {
  static let key = "appearance.chat.fontWeight"

  /// 300, 400 or 500; 400 for anything else.
  static func valid(_ weight: Int) -> Int { [300, 500].contains(weight) ? weight : 400 }

  static var stored: Int { valid(UserDefaults.standard.integer(forKey: key)) }

  static func font(_ weight: Int) -> Font.Weight {
    switch valid(weight) {
    case 300: .light
    case 500: .medium
    default: .regular
    }
  }

  static func nsFont(_ weight: Int) -> NSFont.Weight {
    switch valid(weight) {
    case 300: .light
    case 500: .medium
    default: .regular
    }
  }
}

extension EnvironmentValues {
  /// 设置 · 外观's 字重 (ChatWeight), set by the main window.
  @Entry var chatWeight = 400
}

struct AppearancePane: View {
  @AppStorage("appearance.language") private var language = AppSettings.defaults.appearance.language.rawValue
  @AppStorage(AppTheme.key) private var theme = AppSettings.defaults.appearance.theme
  @AppStorage("appearance.latinFont") private var latinFont = AppSettings.defaults.appearance.latinFont
  @AppStorage("appearance.cjkFont") private var cjkFont = AppSettings.defaults.appearance.cjkFont
  @AppStorage("appearance.fontSize") private var fontSize = AppSettings.defaults.appearance.fontSize
  @AppStorage("appearance.lineHeight") private var lineHeight = AppSettings.defaults.appearance.lineHeight
  @AppStorage("appearance.ligatures") private var ligatures = AppSettings.defaults.appearance.ligatures
  @AppStorage("appearance.chat.fontSize") private var chatSize = AppSettings.defaults.appearance.chat.fontSize
  @AppStorage(ChatWeight.key) private var chatWeight = AppSettings.defaults.appearance.chat.fontWeight
  @AppStorage("appearance.chat.width") private var chatWidth = AppSettings.defaults.appearance.chat.width
  @AppStorage("appearance.screenReader") private var screenReader = AppSettings.defaults.appearance.screenReader
  @State private var fonts = FontLists.empty

  var body: some View {
    SettingsPane(title: "外观") {
      SettingsGroup(title: "通用") {
        SettingsRow(label: "界面语言") {
          // Each language's own name, whatever the interface shows.
          menu(
            "language", [("system", String(localized: "跟随系统")), ("zh", "中文"), ("en", "English")],
            selection: language, width: Self.menuWidth
          ) { language = $0 }
        }
        SettingsRow(label: "主题") {
          Picker("主题", selection: themeChoice) {
            Text("跟随系统").tag(AppSettings.Theme.system)
            Text("浅色").tag(AppSettings.Theme.light)
            Text("深色").tag(AppSettings.Theme.dark)
          }
          .pickerStyle(.segmented)
        }
      }
      SettingsGroup(title: "终端") {
        SettingsRow(label: "英文字体") {
          fontMenu("latinFont", selection: $latinFont, families: fonts.latin)
        }
        SettingsRow(label: "中文字体") {
          fontMenu("cjkFont", selection: $cjkFont, families: fonts.cjk)
        }
        SettingsRow(label: "字号") {
          numberMenu("fontSize", Self.fontSizes(current: fontSize), selection: $fontSize)
        }
        SettingsRow(label: "行高") {
          numberMenu("lineHeight", Self.lineHeights(current: lineHeight), selection: $lineHeight)
        }
        SettingsRow(label: "连字") {
          Toggle("连字", isOn: $ligatures).toggleStyle(.switch)
        }
      }
      SettingsGroup(title: "对话") {
        SettingsRow(label: "对话字号") {
          numberMenu("chatSize", Self.chatSizes, selection: $chatSize)
        }
        SettingsRow(label: "字重") {
          Picker("字重", selection: $chatWeight) {
            Text("细").tag(300)
            Text("常规").tag(400)
            Text("中等").tag(500)
          }
          .pickerStyle(.segmented)
        }
        SettingsRow(label: "对话宽度") {
          menu(
            "chatWidth",
            [
              (AppSettings.ChatWidth.narrow.rawValue, "720"), (AppSettings.ChatWidth.medium.rawValue, "960"),
              (AppSettings.ChatWidth.wide.rawValue, "1280"),
              (AppSettings.ChatWidth.full.rawValue, String(localized: "铺满")),
            ],
            selection: chatWidth.rawValue, width: Self.numberWidth
          ) { chatWidth = AppSettings.ChatWidth(rawValue: $0) ?? chatWidth }
        }
      }
      SettingsGroup(title: "辅助功能") {
        SettingsRow(label: "读屏模式") {
          Toggle("读屏模式", isOn: $screenReader).toggleStyle(.switch)
        }
      }
    }
    .task { fonts = await FontLists.load() }
  }

  /// The theme, applied on every choice (also one equal to the stored theme, which a Debug launch may override).
  private var themeChoice: Binding<AppSettings.Theme> {
    Binding {
      theme
    } set: { choice in
      theme = choice
      AppTheme.apply(AppTheme.appearance(choice))
    }
  }

  /// A font family menu; a family that is not installed (or not listed) is kept as the first item.
  private func fontMenu(_ id: String, selection: Binding<String>, families: [String]) -> some View {
    let shown = families.contains(selection.wrappedValue) ? families : [selection.wrappedValue] + families
    return menu(id, shown.map { ($0, FontLists.display($0)) }, selection: selection.wrappedValue, width: Self.menuWidth)
    {
      selection.wrappedValue = $0
    }
  }

  /// A menu of numbers, each shown as `number(_:)` writes it.
  private func numberMenu(_ id: String, _ values: [Double], selection: Binding<Double>) -> some View {
    menu(
      id, values.map { (Self.number($0), Self.number($0)) }, selection: Self.number(selection.wrappedValue),
      width: Self.numberWidth
    ) {
      picked in
      if let value = values.first(where: { Self.number($0) == picked }) { selection.wrappedValue = value }
    }
  }

  /// The kit's pop-up button at a fixed width: a SwiftUI menu Picker sizes itself to its widest item whatever frame it
  /// is given.
  private func menu(
    _ id: String, _ items: [(id: String, title: String)], selection: String, width: CGFloat,
    choose: @escaping (String) -> Void
  ) -> some View {
    PopUpChoice(
      identifier: "appearance.\(id)", entries: items.map { .item(id: $0.id, title: $0.title) }, selection: selection,
      choose: choose
    )
    .frame(width: width)
  }

  /// One width for the name menus and one for the number menus (138N), so a long font name does not widen its row.
  private static let menuWidth: CGFloat = 168
  private static let numberWidth: CGFloat = 76

  /// The Electron app's size presets within 9–28, with the current size when it is not one.
  private static func fontSizes(current: Double) -> [Double] {
    let sizes: [Double] = [10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28]
    return sizes.contains(current) ? sizes : (sizes + [current]).sorted()
  }

  /// 1.0–2.2 in tenths, with the current value when it is between them.
  private static func lineHeights(current: Double) -> [Double] {
    let steps = (10...22).map { Double($0) / 10 }
    return steps.contains(current) ? steps : (steps + [current]).sorted()
  }

  private static let chatSizes = (12...18).map(Double.init)

  /// 13 → "13", 1.2 → "1.2", 1.25 → "1.25", 1 → "1.0".
  private static func number(_ value: Double) -> String {
    if value >= 9 { return String(Int(value)) }
    return (value * 10).rounded() == value * 10 ? String(format: "%.1f", value) : String(format: "%.2f", value)
  }
}

/// The installed families the terminal font menus offer: fixed-pitch ones for English, ones covering Simplified
/// Chinese for Chinese.
struct FontLists: Sendable {
  var latin: [String]
  var cjk: [String]

  static let empty = FontLists(latin: [], cjk: [])

  /// Read off the main thread: matching every installed font takes a moment.
  static func load() async -> FontLists {
    await Task.detached(priority: .userInitiated) {
      let manager = NSFontManager.shared
      let latin = Set(
        (manager.availableFontNames(with: .fixedPitchFontMask) ?? []).compactMap {
          NSFont(name: $0, size: 13)?.familyName
        })
      let languages = NSFontDescriptor.AttributeName(rawValue: kCTFontLanguagesAttribute as String)
      let cjk = Set(
        NSFontDescriptor(fontAttributes: [languages: ["zh-Hans"]]).matchingFontDescriptors(withMandatoryKeys: [
          languages
        ])
        .compactMap { $0.object(forKey: .family) as? String }
        .filter { !$0.hasPrefix(".") })
      return FontLists(latin: latin.sorted(), cjk: cjk.sorted())
    }.value
  }

  /// "Variable" is how the bundled family is built, not part of its name (the Electron app's displayFamily).
  static func display(_ family: String) -> String {
    family.replacingOccurrences(of: #"\s+Variable$"#, with: "", options: [.regularExpression, .caseInsensitive])
  }
}
