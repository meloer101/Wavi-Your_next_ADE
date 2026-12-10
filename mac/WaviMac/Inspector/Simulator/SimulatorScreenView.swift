// The simulator's screen in the iOS 模拟器 view (Figma 138M / 76C; src/renderer/panels/simulator/SimulatorScreen.tsx):
// the newest JPEG from the feed, decoded off the main actor, fitted and centred 12 pt inside the view, its corners
// rounded to 13.7 % of its shorter side inside a dark bezel (Figma 138M), turned as the device is. Before a frame (正在启
// 动, a failure) the same shape is drawn empty. Mouse down / drag / up are touches, the scroll wheel scrolls, and keys go
// to the device while the screen is first responder (⌘ combinations stay the Mac's).
import AppKit
import Carbon.HIToolbox
import ImageIO
import SwiftUI
import WaviKit

struct SimulatorScreenView: NSViewRepresentable {
  let model: SimulatorPanelModel
  let orientation: SimOrientation
  let live: Bool
  /// The model's show count: a new one means a fresh frame stream.
  let shows: Int
  let label: String

  func makeNSView(context: Context) -> SimulatorScreenNSView { SimulatorScreenNSView(model: model) }

  func updateNSView(_ view: SimulatorScreenNSView, context: Context) {
    view.setAccessibilityLabel(label)
    view.orientation = orientation
    view.live = live
    if view.followed != shows { view.follow(model.feed.frames, show: shows) }
  }

  static func dismantleNSView(_ view: SimulatorScreenNSView, coordinator: ()) { view.stop() }
}

final class SimulatorScreenNSView: NSView {
  /// Space kept around the screen, as Electron's INSET.
  static let inset = 12.0
  /// The placeholder's shape before a frame says the real one (iPhone 17 Pro).
  static let placeholderSize = SimSize(width: 1206, height: 2622)
  /// The bezel's width as a share of the screen's shorter side (Figma 138M: 8 around a 234-wide screen).
  static let bezelRatio = 8.0 / 234

  private weak var model: SimulatorPanelModel?
  var orientation = SimOrientation.portrait {
    didSet { if orientation != oldValue { needsLayout = true } }
  }
  /// Frames are coming: draw them and take input.
  var live = false {
    didSet {
      guard live != oldValue else { return }
      if !live {
        // A new device or a lost stream: the old picture goes, a finger down lifts, held keys go up.
        liftTouch()
        releaseKeys()
        image = nil
        window?.makeFirstResponder(nil)
      }
      needsLayout = true
    }
  }
  private(set) var image: CGImage?
  /// Frames drawn so far (checks).
  private(set) var framesDrawn = 0
  /// Where the screen was last drawn, for mapping the pointer back to the device; nil while there is no frame.
  private(set) var drawn: (rect: SimRect, input: SimOrientation?)?
  private(set) var followed = -1
  private var frames: Task<Void, Never>?
  private let bezel = CALayer()
  private let screen = CALayer()
  private var down = false
  private var edge = SimEdge.none
  /// The last point sent, in device coordinates: a touch cut short ends there.
  private var last = (x: 0.0, y: 0.0)
  /// Keys sent down: each gets exactly one up.
  private var pressed: Set<Int> = []
  private var observers: [NSObjectProtocol] = []

  init(model: SimulatorPanelModel) {
    self.model = model
    super.init(frame: .zero)
    wantsLayer = true
    screen.masksToBounds = true
    screen.contentsGravity = .resize
    screen.minificationFilter = .trilinear
    layer?.addSublayer(bezel)
    layer?.addSublayer(screen)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { live }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  // MARK: Frames

  /// Reads `stream` (the feed's frames of one show) until it ends or another show replaces it.
  func follow(_ stream: AsyncStream<Data>, show: Int) {
    followed = show
    frames?.cancel()
    frames = Task.detached(priority: .userInitiated) { [weak self] in
      for await jpeg in stream {
        guard let image = Self.decode(jpeg) else { continue }
        await self?.present(image)
      }
    }
  }

  func stop() {
    frames?.cancel()
    frames = nil
    liftTouch()
    releaseKeys()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
  }

  private nonisolated static func decode(_ jpeg: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(
      source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  }

  private func present(_ image: CGImage) {
    self.image = image
    framesDrawn += 1
    place()
  }

  override func layout() {
    super.layout()
    place()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private func place() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let inset = Self.inset
    let box = SimRect(
      x: inset, y: inset, width: max(0, bounds.width - 2 * inset), height: max(0, bounds.height - 2 * inset))
    var rect: SimRect
    var rotation = 0.0
    if live, let image,
      let geometry = Simulator.displayGeometry(
        width: Double(image.width), height: Double(image.height), orientation: orientation)
    {
      rect = Simulator.fitRect(box, geometry.display)
      rotation = geometry.rotation
      drawn = (rect, geometry.inputOrientation)
      screen.contents = image
      screen.backgroundColor = nil
    } else {
      rect = Simulator.fitRect(box, Self.placeholderSize)
      drawn = nil
      screen.contents = nil
      screen.backgroundColor = resolved(.controlBackgroundColor)
    }
    let frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    let side = min(frame.width, frame.height)
    let radius = Simulator.cornerRatio * side
    let width = Self.bezelRatio * side
    bezel.isHidden = frame.isEmpty
    bezel.frame = frame.insetBy(dx: -width, dy: -width)
    bezel.cornerRadius = radius + width
    bezel.backgroundColor = NSColor(white: 0.11, alpha: 1).cgColor
    // The screen layer keeps the raw frame's shape and turns about its centre.
    let sideways = abs(rotation) == 90
    screen.setAffineTransform(.identity)
    screen.bounds = CGRect(
      x: 0, y: 0, width: sideways ? frame.height : frame.width, height: sideways ? frame.width : frame.height)
    screen.position = CGPoint(x: frame.midX, y: frame.midY)
    screen.cornerRadius = radius
    screen.setAffineTransform(CGAffineTransform(rotationAngle: rotation * .pi / 180))
  }

  private func resolved(_ color: NSColor) -> CGColor {
    var cg = color.cgColor
    effectiveAppearance.performAsCurrentDrawingAppearance { cg = color.cgColor }
    return cg
  }

  // MARK: Window

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    guard let window else { return }
    #if DEBUG
      SimulatorPanelCheck.surface = self
    #endif
    // Minimised, hidden or covered by other windows: no frames (Electron's visibilityState).
    let center = NotificationCenter.default
    let names: [(Notification.Name, AnyObject?)] = [
      (NSWindow.didMiniaturizeNotification, window), (NSWindow.didDeminiaturizeNotification, window),
      (NSApplication.didHideNotification, NSApp), (NSApplication.didUnhideNotification, NSApp),
      (NSWindow.didChangeOcclusionStateNotification, window),
    ]
    for (name, object) in names {
      observers.append(
        center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.reportShown() }
        })
    }
    reportShown()
  }

  /// The handler of every notification above: the window counts as shown when it is not minimised, the app is not
  /// hidden and some of the window is visible (occlusionState).
  func reportShown() {
    guard let window else { return }
    var visible = window.occlusionState.contains(.visible)
    #if DEBUG
      // The check decides the occlusion it tests: its window runs in the background, often fully covered.
      if let forced = SimulatorPanelCheck.occlusionVisible { visible = forced }
    #endif
    model?.windowShown(!window.isMiniaturized && !NSApp.isHidden && visible)
  }

  // MARK: Touches and scrolling

  private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

  @discardableResult
  private func touch(_ phase: SimTouchPhase, _ event: NSEvent) -> Bool {
    guard let drawn else { return false }
    let point = local(event)
    guard
      let at = Simulator.normalizedPoint(x: point.x, y: point.y, in: drawn.rect, clamp: phase != .begin)
    else { return false }
    if phase == .begin {
      edge = at.y >= Simulator.homeIndicatorBand ? Simulator.rawBottomEdge(drawn.input) : SimEdge.none
    }
    let raw = Simulator.rawPoint(drawn.input, x: at.x, y: at.y)
    last = raw
    if let touch = SimTouch(phase: phase, x: raw.x, y: raw.y, edge: edge) { model?.touch(touch) }
    return true
  }

  override func mouseDown(with event: NSEvent) {
    guard live else { return super.mouseDown(with: event) }
    window?.makeFirstResponder(self)
    down = touch(.begin, event)
  }

  override func mouseDragged(with event: NSEvent) {
    if down { touch(.move, event) }
  }

  override func mouseUp(with event: NSEvent) {
    guard down else { return }
    down = false
    touch(.end, event)
  }

  /// The view went mid-drag (hidden, another device, the stream lost): the finger lifts where it was.
  private func liftTouch() {
    guard down else { return }
    down = false
    if let touch = SimTouch(phase: .end, x: last.x, y: last.y, edge: edge) { model?.touch(touch) }
  }

  override func scrollWheel(with event: NSEvent) {
    let point = local(event)
    guard live, let drawn, let at = Simulator.normalizedPoint(x: point.x, y: point.y, in: drawn.rect) else {
      return super.scrollWheel(with: event)
    }
    // A wheel without precise deltas moves in lines (16 px, as the TS's DOM_DELTA_LINE); the DOM's deltas are the
    // negated scrolling deltas.
    let line = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
    func clamp(_ value: Double) -> Double { max(-SimScroll.maxDelta, min(SimScroll.maxDelta, value)) }
    let delta = Simulator.rawDelta(
      drawn.input, dx: clamp(-event.scrollingDeltaX * line / drawn.rect.width),
      dy: clamp(-event.scrollingDeltaY * line / drawn.rect.height))
    let anchor = Simulator.rawPoint(drawn.input, x: at.x, y: at.y)
    if let scroll = SimScroll(dx: delta.dx, dy: delta.dy, x: anchor.x, y: anchor.y) { model?.scroll(scroll) }
  }

  // MARK: Keys

  override func keyDown(with event: NSEvent) {
    guard live, let usage = SimulatorKeys.usage(keyCode: event.keyCode), !event.modifierFlags.contains(.command)
    else { return super.keyDown(with: event) }
    if event.isARepeat || pressed.contains(usage) { return }
    pressed.insert(usage)
    model?.key(.down, usage: usage)
  }

  override func keyUp(with event: NSEvent) {
    guard let usage = SimulatorKeys.usage(keyCode: event.keyCode), pressed.remove(usage) != nil else {
      return super.keyUp(with: event)
    }
    model?.key(.up, usage: usage)
  }

  /// Shift, control, option and caps lock arrive here; ⌘ is never sent.
  override func flagsChanged(with event: NSEvent) {
    guard live, let usage = SimulatorKeys.usage(keyCode: event.keyCode),
      !SimulatorKeys.commandKeys.contains(Int(event.keyCode))
    else { return super.flagsChanged(with: event) }
    if Int(event.keyCode) == kVK_CapsLock {
      model?.key(.down, usage: usage)
      model?.key(.up, usage: usage)
    } else if pressed.remove(usage) != nil {
      model?.key(.up, usage: usage)
    } else {
      pressed.insert(usage)
      model?.key(.down, usage: usage)
    }
  }

  override func resignFirstResponder() -> Bool {
    releaseKeys()
    return super.resignFirstResponder()
  }

  private func releaseKeys() {
    for usage in pressed { model?.key(.up, usage: usage) }
    pressed = []
  }
}
