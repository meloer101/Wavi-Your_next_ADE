// The card beside a row of the right panel (PRD F17 v1.302 / v1.310, Figma 146A / 146B; Electron reference
// src/renderer/gui/HoverCard.tsx): resting on a row opens its card after 350 ms; while one is open, moving to another
// row swaps it at once; leaving the row and the card closes it after 150 ms. One card at a time, drawn in a borderless
// panel left of the right panel (its right edge 8 pt from the panel, its first line level with the row's middle), or
// under the row when there is no room there. The card takes clicks (copy buttons, a session row, a file).
import AppKit
import SwiftUI

@MainActor
@Observable
final class HoverCards {
  static let openMs = 350
  static let closeMs = 150
  /// Room kept to the screen's edges, and the gap to the panel and under the row (HoverCard.tsx EDGE / BESIDE_GAP / GAP).
  static let edge: CGFloat = 8
  static let besideGap: CGFloat = 8
  static let gap: CGFloat = 4
  /// From the card's top to the middle of its first line (12 padding + half a 17-high line).
  static let firstLineMiddle: CGFloat = 20

  /// The key of the card shown (`commit:<hash>`, `branch:<name>`, `worktree:<path>`).
  private(set) var shown: String?

  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var panel: HoverCardPanel?
  @ObservationIgnored private var resign: (any NSObjectProtocol)?
  /// The row and the side the shown card is placed by, for `refit`.
  @ObservationIgnored private weak var anchor: NSView?
  @ObservationIgnored private weak var side: NSView?

  /// The pointer rests on a row: its card opens after the delay, or at once while another card is open.
  func enter(_ key: String, anchor: NSView?, side: NSView?, content: @escaping () -> AnyView) {
    timer?.cancel()
    let open = { [weak self] in self?.show(key, anchor: anchor, side: side, content: content()) }
    if shown != nil {
      open()
      return
    }
    timer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Self.openMs))
      guard !Task.isCancelled, self != nil else { return }
      open()
    }
  }

  /// The pointer left a row or the card.
  func leave() {
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Self.closeMs))
      guard !Task.isCancelled else { return }
      self?.close()
    }
  }

  /// The card's own hover keeps it open.
  func cardHover(_ inside: Bool) {
    if inside { timer?.cancel() } else { leave() }
  }

  /// Takes the card away with its panel and the app observer: nothing stays on the window once the card is gone
  /// (each list owns its own HoverCards, and the inspector rebuilds its lists).
  func close() {
    timer?.cancel()
    shown = nil
    if let panel {
      panel.parent?.removeChildWindow(panel)
      panel.orderOut(nil)
    }
    panel = nil
    if let resign { NotificationCenter.default.removeObserver(resign) }
    resign = nil
  }

  /// The shown card's content changed size (it read what it shows after it opened): measured and placed again.
  func refit() {
    guard shown != nil, let panel, let anchor else { return }
    panel.fit()
    place(panel, anchor: anchor, side: side)
  }

  /// Closes the card of `key` (its row left the list).
  func close(_ key: String) {
    if shown == key { close() }
  }

  private func show(_ key: String, anchor: NSView?, side: NSView?, content: AnyView) {
    guard let anchor, let window = anchor.window else { return }
    let panel = panel ?? HoverCardPanel()
    self.panel = panel
    if resign == nil {
      resign = NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.close() }
      }
    }
    let card = content.onHover { [weak self] inside in self?.cardHover(inside) }
    panel.show(AnyView(card), parent: window)
    self.anchor = anchor
    self.side = side
    place(panel, anchor: anchor, side: side)
    panel.orderFront(nil)
    shown = key
  }

  private func place(_ panel: HoverCardPanel, anchor: NSView, side: NSView?) {
    guard let window = anchor.window else { return }
    let size = panel.contentSize
    let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    var origin: CGPoint
    let sideRect = side.flatMap { $0.window === window ? window.convertToScreen($0.convert($0.bounds, to: nil)) : nil }
    if let sideRect, sideRect.minX - Self.besideGap - size.width >= screen.minX + Self.edge {
      let top = row.midY + Self.firstLineMiddle
      origin = CGPoint(x: sideRect.minX - Self.besideGap - size.width, y: top - size.height)
    } else {
      let below = row.minY - Self.gap - size.height
      origin = CGPoint(x: row.minX, y: below >= screen.minY + Self.edge ? below : row.maxY + Self.gap)
    }
    origin.x = min(max(origin.x, screen.minX + Self.edge), screen.maxX - Self.edge - size.width)
    origin.y = min(max(origin.y, screen.minY + Self.edge), screen.maxY - Self.edge - size.height)
    panel.setFrameOrigin(origin)
  }
}

/// The borderless, non-activating panel the card is drawn in: it floats over its window and never takes key.
private final class HoverCardPanel: NSPanel {
  private let host = NSHostingView(rootView: AnyView(EmptyView()))

  init() {
    super.init(
      contentRect: CGRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true  // shadow: the card's opaque rounded fill (12 pt corners)
    level = .floating
    hidesOnDeactivate = true
    isReleasedWhenClosed = false
    collectionBehavior = [.transient, .ignoresCycle]
    contentView = host
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  var contentSize: CGSize { frame.size }

  func fit() {
    host.layoutSubtreeIfNeeded()
    setContentSize(host.fittingSize)
  }

  func show(_ view: AnyView, parent: NSWindow) {
    host.rootView = view
    fit()
    appearance = parent.effectiveAppearance
    if self.parent !== parent {
      self.parent?.removeChildWindow(self)
      parent.addChildWindow(self, ordered: .above)
    }
  }
}

/// The card's frame (Figma 146A / 146B): 360 wide, 12 inside, radius 12, the window's background with a hairline.
struct HoverCardFrame<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 8) { content }
      .font(.system(size: 12))
      .padding(12)
      .frame(width: 360, alignment: .leading)
      .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5))
  }
}

/// A hairline across the card.
struct CardHairline: View {
  var body: some View {
    Rectangle().fill(.separator).frame(height: 0.5)
  }
}

/// The copy button of a card: a small doc glyph; copied, a check for a moment.
struct CardCopyButton: View {
  let text: String
  var help: LocalizedStringKey = "复制"
  @State private var copied = false

  var body: some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copied = true
      Task {
        try? await Task.sleep(for: .seconds(1.2))
        copied = false
      }
    } label: {
      Image(systemName: copied ? "checkmark" : "doc.on.doc")
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .frame(width: 14, height: 14)
    }
    .buttonStyle(.stateIcon)
    .help(Text(help))
    .accessibilityLabel(Text(help))
  }
}
