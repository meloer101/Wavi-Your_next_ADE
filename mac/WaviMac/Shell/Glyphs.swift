// The two marks every session carries (Figma 「macos设计体系」 · Status Glyph, Agent Mark).
import AppKit
import SwiftUI

/// A session's status: its own SF Symbol shape plus the status colour; running turns.
struct StatusGlyph: View {
  let status: SessionStatus
  var size: CGFloat = 13
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if status == .running && !reduceMotion {
        TurningSymbol(symbol: status.symbol, size: size, color: NSColor(status.tint))
      } else {
        Image(systemName: status.symbol)
          .font(.system(size: size, weight: .medium))
          .foregroundStyle(status.tint)
      }
    }
    .frame(width: 16, height: 16)
    .accessibilityElement()
    .accessibilityLabel(Text(status.title))
  }
}

/// An SF Symbol turning on a Core Animation layer. The render server runs the repeating rotation, so the app draws
/// nothing per frame (SwiftUI's `.symbolEffect(.rotate)` re-rendered the window: six turning glyphs idled a Release
/// build at about 35 % CPU). The animation stops while the window is hidden or occluded.
private struct TurningSymbol: NSViewRepresentable {
  let symbol: String
  let size: CGFloat
  let color: NSColor

  func makeNSView(context: Context) -> TurningSymbolView { TurningSymbolView() }

  func updateNSView(_ view: TurningSymbolView, context: Context) {
    view.configure(symbol: symbol, size: size, color: color)
  }
}

final class TurningSymbolView: NSView {
  private let symbolLayer = CALayer()
  private var symbol = ""
  private var size: CGFloat = 13
  private var color = NSColor.labelColor

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(symbolLayer)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override var intrinsicContentSize: NSSize { NSSize(width: 16, height: 16) }

  func configure(symbol: String, size: CGFloat, color: NSColor) {
    guard symbol != self.symbol || size != self.size || color != self.color else { return }
    (self.symbol, self.size, self.color) = (symbol, size, color)
    drawSymbol()
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    symbolLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    drawSymbol()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    drawSymbol()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Selector observers go away with the view; the old window's is dropped when the view moves.
    NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    if let window {
      NotificationCenter.default.addObserver(
        self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
    updateAnimation()
  }

  @objc private func occlusionChanged(_ notification: Notification) { updateAnimation() }

  /// The symbol in the status colour, resolved for this view's appearance and screen scale.
  private func drawSymbol() {
    let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
      .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    guard
      let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration)
    else { return }
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      symbolLayer.contents = image.layerContents(forContentsScale: scale)
      symbolLayer.contentsScale = scale
      symbolLayer.bounds = CGRect(origin: .zero, size: image.size)
      CATransaction.commit()
    }
  }

  private func updateAnimation() {
    let visible = window?.occlusionState.contains(.visible) ?? false
    if visible, symbolLayer.animation(forKey: "turn") == nil {
      let turn = CABasicAnimation(keyPath: "transform.rotation.z")
      turn.fromValue = 0
      turn.toValue = -2 * Double.pi
      turn.duration = 1
      turn.repeatCount = .infinity
      turn.isRemovedOnCompletion = false
      symbolLayer.add(turn, forKey: "turn")
    } else if !visible {
      symbolLayer.removeAnimation(forKey: "turn")
    }
  }
}

/// The agent's logo, in its brand colours where the icon pack has them (PRD v1.336), else in one colour like the text;
/// the shell uses an SF Symbol.
struct AgentMark: View {
  let agent: AgentMarkKind
  var size: CGFloat = 16

  var body: some View {
    Group {
      switch agent {
      case .claude: Image("Agents/claude").resizable()
      case .codex: Image("Agents/codex").resizable()
      case .gemini: Image("Agents/gemini").resizable()
      // The logo from the catalog, which picks Kimi's dark variant by the view's colour scheme; the menus' initial for
      // an agent without one.
      case .other(let agent):
        if NSImage(named: "Agents/\(agent.rawValue)") != nil {
          Image("Agents/\(agent.rawValue)").resizable()
        } else {
          Image(nsImage: PopUpImage.agent(agent).image ?? NSImage()).renderingMode(.template).resizable()
        }
      case .shell: Image(systemName: "apple.terminal").font(.system(size: size * 0.8125)).imageScale(.small)
      }
    }
    .foregroundStyle(.primary)
    .frame(width: size, height: size)
  }
}
