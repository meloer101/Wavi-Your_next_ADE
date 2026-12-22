// The toolbar's git ⌄ menu (Figma 150A) on the … column's surface (ToolbarPanelSurface): rows with an SF
// Symbol, the label and a shortcut or ↑N / ↓N, groups split by a hairline, a row that cannot run greyed with why as its
// tooltip.
// It opens on the toolbar's bottom edge, on the button's leading edge or, at the window's trailing edge, its trailing
// one (WaviKit's MenuPlacement). It behaves like a system menu without taking the keyboard from the window: ↑ / ↓
// move (skipping greyed rows, wrapping), ⏎ or space runs the highlighted row, a row's own shortcut runs it, Esc, a
// click outside (swallowed, as a menu does), the window losing the keyboard, resizing or the app going to the
// background close it.
import AppKit
import SwiftUI
import WaviKit

/// A row's own keys: drawn on its trailing side and run while the menu is open.
struct GlassMenuKeys: Equatable {
  let key: String
  let modifiers: NSEvent.ModifierFlags

  var text: String {
    let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + key.uppercased()
  }

  func matches(_ event: NSEvent) -> Bool {
    let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    return event.modifierFlags.intersection(relevant) == modifiers
      && event.charactersIgnoringModifiers?.lowercased() == key.lowercased()
  }
}

struct GlassMenuItem: Identifiable {
  let id: String
  let title: String
  let symbol: String
  var keys: GlassMenuKeys? = nil
  /// ↑2 / ↓3, in the tertiary colour where a shortcut would go.
  var count: String? = nil
  var enabled = true
  /// Why the row cannot run, as its tooltip.
  var help: String? = nil
  let action: () -> Void
}

@MainActor
@Observable
final class GlassMenuModel {
  let groups: [[GlassMenuItem]]
  /// The rows in order, for ↑ / ↓ and the clicks.
  let rows: [GlassMenuItem]
  var highlighted: Int?
  /// Runs a row: closes the menu, then does what the row says.
  var run: (Int) -> Void = { _ in }

  init(_ groups: [[GlassMenuItem]]) {
    self.groups = groups.filter { !$0.isEmpty }
    rows = self.groups.flatMap { $0 }
  }

  /// The row under a point measured from the menu's top-left: the same metrics the view lays out with.
  func row(at point: CGPoint) -> Int? {
    var y = GlassMenu.padding
    var index = 0
    for (group, rows) in groups.enumerated() {
      if group > 0 { y += GlassMenu.separator }
      for _ in rows {
        if point.y >= y && point.y < y + GlassMenu.rowHeight { return index }
        y += GlassMenu.rowHeight
        index += 1
      }
    }
    return nil
  }
}

@MainActor
final class GlassMenu {
  static let padding: CGFloat = 5
  static let rowHeight: CGFloat = 24
  static let separator: CGFloat = 11
  static let radius: CGFloat = 13

  /// The menu on screen; one at a time.
  private(set) static var shown: GlassMenu?

  let model: GlassMenuModel
  private let panel: NSPanel
  private weak var parent: NSWindow?
  private var monitor: Any?
  private var observers: [NSObjectProtocol] = []

  /// Opens `groups` under the toolbar item that holds `anchor`; with the item in the toolbar's » overflow (no anchor
  /// in a window), under the key window's toolbar at its trailing edge.
  static func show(_ groups: [[GlassMenuItem]], from anchor: NSView?) {
    close()
    guard let window = anchor?.window ?? NSApp.keyWindow else { return }
    let menu = GlassMenu(groups, parent: window)
    shown = menu
    menu.open(from: anchor?.window === window ? anchor : nil)
  }

  static func close() {
    shown?.teardown()
    shown = nil
  }

  private init(_ groups: [[GlassMenuItem]], parent: NSWindow) {
    model = GlassMenuModel(groups)
    self.parent = parent
    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // No window shadow: AppKit draws it on the window's square frame; the rim is the menu's edge.
    panel.hasShadow = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.appearance = parent.effectiveAppearance
  }

  private func open(from anchor: NSView?) {
    guard let window = parent else { return }
    model.run = { [weak self] index in self?.run(index) }
    let content = GlassMenuContentView(model: model)
    let size = content.fittingSize
    // The toolbar item's whole view (as wide as its glass), not the label inside it.
    let item = anchor.map { anchor in
      window.toolbar?.items.lazy.compactMap(\.view).first { anchor.isDescendant(of: $0) } ?? anchor
    }
    // In the » overflow: the toolbar's trailing end, on its middle line.
    let edge = CGRect(
      x: window.frame.width - MenuPlacement.margin, y: window.frame.height - MenuPlacement.toolbarHalfHeight,
      width: 0, height: 0)
    let frame = MenuPlacement.frame(
      anchor: item.map { $0.convert($0.bounds, to: nil) } ?? edge, size: size, windowWidth: window.frame.width)
    panel.contentView = content
    panel.setFrame(window.convertToScreen(frame), display: false)
    window.addChildWindow(panel, ordered: .above)
    panel.orderFront(nil)
    watch(window)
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
        MainActor.assumeIsolated { GlassMenu.close() }
      }
    }
  }

  /// Keys go to the menu while it is open; a click outside closes it and goes no further.
  private func consumes(_ event: NSEvent) -> Bool {
    switch event.type {
    case .keyDown:
      key(event)
      return true
    default:
      if event.window === panel { return false }
      GlassMenu.close()
      return true
    }
  }

  private func key(_ event: NSEvent) {
    switch event.keyCode {
    case 53: GlassMenu.close()
    case 125, 126:
      model.highlighted = MenuPlacement.step(
        from: model.highlighted, by: event.keyCode == 125 ? 1 : -1, enabled: model.rows.map(\.enabled))
    case 36, 76, 49:
      if let index = model.highlighted { run(index) }
    default:
      if let index = model.rows.firstIndex(where: { $0.enabled && $0.keys?.matches(event) == true }) { run(index) }
    }
  }

  private func run(_ index: Int) {
    guard model.rows.indices.contains(index), model.rows[index].enabled else { return }
    let action = model.rows[index].action
    GlassMenu.close()
    action()
  }

  #if DEBUG
    /// The panel's frame in `window`'s coordinates (GlassMenuCheck).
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

/// The panel's view: it takes the clicks and the pointer itself (a non-activating panel never becomes key, so it
/// tracks always and takes the first click), and draws the rows through SwiftUI.
private final class GlassMenuContentView: NSView {
  private let model: GlassMenuModel
  private let host: NSHostingView<GlassMenuView>
  /// The row the button went down on: it runs on the button going up over the same row, as a menu row does.
  private var pressed: Int?

  init(model: GlassMenuModel) {
    self.model = model
    host = NSHostingView(rootView: GlassMenuView(model: model))
    super.init(frame: .zero)
    let size = host.fittingSize
    setFrameSize(size)
    host.frame = bounds
    host.autoresizingMask = [.width, .height]
    addSubview(host)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override var fittingSize: NSSize { host.fittingSize }
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  private func row(_ event: NSEvent) -> Int? {
    model.row(at: convert(event.locationInWindow, from: nil))
  }

  /// Hovering highlights an enabled row; a greyed one shows why as the tooltip.
  private func hover(_ event: NSEvent?) {
    let index = event.flatMap(row)
    let item = index.map { model.rows[$0] }
    model.highlighted = item?.enabled == true ? index : nil
    toolTip = item?.enabled == false ? item?.help : nil
  }

  override func mouseMoved(with event: NSEvent) { hover(event) }
  override func mouseDragged(with event: NSEvent) { hover(event) }
  override func mouseExited(with event: NSEvent) { hover(nil) }
  override func mouseDown(with event: NSEvent) { pressed = row(event) }
  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    if let index = row(event), index == pressed { model.run(index) }
  }
}

private struct GlassMenuView: View {
  let model: GlassMenuModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(model.groups.enumerated()), id: \.offset) { group, rows in
        if group > 0 {
          Rectangle()
            .fill(.separator)
            .frame(height: 1)
            .padding(.horizontal, 12)
            .padding(.vertical, (GlassMenu.separator - 1) / 2)
        }
        ForEach(rows) { item in
          let index = model.rows.firstIndex { $0.id == item.id }
          GlassMenuRow(item: item, highlighted: index != nil && index == model.highlighted) {
            if let index { model.run(index) }
          }
        }
      }
    }
    .padding(.vertical, GlassMenu.padding)
    .frame(minWidth: 180, alignment: .leading)
    .fixedSize()
    .background(Color(nsColor: ToolbarPanelSurface.fill), in: .rect(cornerRadius: GlassMenu.radius))
    .overlay {
      RoundedRectangle(cornerRadius: GlassMenu.radius)
        .strokeBorder(Color(nsColor: ToolbarPanelSurface.rim), lineWidth: 0.5)
    }
    .accessibilityElement(children: .contain)
  }
}

private struct GlassMenuRow: View {
  let item: GlassMenuItem
  let highlighted: Bool
  /// VoiceOver's press.
  let press: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: item.symbol)
        .frame(width: 16)
      Text(verbatim: item.title)
      Spacer(minLength: 24)
      if let keys = item.keys {
        Text(verbatim: keys.text)
          .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
      } else if let count = item.count {
        Text(verbatim: count)
          .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.tertiary))
      }
    }
    .font(.system(size: 13))
    .foregroundStyle(
      highlighted
        ? AnyShapeStyle(.white) : item.enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
    )
    .padding(.horizontal, 7)
    .frame(height: GlassMenu.rowHeight)
    .background {
      if highlighted { RoundedRectangle(cornerRadius: 8).fill(Color.accentColor) }
    }
    .padding(.horizontal, GlassMenu.padding)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: item.title))
    .accessibilityHint(item.help.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { press() }
    .disabled(!item.enabled)
  }
}
