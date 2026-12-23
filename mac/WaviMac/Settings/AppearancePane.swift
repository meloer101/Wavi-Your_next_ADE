// 设置 · 外观 (Figma 138N, 141A / 141B, 149A / 149B, 171A; src/renderer/settings/AppearancePane.tsx, PRD v1.263 / v1.267 /
// v1.318): a preview terminal, the interface language and theme, the app's icon (AppIcon.swift), the terminal's type, the chat's fonts, size, weight and
// width, screen reader mode. Every row applies at once (UserDefaults `appearance.*`, defaults as AppSettings.defaults): the language to every
// window and the menu (AppLang), the theme to the app, the terminal rows to every terminal (TerminalAppearance), the
// chat rows to every transcript and composer (MainWindow hands them down). The Chinese font menu is grouped by the
// language each family is drawn for.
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

/// 对话's 英文字体 / 中文字体 (PRD v1.318, Figma 149): the user's and the agent's messages only; tool rows, cards and the
/// composer keep the system font. An empty English font is the system font; the Chinese one is the fallback for the
/// characters the English one lacks. The main window hands both down (`chatLatinFont`, `chatCJKFont`).
enum ChatTypeface {
  static let latinKey = "appearance.chat.latinFont"
  static let cjkKey = "appearance.chat.cjkFont"
  static let defaultLatin = ""
  static let defaultCJK = "PingFang SC"

  private struct Key: Hashable {
    let latin: String
    let cjk: String
    let size: CGFloat
    let weight: CGFloat
  }

  /// Built once per family pair, size and weight: every message row asks on every redraw.
  @MainActor private static var fonts: [Key: Font] = [:]

  @MainActor
  static func font(latin: String, cjk: String, size: CGFloat, weight: NSFont.Weight) -> Font {
    let key = Key(latin: latin, cjk: cjk, size: size, weight: weight.rawValue)
    if let font = fonts[key] { return font }
    let font = Font(nsFont(latin: latin, cjk: cjk, size: size, weight: weight) as CTFont)
    fonts[key] = font
    return font
  }

  /// The English family (the system font when empty or not installed) at the weight nearest `weight` it has, with the
  /// Chinese family first in its cascade. The defaults are the system font as it is: its own PingFang fallback draws
  /// Chinese narrower than PingFang SC named in a cascade (13 pt: 168 against 172 for 13 characters).
  static func nsFont(latin: String, cjk: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let manager = NSFontManager.shared
    let steps = managerWeight(weight)
    let system = NSFont.systemFont(ofSize: size, weight: weight)
    if latin.isEmpty && cjk == defaultCJK { return system }
    let base = latin.isEmpty ? system : manager.font(withFamily: latin, traits: [], weight: steps, size: size) ?? system
    guard let fallback = manager.font(withFamily: cjk, traits: [], weight: steps, size: size) else { return base }
    let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: [fallback.fontDescriptor]])
    return NSFont(descriptor: descriptor, size: size) ?? base
  }

  /// NSFontManager's 0–15 weight scale: 3 light, 5 regular, 6 medium, 8 semibold, 9 bold.
  private static func managerWeight(_ weight: NSFont.Weight) -> Int {
    switch weight.rawValue {
    case ..<(-0.2): 3
    case ..<0.1: 5
    case ..<0.27: 6
    case ..<0.35: 8
    default: 9
    }
  }
}

/// 对话字号 (12–18, PRD F23 v1.127): the transcript's body in points, as Electron draws it in px (the composer draws
/// under it, `composer`); the default 13 is 138A2's 13 pt (PRD v1.323); lines keep 138A2's 19 / 13 leading.
enum ChatSize {
  static let key = "appearance.chat.fontSize"
  /// The native app's default (PRD v1.351: 14, the body size the chat's type scale is drawn at); the settings file's
  /// shared default (`AppSettings`, the Electron app's) stays 13.
  static let standard: Double = 14

  static func points(_ size: Double) -> CGFloat {
    CGFloat(min(max(size, AppSettings.chatFontSizeRange.lowerBound), AppSettings.chatFontSizeRange.upperBound))
  }

  static func lineHeight(_ size: Double) -> CGFloat { (points(size) * 19 / 13).rounded() }

  /// The composer's size: 2 under 对话字号, never under the range's smallest (PRD v1.394).
  static func composer(_ size: Double) -> Double { max(points(size) - 2, AppSettings.chatFontSizeRange.lowerBound) }
}

/// 对话 · 行高 (PRD v1.355): the agent's body lines as a multiple of 对话字号, v1.351's 1.65 by default; the user's
/// messages move by as much (`ChatFont.bodySpacing`). Headings, small lines, code and the composer keep their own.
/// The native app's own setting, like 对话's fonts: the settings file shared with Electron has no such field.
enum ChatLineHeight {
  static let key = "appearance.chat.lineHeight"
  static let standard = 1.65

  /// 1.0–2.2, the 行高 menu's range; the default for anything else.
  static func valid(_ value: Double) -> Double { (1.0...2.2).contains(value) ? value : standard }
}

/// 对话宽度 (map.ts `CHAT_COLUMN`): the chat column. 窄 is 138A's 680 (600 with the right panel open), 中 and 宽
/// Electron's 960 and 1280, 铺满 the whole session column.
enum ChatColumn {
  static let key = "appearance.chat.width"

  static func width(_ width: AppSettings.ChatWidth, inspectorOpen: Bool) -> CGFloat {
    switch width {
    case .narrow: inspectorOpen ? 600 : 680
    case .medium: 960
    case .wide: 1280
    case .full: .infinity
    }
  }
}

extension EnvironmentValues {
  /// 设置 · 外观's 字重 (ChatWeight), set by the main window.
  @Entry var chatWeight = 400
  /// 设置 · 外观's 对话 英文字体 / 中文字体 (ChatTypeface), set by the main window.
  @Entry var chatLatinFont = ChatTypeface.defaultLatin
  @Entry var chatCJKFont = ChatTypeface.defaultCJK
  /// 设置 · 外观's 对话字号 (ChatSize), set by the main window.
  @Entry var chatSize = ChatSize.standard
  /// 设置 · 外观's 对话 行高 (ChatLineHeight), set by the main window.
  @Entry var chatLineHeight = ChatLineHeight.standard
  /// 设置 · 外观's 对话宽度 (ChatColumn), set by the main window.
  @Entry var chatWidth = AppSettings.defaults.appearance.chat.width
}

struct AppearancePane: View {
  @AppStorage("appearance.language") private var language = AppSettings.defaults.appearance.language.rawValue
  @AppStorage(AppTheme.key) private var theme = AppSettings.defaults.appearance.theme
  @AppStorage("appearance.latinFont") private var latinFont = AppSettings.defaults.appearance.latinFont
  @AppStorage("appearance.cjkFont") private var cjkFont = AppSettings.defaults.appearance.cjkFont
  @AppStorage("appearance.fontSize") private var fontSize = AppSettings.defaults.appearance.fontSize
  @AppStorage("appearance.lineHeight") private var lineHeight = AppSettings.defaults.appearance.lineHeight
  @AppStorage("appearance.ligatures") private var ligatures = AppSettings.defaults.appearance.ligatures
  @AppStorage(ChatTypeface.latinKey) private var chatLatinFont = ChatTypeface.defaultLatin
  @AppStorage(ChatTypeface.cjkKey) private var chatCJKFont = ChatTypeface.defaultCJK
  @AppStorage(ChatSize.key) private var chatSize = ChatSize.standard
  @AppStorage(ChatLineHeight.key) private var chatLineHeight = ChatLineHeight.standard
  @AppStorage(ChatWeight.key) private var chatWeight = AppSettings.defaults.appearance.chat.fontWeight
  @AppStorage(ChatColumn.key) private var chatWidth = AppSettings.defaults.appearance.chat.width
  @AppStorage("appearance.screenReader") private var screenReader = AppSettings.defaults.appearance.screenReader
  @AppStorage(SessionRowDetails.key) private var sessionDetails = true
  @AppStorage(AppIconStyle.key) private var appIcon = AppIconStyle.sunset
  @State private var fonts = FontLists.empty

  var body: some View {
    SettingsPane(title: "外观") {
      TerminalPreview(
        appearance: TerminalAppearance(
          latinFont: latinFont, cjkFont: cjkFont, fontSize: Int(fontSize), lineHeight: lineHeight,
          ligatures: ligatures, screenReader: false)
      )
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .background(Color(nsColor: .sessionColumn), in: .rect(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
      .accessibilityElement()
      .accessibilityLabel("终端预览")
      SettingsGroup(title: "通用") {
        SettingsRow(label: "界面语言") {
          // Each language's own name, whatever the interface shows.
          menu(
            "language", [("system", String(ui: "跟随系统")), ("zh", "中文"), ("en", "English")],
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
      SettingsGroup(title: "App 图标") {
        AppIconPicker(choice: appIconChoice)
      }
      SettingsGroup(title: "终端") {
        SettingsRow(label: "英文字体") {
          fontMenu("latinFont", selection: $latinFont, families: fonts.latin)
        }
        SettingsRow(label: "中文字体") {
          cjkMenu("cjkFont", selection: $cjkFont)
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
        SettingsRow(label: "英文字体") {
          chatLatinMenu
        }
        SettingsRow(label: "中文字体") {
          cjkMenu("chatCJKFont", selection: $chatCJKFont)
        }
        SettingsRow(label: "对话字号") {
          numberMenu("chatSize", Self.chatSizes, selection: $chatSize)
        }
        SettingsRow(label: "行高") {
          numberMenu("chatLineHeight", Self.lineHeights(current: chatLineHeight), selection: $chatLineHeight)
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
              (AppSettings.ChatWidth.full.rawValue, String(ui: "铺满")),
            ],
            selection: chatWidth.rawValue, width: Self.numberWidth
          ) { chatWidth = AppSettings.ChatWidth(rawValue: $0) ?? chatWidth }
        }
      }
      SettingsGroup(title: "侧栏") {
        SettingsRow(label: "会话显示 worktree 和时间") {
          Toggle("会话显示 worktree 和时间", isOn: $sessionDetails).toggleStyle(.switch)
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

  private var appIconChoice: Binding<AppIconStyle> {
    Binding {
      appIcon
    } set: { choice in
      appIcon = choice
      choice.apply()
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

  /// A Chinese font menu (141B): 简体中文, 繁体中文, 日文, 韩文, 其他, each under its header; a family that is not
  /// installed (or not listed) first, in its own group.
  private func cjkMenu(_ id: String, selection: Binding<String>) -> some View {
    let current = selection.wrappedValue
    let families = fonts.cjk.contains(current) ? fonts.cjk : [current] + fonts.cjk
    var entries: [PopUpEntry] = []
    for (group, members) in FontLists.grouped(families) {
      if !entries.isEmpty { entries.append(.separator) }
      entries.append(.header(group.title))
      entries += members.map { .item(id: $0, title: FontLists.display($0)) }
    }
    return PopUpChoice(
      identifier: "appearance.\(id)", entries: entries, selection: current, label: Self.label(id)
    ) {
      selection.wrappedValue = $0
    }
    .frame(width: Self.menuWidth)
  }

  /// 对话's English font menu (149B): 系统字体 first, then every installed family; one not installed (or not listed)
  /// right under 系统字体.
  private var chatLatinMenu: some View {
    let missing = !chatLatinFont.isEmpty && !fonts.all.contains(chatLatinFont)
    let families = missing ? [chatLatinFont] + fonts.all : fonts.all
    let entries: [PopUpEntry] =
      [.item(id: ChatTypeface.defaultLatin, title: String(ui: "系统字体")), .separator]
      + families.map { .item(id: $0, title: FontLists.display($0)) }
    return PopUpChoice(
      identifier: "appearance.chatLatinFont", entries: entries, selection: chatLatinFont,
      label: Self.label("chatLatinFont")
    ) {
      chatLatinFont = $0
    }
    .frame(width: Self.menuWidth)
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
      label: Self.label(id), choose: choose
    )
    .frame(width: width)
  }

  /// What VoiceOver names a menu: its row's label (the button alone reads only its value).
  static func label(_ id: String) -> String {
    switch id {
    case "language": String(ui: "界面语言")
    case "latinFont", "chatLatinFont": String(ui: "英文字体")
    case "cjkFont", "chatCJKFont": String(ui: "中文字体")
    case "fontSize": String(ui: "字号")
    case "lineHeight", "chatLineHeight": String(ui: "行高")
    case "chatSize": String(ui: "对话字号")
    case "chatWidth": String(ui: "对话宽度")
    default: id
    }
  }

  /// One width for the name menus and one for the number menus (138N / 149A: 180 and 80, measured), so a long font name
  /// does not widen its row.
  private static let menuWidth: CGFloat = 180
  private static let numberWidth: CGFloat = 80

  /// The Electron app's size presets within 9–28, with the current size when it is not one.
  private static func fontSizes(current: Double) -> [Double] {
    let sizes: [Double] = [10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28]
    return sizes.contains(current) ? sizes : (sizes + [current]).sorted()
  }

  /// 1.0–2.2 in steps of 0.05 (PRD v1.328, appearance-form.ts `lineHeightOptions`), with the current value when it
  /// is between them.
  static func lineHeights(current: Double) -> [Double] {
    let steps = (20...44).map { Double($0) / 20 }
    return steps.contains(current) ? steps : (steps + [current]).sorted()
  }

  private static let chatSizes = (12...18).map(Double.init)

  /// 13 → "13", 1.2 → "1.2", 1.25 → "1.25", 1 → "1.0".
  static func number(_ value: Double) -> String {
    if value >= 9 { return String(Int(value)) }
    return (value * 10).rounded() == value * 10 ? String(format: "%.1f", value) : String(format: "%.2f", value)
  }
}

/// The installed families the font menus offer: fixed-pitch ones for the terminal's English, ones covering Chinese,
/// Japanese or Korean for both Chinese menus, every one for 对话's English.
struct FontLists: Sendable {
  var latin: [String]
  var cjk: [String]
  var all: [String]

  static let empty = FontLists(latin: [], cjk: [], all: [])

  /// Read off the main thread: matching every installed font takes a moment.
  static func load() async -> FontLists {
    let bundledRegistered = await MainActor.run { TerminalAppearance.bundledRegistered }
    return await Task.detached(priority: .userInitiated) {
      let manager = NSFontManager.shared
      let latin = Set(
        (manager.availableFontNames(with: .fixedPitchFontMask) ?? []).compactMap {
          NSFont(name: $0, size: 13)?.familyName
        })
      let languages = NSFontDescriptor.AttributeName(rawValue: kCTFontLanguagesAttribute as String)
      let cjk = Set(
        ["zh-Hans", "zh-Hant", "ja", "ko"].flatMap { language in
          NSFontDescriptor(fontAttributes: [languages: [language]]).matchingFontDescriptors(withMandatoryKeys: [
            languages
          ])
          .compactMap { $0.object(forKey: .family) as? String }
        }
        .filter { !$0.hasPrefix(".") })
      // PingFang SC, the default, first (fonts.ts `pinFirst`).
      let byName = { (a: String, b: String) in a.localizedCaseInsensitiveCompare(b) == .orderedAscending }
      let sorted = cjk.sorted(by: byName)
      // The bundled family under the name the settings store, pinned first (fonts.ts `classifyFonts`), when it was
      // registered; otherwise the installed families as they are.
      let bundled = TerminalAppearance.bundledLatin
      return FontLists(
        latin: bundledRegistered
          ? [bundled.stored] + latin.subtracting([bundled.family, bundled.stored]).sorted() : latin.sorted(),
        cjk: sorted.contains("PingFang SC") ? ["PingFang SC"] + sorted.filter { $0 != "PingFang SC" } : sorted,
        all: manager.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted(by: byName))
    }.value
  }

  /// The language a CJK family is drawn for, by its name (fonts.ts `cjkGroupKey`), in the menu's order.
  enum Group: CaseIterable {
    case simplified, traditional, japanese, korean, other

    var title: String {
      switch self {
      case .simplified: String(ui: "简体中文")
      case .traditional: String(ui: "繁体中文")
      case .japanese: String(ui: "日文")
      case .korean: String(ui: "韩文")
      case .other: String(ui: "其他")
      }
    }

    static func of(_ family: String) -> Group {
      func matches(_ pattern: String) -> Bool {
        family.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
      }
      if matches(#"\b(tc|hk|hc)\b|繁|[體]|pmingliu|mingliu|dfkai|lihei|lisong|apple lisung"#) { return .traditional }
      if matches(
        #"\b(sc|gb)\b|简|[体]|pingfang|heiti|songti|kaiti|fangsong|yuanti|st(heiti|song|kaiti|fangsong|xihei)|microsoft ya ?hei|simsun|simhei|wenquanyi|lantinghei|思源"#
      ) {
        return .simplified
      }
      if matches(
        #"\bjp\b|hiragino (sans|mincho|kaku|maru)|osaka|meiryo|yu (gothic|mincho)|ms (p?gothic|p?mincho)|ヒラギノ|游"#)
      {
        return .japanese
      }
      if matches(#"\bkr\b|apple ?(sd )?gothic|applemyungjo|nanum|malgun|batang|gulim|dotum|한"#) { return .korean }
      return .other
    }
  }

  /// `families` by group, in the menu's order, each keeping its order (fonts.ts `groupCjkFamilies`); empty groups left out.
  static func grouped(_ families: [String]) -> [(group: Group, families: [String])] {
    Group.allCases.compactMap { group in
      let members = families.filter { Group.of($0) == group }
      return members.isEmpty ? nil : (group, members)
    }
  }

  /// "Variable" is how the bundled family is built, not part of its name (the Electron app's displayFamily).
  static func display(_ family: String) -> String {
    family.replacingOccurrences(of: #"\s+Variable$"#, with: "", options: [.regularExpression, .caseInsensitive])
  }
}
