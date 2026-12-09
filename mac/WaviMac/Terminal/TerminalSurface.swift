// The terminal engine behind a CLI session: SwiftTerm's TerminalView (MIT, THIRD_PARTY_NOTICES.md) in SwiftUI. The
// only file that knows the engine, so swapping it stays one file. Like src/renderer/terminal/xterm-surface.ts: SF Mono
// 13 with PingFang SC after it (CJK takes two cells), 10 000 lines of scrollback, colours from the system palette in
// light and dark; output is acknowledged once fed (flow control), and a session's view lives as long as the app, so its
// scrollback survives switching sessions.
import AppKit
import SwiftTerm
import SwiftUI
import WaviCore
import WaviKit

struct TerminalSurface: NSViewRepresentable {
  let terminal: DaemonTerminal
  let request: HostSpawnRequest
  let held: Bool

  func makeNSView(context: Context) -> NSView {
    let engine = EngineView.view(for: terminal, request: request, held: held)
    // SwiftUI sizes the container; the engine view moves between containers when sessions switch.
    let container = Container()
    engine.removeFromSuperview()
    container.addSubview(engine)
    container.resizeSubviews(withOldSize: .zero)
    return container
  }

  func updateNSView(_ container: NSView, context: Context) {}

  static func dismantleNSView(_ container: NSView, coordinator: ()) {
    for case let engine as EngineView in container.subviews { engine.removeFromSuperview() }
  }
}

/// Holds the engine at its top edge, as tall as the rows that fit: SwiftTerm lays rows out from the bottom, so the
/// part of a row left over would otherwise show above the first line.
private final class Container: NSView {
  override func resizeSubviews(withOldSize oldSize: NSSize) {
    for case let engine as EngineView in subviews {
      let height = engine.wholeRows(of: bounds.height)
      engine.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }
  }
}

/// SwiftTerm's view bound to one daemon session.
@MainActor
private final class EngineView: TerminalView {
  private static var views: [String: EngineView] = [:]

  static func view(for terminal: DaemonTerminal, request: HostSpawnRequest, held: Bool) -> EngineView {
    if let view = views[terminal.id] { return view }
    let view = EngineView(terminal: terminal, request: request, held: held)
    views[terminal.id] = view
    return view
  }

  private let session: DaemonTerminal
  private var request: HostSpawnRequest
  private let held: Bool

  private init(terminal: DaemonTerminal, request: HostSpawnRequest, held: Bool) {
    session = terminal
    self.request = request
    self.held = held
    super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600), font: Self.font)
    terminalDelegate = self
    optionAsMetaKey = false
    getTerminal().changeHistorySize(10_000)
    applyColors()
    terminal.onOutput = { [weak self] text in
      guard let self else { return }
      feed(text: text)
      session.parsed(text.utf16.count)
    }
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  /// SF Mono 13, PingFang SC next for CJK (src/renderer/terminal/appearance.ts keeps a CJK family in every stack).
  private static let font: NSFont = {
    let base = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let cascade = base.fontDescriptor.addingAttributes([
      .cascadeList: [NSFontDescriptor(name: "PingFang SC", size: 13)]
    ])
    return NSFont(descriptor: cascade, size: 13) ?? base
  }()

  /// The largest height up to `height` that is a whole number of rows.
  func wholeRows(of height: CGFloat) -> CGFloat {
    let rows = getTerminal().rows
    let row = rows > 0 ? getOptimalFrameSize().height / CGFloat(rows) : 0
    return row > 0 ? (height / row).rounded(.down) * row : height
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      session.setVisible(false)
      return
    }
    session.setVisible(true)
    window?.makeFirstResponder(self)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    // Started once the view has its real size, so the shell sees the right columns and rows from its first line.
    guard session.state == .idle, newSize.width > 50, newSize.height > 30 else { return }
    let terminal = getTerminal()
    request.cols = terminal.cols
    request.rows = terminal.rows
    session.start(request, held: held)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyColors()
  }

  /// Foreground, background, caret and the 16 ANSI colours from the system palette of the current appearance.
  private func applyColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .white
      nativeBackgroundColor = background
      nativeForegroundColor = Self.blend(.labelColor, over: background)
      caretColor = .controlAccentColor
      let dim = Self.blend(.secondaryLabelColor, over: background)
      let ansi: [NSColor] = [
        Self.blend(.labelColor, over: background), .systemRed, .systemGreen, .systemOrange, .systemBlue,
        .systemPurple, .systemCyan, dim,
        dim, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPink, .systemTeal,
        Self.blend(.tertiaryLabelColor, over: background),
      ]
      installColors(ansi.map(Self.terminalColor))
    }
    needsDisplay = true
  }

  /// A label colour (black or white at some alpha) as the solid colour it shows over `background`.
  private static func blend(_ color: NSColor, over background: NSColor) -> NSColor {
    guard let top = color.usingColorSpace(.sRGB) else { return color }
    let a = top.alphaComponent
    return NSColor(
      srgbRed: top.redComponent * a + background.redComponent * (1 - a),
      green: top.greenComponent * a + background.greenComponent * (1 - a),
      blue: top.blueComponent * a + background.blueComponent * (1 - a), alpha: 1)
  }

  private static func terminalColor(_ color: NSColor) -> SwiftTerm.Color {
    let c = color.usingColorSpace(.sRGB) ?? .black
    func unit(_ v: CGFloat) -> UInt16 { UInt16(max(0, min(1, v)) * 65535) }
    return SwiftTerm.Color(red: unit(c.redComponent), green: unit(c.greenComponent), blue: unit(c.blueComponent))
  }
}

// SwiftTerm calls its delegate from the view, on the main thread; its protocol predates Swift concurrency.
extension EngineView: @preconcurrency TerminalViewDelegate {
  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    session.write(String(decoding: data, as: UTF8.self))
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    session.resize(cols: newCols, rows: newRows)
  }

  func setTerminalTitle(source: TerminalView, title: String) {}

  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

  func scrolled(source: TerminalView, position: Double) {}

  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    guard let url = URL(string: link), ["http", "https", "file"].contains(url.scheme ?? "") else { return }
    NSWorkspace.shared.open(url)
  }

  func bell(source: TerminalView) { NSSound.beep() }

  func clipboardCopy(source: TerminalView, content: Data) {
    guard let text = String(data: content, encoding: .utf8) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
