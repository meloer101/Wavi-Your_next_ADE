// The sidebar's panel (Figma 138A2 / 138G2): over the system's floating glass a tertiary fill, a 1 px inner stroke and
// a soft shadow, so the sidebar reads apart from the window's content. It adds no blur layer of its own: the fill and
// the stroke are drawn in the sidebar column (the glass clips them to its shape), the shadow is the glass view's layer
// shadow along a fixed path, so the window server draws it without an offscreen pass.
import AppKit
import SwiftUI

enum SidebarPanelStyle {
  /// Concentric with the window: its 26 pt corners less the 8 pt inset (Figma 138A2 Sidebar, radius 18).
  static let radius: CGFloat = 18
  /// Fills Opaque Tertiary, black / white 5 % (the system's tertiarySystemFill is 4.7 %).
  static let fill = NSColor.dynamic(light: .black.withAlphaComponent(0.05), dark: .white.withAlphaComponent(0.05))
  static let stroke = NSColor.dynamic(light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.12))
}

extension NSColor {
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
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: SidebarPanelStyle.radius)
    shape.fill(Color(nsColor: SidebarPanelStyle.fill))
      .overlay(shape.strokeBorder(Color(nsColor: SidebarPanelStyle.stroke), lineWidth: 1))
      .background(PanelShadow())
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// Finds the glass view the sidebar column sits in (the system's floating sidebar) and sets its layer shadow: y 2, light
/// blur 12 at black 10 %, dark blur 16 at black 45 % (Figma blur is twice Core Animation's shadow radius).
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
    layer.shadowOpacity = dark ? 0.45 : 0.10
    layer.shadowRadius = dark ? 8 : 6
    // Down 2 pt: the layer's y runs up unless the view is flipped.
    layer.shadowOffset = CGSize(width: 0, height: glass.isFlipped ? 2 : -2)
    layer.shadowPath = CGPath(
      roundedRect: glass.bounds, cornerWidth: SidebarPanelStyle.radius, cornerHeight: SidebarPanelStyle.radius,
      transform: nil)
  }
}
