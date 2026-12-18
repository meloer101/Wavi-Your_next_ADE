// The phone's tokens: iOS 26's own (PRD F22 v1.354, Figma 「IOS设计体系」 `2613:53509`, section 1 基础). Surfaces, text,
// separators and fills are the system's semantic colours, so light, dark, Increase Contrast and elevated sheets come
// from iOS; the accent is the system blue. The colours that mean something (status, diff, the waiting tint) are the
// `Wavi · iOS` variables, which alias the system accents. Type is the iOS text styles with Dynamic Type; JetBrains Mono
// for code, paths and counts scales with them. Icons are SF Symbols, by name.
import SwiftUI

extension Color {
  /// A colour from Shared.json (`#rrggbb` or `#rrggbbaa` per theme).
  fileprivate static func shared(_ name: String) -> Color {
    guard let pair = Shared.data.colors[name] else { fatalError("Shared.json has no colour \(name): run the phone-assets test with WAVI_WRITE_PHONE_ASSETS=1") }
    let dark = UIColor(hex: pair.dark), light = UIColor(hex: pair.light)
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
  }

  /// A system colour at one alpha in light and another in dark.
  fileprivate static func tint(_ base: UIColor, _ light: CGFloat, _ dark: CGFloat) -> Color {
    Color(uiColor: UIColor { base.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? dark : light) })
  }

  // Surfaces
  static let bgApp = Color(uiColor: .systemBackground)
  /// Inset code blocks and fields on a plain background (`surface/code`).
  static let bgGrouped = Color(uiColor: .secondarySystemBackground)
  /// Sheets, menus and alerts; also the opaque stand-in for glass under Reduce Transparency.
  static let bgSheet = Color(uiColor: .systemBackground)
  static let fillSubtle = Color(uiColor: .quaternarySystemFill)
  /// Secondary buttons, the selected segment.
  static let fillStrong = Color(uiColor: .tertiarySystemFill)
  // Lines
  static let hairline = Color(uiColor: .separator)
  static let lineStrong = Color(uiColor: .tertiaryLabel)
  // Text: three roles; icons take the colour of their line
  static let textPrimary = Color(uiColor: .label)
  static let textSecondary = Color(uiColor: .secondaryLabel)
  /// Placeholders and disabled text only.
  static let textHint = Color(uiColor: .tertiaryLabel)
  // The primary button: the system blue with white on it
  static let solidFill = Color.accentColor
  static let solidOn = Color.white
  static let link = Color.accentColor
  // Notices that are not a session status (connection, pairing, send failures): always with words.
  static let noticeInfo = Color(uiColor: .systemBlue)
  static let noticeInfoTint = tint(.systemBlue, 0.12, 0.16)
  static let noticeSuccess = Color(uiColor: .systemGreen)
  static let noticeSuccessTint = tint(.systemGreen, 0.12, 0.16)
  static let noticeWarning = Color(uiColor: .systemOrange)
  static let noticeWarningTint = tint(.systemOrange, 0.12, 0.16)
  static let noticeDanger = Color(uiColor: .systemRed)
  static let noticeDangerTint = tint(.systemRed, 0.12, 0.16)
  // Status and diff: `Wavi · iOS` status/*, diff/*, surface/waiting-tint
  static let statusWorking = Color(uiColor: .systemBlue)
  static let statusAttention = Color(uiColor: .systemPink)
  static let statusAttentionBg = tint(.systemPink, 0.10, 0.16)
  static let statusDone = Color(uiColor: .systemGreen)
  static let statusError = Color(uiColor: .systemRed)
  static let statusIdle = Color(uiColor: .tertiaryLabel)
  static let diffAddFg = Color(uiColor: .systemGreen)
  static let diffAddBg = tint(.systemGreen, 0.14, 0.18)
  static let diffDelFg = Color(uiColor: .systemRed)
  static let diffDelBg = tint(.systemRed, 0.12, 0.18)
  /// 看板 · 进度's cards (PRD F22 v1.229 ②): the desktop board's `--card-<tone>` fill and its quieter line colour, so a
  /// status has the same colour on the phone and on the Mac.
  static func card(_ tone: CardTone) -> Color { shared("card-\(tone.rawValue)") }
  static func cardMeta(_ tone: CardTone) -> Color { shared("card-\(tone.rawValue)-meta") }
  /// The Live Activity's Lock Screen card and its quiet buttons (the island is always black).
  static let activityBackground = tint(.systemBackground, 0.8, 0.82)
  static let activityButton = Color(uiColor: .tertiarySystemFill)
}

extension UIColor {
  /// `#rrggbb` or `#rrggbbaa`.
  convenience init(hex: String) {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let value = UInt64(digits, radix: 16) ?? 0
    let hasAlpha = digits.count == 8
    let rgb = hasAlpha ? value >> 8 : value
    self.init(red: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255, blue: CGFloat(rgb & 0xff) / 255, alpha: hasAlpha ? CGFloat(value & 0xff) / 255 : 1)
  }
}

/// A 看板 · 进度 card's fill: the desktop's `card/<tone>` tokens (tokens.css `--card-<tone>`), one per column.
enum CardTone: String, Sendable {
  case attention, error, review, working, idle
}

/// Spacing, radii and sizes (Mobile · Layout). Spacing is on the 4 grid.
enum Metric {
  static let margin: CGFloat = 16
  /// Controls and inset blocks: notices, code, fields, thumbnails.
  static let radiusControl: CGFloat = 10
  /// Groups: form groups, option lists, menus.
  static let radiusGroup: CGFloat = 16
  /// The composer and rows that float over content.
  static let radiusField: CGFloat = 22
  /// 看板's cards (Figma 103′B): a block that reads as one coloured surface, between a control and a group.
  static let radiusCard: CGFloat = 14
  static let touch: CGFloat = 44
  static let control: CGFloat = 50
}

/// The iOS text styles at the weights the design uses (400 and 500 only): sizes follow Dynamic Type.
enum TypeStyle {
  case largeTitle, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2

  fileprivate var system: Font.TextStyle {
    switch self {
    case .largeTitle: .largeTitle
    case .title2: .title2
    case .title3: .title3
    case .headline: .headline
    case .body: .body
    case .callout: .callout
    case .subheadline: .subheadline
    case .footnote: .footnote
    case .caption: .caption
    case .caption2: .caption2
    }
  }
}

extension Font {
  /// The UI face for a text style at the system's weight for it (the large title bold, the headline semibold);
  /// `medium` makes a body-sized style semibold, as iOS emphasises a row's title.
  static func ui(_ style: TypeStyle, medium: Bool = false) -> Font {
    medium ? .system(style.system, weight: .semibold) : .system(style.system)
  }

  /// A fixed size, for marks drawn inside a fixed box (an agent's letter, the island's counters).
  static func fixed(_ size: CGFloat, medium: Bool = false) -> Font { .system(size: size, weight: medium ? .medium : .regular) }

  /// JetBrains Mono (Resources/Fonts, OFL): `.footnote` size for commands and code, `.caption` for paths and counts.
  static func mono(_ style: TypeStyle = .footnote, medium: Bool = false) -> Font {
    let size: CGFloat = switch style {
    case .caption, .caption2: 12
    case .subheadline, .callout, .body: 15
    case .title3, .title2, .largeTitle, .headline: 20
    default: 13
    }
    return .custom(medium ? "JetBrainsMono-Medium" : "JetBrainsMono-Regular", size: size, relativeTo: style.system)
  }
}

/// An SF Symbol in the colour of the text around it, `size` points high at the default text size; grows with Dynamic
/// Type. Names follow SF Symbols 7 (`document`, `arrow.trianglehead.branch`), as the Mac's do.
struct Icon: View {
  let name: String
  var size: CGFloat = 16
  var weight: Font.Weight = .regular
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  init(_ name: String, size: CGFloat = 16, weight: Font.Weight = .regular) {
    self.name = name
    self.size = size
    self.weight = weight
  }

  var body: some View {
    Image(systemName: name).font(.system(size: size * scale * 0.94, weight: weight)).frame(width: size * scale, height: size * scale)
      .accessibilityHidden(true)
  }
}

/// The system glass for what floats over content (输入框, 出口, the pending-prompt row); an opaque sheet surface with a
/// hairline when Reduce Transparency is on.
private struct GlassSurface: ViewModifier {
  let radius: CGFloat
  let interactive: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduce

  func body(content: Content) -> some View {
    if reduce {
      content
        .background(Color.bgSheet, in: RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.hairline))
    } else {
      content.glassEffect(interactive ? .regular.interactive() : .regular, in: .rect(cornerRadius: radius))
    }
  }
}

extension View {
  func glass(_ radius: CGFloat, interactive: Bool = false) -> some View { modifier(GlassSurface(radius: radius, interactive: interactive)) }
}
