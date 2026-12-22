// The toolbar's … column (PRD v1.350 / v1.353, Figma 156A / 156D): a click on … lays a capsule over the button, the
// same size, in a child panel of the window, and the capsule springs down from it over the content: the six right-panel
// views, the paperclip and 移到新窗口, coming in top to bottom, each from a small blurred point, while the dots at the
// top turn upright with a bounce. … again, any icon, a click elsewhere or Esc closes it back onto the button. Going down,
// it covers none of the toolbar's items.
import AppKit
import SwiftUI
import WaviKit

/// One icon of the column.
struct MoreBarSlot {
  let title: String
  /// The tooltip, when it says more than the title.
  var help: String?
  let symbol: String
  /// Its panel view is the one open.
  var tinted = false
  var enabled = true
  let action: () -> Void
}

@MainActor
@Observable
final class MoreBarModel {
  /// The icons, under … at the top.
  let slots: [MoreBarSlot]
  let width: CGFloat
  let closedHeight: CGFloat
  var open = false
  var hovered: Int?

  init(slots: [MoreBarSlot], width: CGFloat, closedHeight: CGFloat) {
    self.slots = slots
    self.width = width
    self.closedHeight = closedHeight
  }

  var openHeight: CGFloat { CGFloat(slots.count + 1) * MoreBar.slot + 2 * MoreBar.inset }
  var height: CGFloat { open ? openHeight : closedHeight }
}

@MainActor
final class MoreBar {
  static let slot: CGFloat = 32
  static let inset: CGFloat = 2

  /// The column on screen; one at a time.
  private(set) static var shown: MoreBar?

  let model: MoreBarModel
  private let panel: NSPanel
  private weak var parent: NSWindow?
  private var monitor: Any?
  private var observers: [NSObjectProtocol] = []
  private var closing = false

  private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Opens the column down from the toolbar item that holds `anchor`; with the item in the toolbar's » overflow (no anchor in a
  /// window), at the key window's toolbar's trailing edge.
  static func show(_ slots: [MoreBarSlot], from anchor: NSView?) {
    shown?.teardown()
    shown = nil
    guard let window = anchor?.window ?? NSApp.keyWindow else { return }
    let item = anchor.flatMap { anchor in
      window.toolbar?.items.lazy.compactMap(\.view).first { anchor.isDescendant(of: $0) }
    }
    let bar = MoreBar(slots, parent: window, over: item.map { $0.convert($0.bounds, to: nil) } ?? edge(of: window))
    shown = bar
    bar.open()
  }

  /// Closes the column onto the button, animated unless `now`.
  static func close(now: Bool = false) {
    guard let bar = shown, now || !bar.closing else { return }
    bar.closing = true
    if now || reduceMotion {
      bar.teardown()
      if shown === bar { shown = nil }
      return
    }
    withAnimation(.smooth(duration: 0.3)) { bar.model.open = false }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
      bar.teardown()
      if shown === bar { shown = nil }
    }
  }

  /// A … button's place at the trailing end of the toolbar, for one in the » overflow.
  private static func edge(of window: NSWindow) -> CGRect {
    let size: CGFloat = 36
    return CGRect(
      x: window.frame.width - MenuPlacement.margin - size,
      y: window.frame.height - MenuPlacement.toolbarHalfHeight - size / 2, width: size, height: size)
  }

  private init(_ slots: [MoreBarSlot], parent: NSWindow, over button: CGRect) {
    model = MoreBarModel(slots: slots, width: button.width, closedHeight: button.height)
    self.parent = parent
    panel = MoreBarPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.appearance = parent.effectiveAppearance
    let height = model.openHeight
    // Just the open capsule, hanging from the button's top: nothing beside it takes a click meant for the window.
    let frame = CGRect(x: button.minX, y: button.maxY - height, width: button.width, height: height)
    panel.contentView = MoreBarContentView(model: model, size: frame.size)
    panel.setFrame(parent.convertToScreen(frame), display: false)
  }

  private func open() {
    guard let window = parent else { return }
    window.addChildWindow(panel, ordered: .above)
    panel.orderFront(nil)
    watch(window)
    // A turn later, so the capsule is drawn at the button's size first and springs out from there.
    DispatchQueue.main.async { [self, model] in
      guard !closing else { return }
      withAnimation(MoreBar.reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.45)) { model.open = true }
    }
  }

  private func watch(_ window: NSWindow) {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) {
      [weak self] event in
      guard let self else { return event }
      nonisolated(unsafe) let event = event
      return MainActor.assumeIsolated { self.consumes(event) } ? nil : event
    }
    let center = NotificationCenter.default
    let closing: [(NSNotification.Name, AnyObject?)] = [
      (NSWindow.didResignKeyNotification, window), (NSWindow.willCloseNotification, window),
      (NSWindow.didResizeNotification, window), (NSWindow.didMiniaturizeNotification, window),
      (NSApplication.didResignActiveNotification, NSApp),
    ]
    observers = closing.map { name, object in
      center.addObserver(forName: name, object: object, queue: .main) { _ in
        MainActor.assumeIsolated { MoreBar.close(now: true) }
      }
    }
  }

  /// Esc closes the column; other keys go on. A click outside closes it and still does what it was for.
  private func consumes(_ event: NSEvent) -> Bool {
    if event.type == .keyDown {
      guard event.keyCode == 53 else { return false }
      MoreBar.close()
      return true
    }
    if event.window !== panel { MoreBar.close() }
    return false
  }

  /// Runs the slot at `index`: … closes the column, an icon closes it and does its action.
  func run(_ index: Int) {
    guard !closing else { return }
    guard model.slots.indices.contains(index) else {
      MoreBar.close()
      return
    }
    let slot = model.slots[index]
    guard slot.enabled else { return }
    MoreBar.close()
    slot.action()
  }

  #if DEBUG
    /// The panel's frame in `window`'s coordinates (snapshots).
    func frame(in window: NSWindow) -> CGRect { window.convertFromScreen(panel.frame) }
  #endif

  private func teardown() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    parent?.removeChildWindow(panel)
    panel.orderOut(nil)
  }
}

/// The column's panel, kept where it is put: AppKit moves a window that reaches into the menu bar's band down below it,
/// and in full screen on a display without a notch the toolbar, and the column's top on the button, sit in that band.
private final class MoreBarPanel: NSPanel {
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The panel's view: it takes the clicks and the pointer itself (a non-activating panel never becomes key, so it tracks
/// always and takes the first click), and draws the capsule through SwiftUI. … (slot `count`) sits at the top inset and
/// slot `index` `index + 1` slots below it.
private final class MoreBarContentView: NSView {
  private let model: MoreBarModel
  private let host: NSHostingView<MoreBarView>
  /// The slot the button went down on: it runs on the button going up over the same slot.
  private var pressed: Int?

  init(model: MoreBarModel, size: CGSize) {
    self.model = model
    host = NSHostingView(rootView: MoreBarView(model: model))
    super.init(frame: CGRect(origin: .zero, size: size))
    host.frame = bounds
    host.autoresizingMask = [.width, .height]
    addSubview(host)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  /// The slot under the pointer: an icon's index, the icons' count for …, nil outside the capsule.
  private func slot(_ event: NSEvent) -> Int? {
    let point = convert(event.locationInWindow, from: nil)
    let y = point.y - MoreBar.inset
    guard bounds.contains(point), y <= model.height - MoreBar.inset else { return nil }
    let count = model.slots.count
    let row = Int(max(0, y) / MoreBar.slot)
    if row == 0 { return count }
    return model.open && row <= count ? row - 1 : nil
  }

  private func hover(_ event: NSEvent?) {
    let index = event.flatMap(slot)
    model.hovered = index
    let slot = index.flatMap { model.slots.indices.contains($0) ? model.slots[$0] : nil }
    toolTip = slot.map { $0.help ?? $0.title } ?? (index == nil ? nil : String(ui: "更多"))
  }

  override func mouseMoved(with event: NSEvent) { hover(event) }
  override func mouseDragged(with event: NSEvent) { hover(event) }
  override func mouseExited(with event: NSEvent) { hover(nil) }
  /// A click below the capsule while it is still opening or closing closes the column.
  override func mouseDown(with event: NSEvent) {
    pressed = slot(event)
    if pressed == nil { MoreBar.close() }
  }
  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    if let index = slot(event), index == pressed { MoreBar.shown?.run(index) }
  }
}

/// The surface of what opens from the toolbar in a child panel: the … column and the git ⌄ menu (GlassMenu.swift).
enum ToolbarPanelSurface {
  /// The toolbar's glass capsules as drawn over the window (measured in a snapshot: #FDFDFD on white, #1B1B1B on the
  /// dark content). Glass in a child panel has nothing of the toolbar behind it and draws a grey of its own.
  static let fill = NSColor.dynamic(
    light: NSColor(srgbRed: 0xFD / 255, green: 0xFD / 255, blue: 0xFD / 255, alpha: 1),
    dark: NSColor(srgbRed: 0x1B / 255, green: 0x1B / 255, blue: 0x1B / 255, alpha: 1))
  static let rim = NSColor.dynamic(
    light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.12))
}

private struct MoreBarView: View {
  let model: MoreBarModel

  var body: some View {
    VStack(spacing: 0) {
      SlotIcon(symbol: "ellipsis", hovered: model.hovered == model.slots.count)
        .rotationEffect(.degrees(model.open ? 90 : 0))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("更多"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { MoreBar.close() }
      if model.open {
        ForEach(model.slots.indices, id: \.self) { index in
          let slot = model.slots[index]
          SlotIcon(symbol: slot.symbol, hovered: model.hovered == index)
            .foregroundStyle(
              !slot.enabled ? AnyShapeStyle(.tertiary) : slot.tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: slot.title))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { MoreBar.shown?.run(index) }
            .disabled(!slot.enabled)
            .transition(entrance(index))
        }
      }
    }
    .font(.system(size: 13, weight: .medium))
    .padding(.vertical, MoreBar.inset)
    .frame(width: model.width, height: model.height, alignment: .top)
    .background(Capsule().fill(Color(nsColor: ToolbarPanelSurface.fill)))
    .clipShape(.capsule)
    .overlay(Capsule().strokeBorder(Color(nsColor: ToolbarPanelSurface.rim), lineWidth: 0.5))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .accessibilityElement(children: .contain)
  }

  /// Coming in: from a small blurred point, the icon nearest … first; going: a quick fade, bottom to top.
  private func entrance(_ index: Int) -> AnyTransition {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .identity }
    let fromBottom = model.slots.count - 1 - index
    return .asymmetric(
      insertion: .modifier(active: Bloom(shown: false), identity: Bloom(shown: true))
        .animation(.spring(duration: 0.46, bounce: 0.5).delay(0.06 + 0.032 * Double(index))),
      removal: .opacity.animation(.easeOut(duration: 0.12).delay(0.014 * Double(fromBottom))))
  }
}

private struct SlotIcon: View {
  let symbol: String
  let hovered: Bool

  var body: some View {
    Image(systemName: symbol)
      .frame(width: MoreBar.slot, height: MoreBar.slot)
      .background {
        if hovered { Circle().fill(.quaternary) }
      }
  }
}

/// An icon of the column on its way in: shrunk, blurred and clear.
private struct Bloom: ViewModifier {
  let shown: Bool

  func body(content: Content) -> some View {
    content
      .scaleEffect(shown ? 1 : 0.4)
      .blur(radius: shown ? 0 : 4)
      .opacity(shown ? 1 : 0)
  }
}
