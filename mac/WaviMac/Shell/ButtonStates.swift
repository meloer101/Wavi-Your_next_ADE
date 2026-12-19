import AppKit
import SwiftUI

/// The hover, press and disabled states of every button the system does not draw (Figma 161C): hovering lays a glass
/// pane behind the label (a faint fill, a hairline edge and a contact shadow), pressing deepens it and shrinks the
/// button to 96 %, a disabled one is dimmed. The pane can reach past the label (`bleed`, `minSide`) without moving
/// the layout, so a 16-point icon still gets a pane you can see.
///
/// The pane is for controls you operate (toolbars, the sidebar, pickers, chips, icon buttons). What sits in what you
/// read, a transcript's step and tool lines or a text link, is `stateQuiet`: no pane, its text one step stronger under
/// the pointer and fainter while pressed, so the reading stays unbroken.
struct StateButtonStyle: ButtonStyle {
  enum Shape {
    case capsule
    case rounded(CGFloat)
  }

  var shape: Shape = .capsule
  /// How far the pane reaches past the label on each side (negative: how far in it stays).
  var bleed = EdgeInsets()
  /// Padding the style adds to the label itself, inside the pane.
  var inset = EdgeInsets()
  var minHeight: CGFloat = 0
  /// The pane's smallest width and height: an icon's pane is never smaller than this.
  var minSide: CGFloat = 0
  /// No pane and no shrink: the label itself grows stronger under the pointer (`stateQuiet`).
  var quiet = false

  func makeBody(configuration: Configuration) -> some View {
    StateButton(configuration: configuration, style: self)
  }

  static let fill = NSColor.dynamic(light: .black.withAlphaComponent(0.03), dark: .white.withAlphaComponent(0.07))
  static let pressedFill = NSColor.dynamic(
    light: .black.withAlphaComponent(0.11), dark: .white.withAlphaComponent(0.14))
  static let edge = NSColor.dynamic(light: .black.withAlphaComponent(0.1), dark: .white.withAlphaComponent(0.14))
  static let pressedEdge = NSColor.dynamic(
    light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.12))
  /// `-WaviHoverAll YES` (Debug builds only): every button drawn hovered, so one snapshot shows where each pane
  /// reaches.
  #if DEBUG
    static let hoverAll = UserDefaults.standard.bool(forKey: "WaviHoverAll")
  #else
    static let hoverAll = false
  #endif
  static let shadow = NSColor.dynamic(light: .black.withAlphaComponent(0.08), dark: .black.withAlphaComponent(0.3))
}

extension StateButtonStyle {
  /// Clicks land on the label's whole frame in the pane's shape: a round button's corners stay outside it.
  struct HitShape: SwiftUI.Shape {
    let shape: StateButtonStyle.Shape

    func path(in rect: CGRect) -> Path {
      switch shape {
      case .capsule: Capsule().path(in: rect)
      case .rounded(let radius): RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
      }
    }
  }
}

extension ButtonStyle where Self == StateButtonStyle {
  /// An icon-only button: a round pane at least 24 across.
  static var stateIcon: StateButtonStyle { StateButtonStyle(minSide: 24) }
  /// A text or icon-and-text button with no padding of its own: a capsule 8 wider and 3 taller on each side.
  static var stateText: StateButtonStyle {
    StateButtonStyle(bleed: EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
  }
  /// A chip that has its own padding: a capsule on its own frame.
  static var stateChip: StateButtonStyle { StateButtonStyle() }
  /// A line or a link in what you read (a transcript's steps and tools, 撤销, 打开会话): no pane, the text stronger.
  static var stateQuiet: StateButtonStyle { StateButtonStyle(quiet: true) }
  /// A line of text or a short row in the flow (a step summary, a tool row): a rounded rectangle 6 wider and 2 taller
  /// on each side.
  static var stateLine: StateButtonStyle {
    StateButtonStyle(shape: .rounded(6), bleed: EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
  }
  /// A whole row: a rounded rectangle on the row's frame, with the row's corner radius so it meets its selected fill.
  static func stateRow(radius: CGFloat = 6) -> StateButtonStyle { StateButtonStyle(shape: .rounded(radius)) }
}

private struct StateButton: View {
  let configuration: ButtonStyleConfiguration
  let style: StateButtonStyle
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var hovered = StateButtonStyle.hoverAll

  var body: some View {
    if style.quiet { quiet } else { paned }
  }

  /// Text one step stronger under the pointer (lighter in dark, darker in light), fainter while pressed.
  private var quiet: some View {
    let pressed = configuration.isPressed && enabled
    let strong = hovered && enabled && !pressed
    return configuration.label
      .contentShape(Rectangle())
      .brightness(strong ? (scheme == .dark ? 0.2 : -0.25) : 0)
      .opacity(!enabled ? 0.45 : pressed ? 0.6 : 1)
      .animation(.easeOut(duration: 0.12), value: hovered)
      .animation(.easeOut(duration: 0.08), value: pressed)
      .onHover { hovered = $0 || StateButtonStyle.hoverAll }
  }

  private var paned: some View {
    let pressed = configuration.isPressed && enabled
    return configuration.label
      .padding(style.inset)
      .frame(minHeight: style.minHeight)
      .contentShape(StateButtonStyle.HitShape(shape: style.shape))
      .background { pane(hovered: hovered && enabled, pressed: pressed) }
      .opacity(enabled ? 1 : 0.45)
      .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
      .animation(.easeOut(duration: 0.12), value: hovered)
      .animation(.spring(duration: 0.18), value: pressed)
      .onHover { hovered = $0 || StateButtonStyle.hoverAll }
  }

  @ViewBuilder
  private func pane(hovered: Bool, pressed: Bool) -> some View {
    if hovered || pressed {
      StatePane(shape: style.shape, pressed: pressed)
        .padding(
          EdgeInsets(
            top: -style.bleed.top, leading: -style.bleed.leading, bottom: -style.bleed.bottom,
            trailing: -style.bleed.trailing)
        )
        .frame(minWidth: style.minSide, minHeight: style.minSide)
        .transition(.opacity)
    }
  }
}

/// The glass pane of a hovered or pressed control (161C), for a row that tracks its own hover rather than being one
/// button (a GitHub board row, a terminal tab).
struct StatePane: View {
  var shape: StateButtonStyle.Shape = .capsule
  var pressed = false

  var body: some View {
    let fill = Color(nsColor: pressed ? StateButtonStyle.pressedFill : StateButtonStyle.fill)
    let edge = Color(nsColor: pressed ? StateButtonStyle.pressedEdge : StateButtonStyle.edge)
    Group {
      switch shape {
      case .capsule:
        Capsule().fill(fill).overlay(Capsule().strokeBorder(edge, lineWidth: 0.5))
      case .rounded(let radius):
        let rect = RoundedRectangle(cornerRadius: radius, style: .continuous)
        rect.fill(fill).overlay(rect.strokeBorder(edge, lineWidth: 0.5))
      }
    }
    .shadow(color: pressed ? .clear : Color(nsColor: StateButtonStyle.shadow), radius: 1.5, y: 1)
  }
}
