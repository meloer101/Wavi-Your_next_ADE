// The sidebar's panel (Figma 138A2 / 138G2): over the system's floating glass a tint, a lit 1 px rim, a darker inner
// edge and a soft shadow, so the sidebar reads apart from the window's content. It adds no blur layer of its own: the fill and
// the stroke are drawn in the sidebar column (the glass clips them to its shape), the shadow is the glass view's layer
// shadow along a fixed path, so the window server draws it without an offscreen pass.
import AppKit
import SwiftUI

enum SidebarPanelStyle {
  /// Concentric with the window: its 26 pt corners less the 8 pt inset (Figma 138A2 Sidebar, radius 18).
  static let radius: CGFloat = 18
  /// The tint over the glass. The system's glass comes out lighter in dark and darker in light than the Liquid Glass of
  /// Figma's kit (measured #242424 / #E9E9E9 against 138A2's #0F0F0F / #F8F8F8), so the tint brings it to the frame's
  /// values: black 45 % in dark, white 40 % in light; the edge and the blur stay the glass's.
  static let fill = NSColor.dynamic(light: .white.withAlphaComponent(0.4), dark: .black.withAlphaComponent(0.45))
  /// A project's name (138A2 Section Header, Small): label at 50 %; its disclosure chevron at 25 %. Fixed colours, as
  /// the system's sidebar header colour is dimmed further inside the glass (#666 against the frame's #8F8F8F).
  static let header = NSColor.dynamic(light: .black.withAlphaComponent(0.5), dark: .white.withAlphaComponent(0.5))
  /// A row's title, 总览 and 设置: label at 85 % (138A2); the system's label colour comes out at 100 % in the glass.
  static let label = NSColor.dynamic(light: .black.withAlphaComponent(0.85), dark: .white.withAlphaComponent(0.85))
  /// The selected row's pill: label at 12 % (138A2 renders #DDDDDD / #2B2B2B on the tinted glass); `.primary` at 11 %
  /// came out nearly invisible in the glass.
  static let selection = NSColor.dynamic(light: .black.withAlphaComponent(0.12), dark: .white.withAlphaComponent(0.12))
  /// A row's action line (138A2 Action: label at 50 % in light, 55 % in dark), and its time and a project's disclosure
  /// chevron at 25 % (Time, Disclosure): the system's secondary and tertiary colours come out darker in the glass.
  static let secondary = NSColor.dynamic(light: .black.withAlphaComponent(0.5), dark: .white.withAlphaComponent(0.55))
  static let tertiary = NSColor.dynamic(light: .black.withAlphaComponent(0.25), dark: .white.withAlphaComponent(0.25))
  /// The glass's rim, lit from the top left: in light a black 8 % line 1 pt wide (138A2). In dark Figma's GLASS effect
  /// draws it as a hairline over the system glass's own lit edge, not as a 1 pt white line (the desktop app's render of
  /// 138A2; the MCP render, which has no GLASS effect, drew a solid 1 pt line and made the panel read as a slab).
  static let rimLit = NSColor.dynamic(light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.22))
  static let rimShade = NSColor.dynamic(light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.12))
  static func rimWidth(dark: Bool) -> CGFloat { dark ? 0.5 : 1 }
  /// The glass's inner edge: just inside the rim it is darker, fading out (138A2 light: 242 → 248 over 8 pt; dark: a
  /// softer, wider fall-off over 12 pt in the desktop render).
  static let edge = NSColor.dynamic(light: .black.withAlphaComponent(0.025), dark: .black.withAlphaComponent(0.25))
  static func edgeWidth(dark: Bool) -> Int { dark ? 12 : 8 }
}

extension NSColor {
  /// A text box drawn on a panel (其他… on a question card, 138D2; the browser's address, 138J): white with a #E5E5E5
  /// hairline in light, #2B2B2B without one in dark.
  static let textBoxFill = NSColor.dynamic(
    light: .white, dark: NSColor(srgbRed: 0x2B / 255, green: 0x2B / 255, blue: 0x2B / 255, alpha: 1))
  static let textBoxEdge = NSColor.dynamic(
    light: NSColor(srgbRed: 0xE5 / 255, green: 0xE5 / 255, blue: 0xE5 / 255, alpha: 1), dark: .clear)

  /// A colour that is `light` in the light appearances and `dark` in the dark ones, with fixed components (no vibrancy
  /// re-mapping inside glass, as the system's label and fill colours get).
  static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
    }
  }
}

/// The sidebar column's background: the fill, the inner stroke, and the hook that gives the glass its shadow.
struct SidebarPanel: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    let edgeWidth = SidebarPanelStyle.edgeWidth(dark: dark)
    let shape = RoundedRectangle(cornerRadius: SidebarPanelStyle.radius)
    let rim = LinearGradient(
      colors: [Color(nsColor: SidebarPanelStyle.rimLit), Color(nsColor: SidebarPanelStyle.rimShade)],
      startPoint: .topLeading, endPoint: .bottomTrailing)
    shape.fill(Color(nsColor: SidebarPanelStyle.fill))
      .overlay {
        // The inner edge as concentric 1 pt rings, not a blurred stroke: no offscreen pass for a view as tall as the window.
        ForEach(0..<edgeWidth, id: \.self) { ring in
          let fade = 1 - Double(ring) / Double(edgeWidth)
          shape.inset(by: CGFloat(ring + 1))
            .strokeBorder(Color(nsColor: SidebarPanelStyle.edge).opacity(fade * fade), lineWidth: 1)
        }
      }
      .overlay(shape.strokeBorder(rim, lineWidth: SidebarPanelStyle.rimWidth(dark: dark)))
      .background(PanelShadow())
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// Finds the glass view the sidebar column sits in (the system's floating sidebar) and sets its layer shadow: y 2, light
/// blur 12 at black 10 %; dark blur 20 at black 15 %, as faint as the desktop render of 138A2 shows it (its 45 % drop
/// shadow sits under the GLASS effect there) (Figma blur is twice Core Animation's shadow radius).
private struct PanelShadow: NSViewRepresentable {
  func makeNSView(context: Context) -> PanelShadowView { PanelShadowView() }
  func updateNSView(_ view: PanelShadowView, context: Context) { view.apply() }
}

final class PanelShadowView: NSView {
  private weak var glass: NSGlassEffectView?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    glass = nil
    var view = superview
    while let current = view, glass == nil {
      glass = current as? NSGlassEffectView
      view = current.superview
    }
    apply()
  }

  override func layout() {
    super.layout()
    apply()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    apply()
  }

  func apply() {
    guard let glass, let layer = glass.layer else { return }
    let dark = glass.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    layer.masksToBounds = false
    layer.shadowColor = NSColor.black.cgColor
    layer.shadowOpacity = dark ? 0.15 : 0.10
    layer.shadowRadius = dark ? 10 : 6
    // Down 2 pt: the layer's y runs up unless the view is flipped.
    layer.shadowOffset = CGSize(width: 0, height: glass.isFlipped ? 2 : -2)
    layer.shadowPath = CGPath(
      roundedRect: glass.bounds, cornerWidth: SidebarPanelStyle.radius, cornerHeight: SidebarPanelStyle.radius,
      transform: nil)
  }
}
