// The terminal engine behind a CLI session: SwiftTerm's TerminalView (MIT, THIRD_PARTY_NOTICES.md) in SwiftUI. The
// only file that knows the engine, so swapping it stays one file. Like src/renderer/terminal/xterm-surface.ts: SF Mono
// 13 with PingFang SC after it (CJK takes two cells), 10 000 lines of scrollback, colours from the system palette in
// light and dark over the session column's background; output is acknowledged once fed (flow control). A session's view
// lives while its process does, so its scrollback survives switching sessions; an ended one goes once it is off screen.
// A session the daemon does not hold paints its last screen from disk before its process starts (the cold path after
// a reboot, session-terminal.ts `start`); one whose process died with the daemon keeps its view, frozen, until 全部恢复
// starts a new process in it (`restart`).
// SwiftTerm 1.11.2 does not draw an input method's marked text; this view does (1.14+ would draw it itself).
import AppKit
import SwiftTerm
import SwiftUI
import WaviCore
import WaviKit

struct TerminalSurface: NSViewRepresentable {
  let terminal: DaemonTerminal
  let request: HostSpawnRequest
  let held: Bool
  /// Whether the terminal takes the keyboard when it comes on screen (the right panel's 终端 tab only when picked).
  var takesFocus = true

  func makeNSView(context: Context) -> NSView {
    let engine = EngineView.view(for: terminal, request: request, held: held)
    engine.takesFocus = takesFocus
    // SwiftUI sizes the container; the engine view moves between containers when sessions switch.
    let container = Container()
    engine.removeFromSuperview()
    container.addSubview(engine)
    container.resizeSubviews(withOldSize: .zero)
    return container
  }

  func updateNSView(_ container: NSView, context: Context) {}

  static func dismantleNSView(_ container: NSView, coordinator: ()) {
    for case let engine as EngineView in container.subviews {
      engine.removeFromSuperview()
      EngineView.forgetIfEnded(engine)
    }
  }
}

/// A session whose process died with the daemon: its view as it was, taking no input, until 全部恢复; nothing when it
/// had none.
struct FrozenTerminal: NSViewRepresentable {
  let session: String

  func makeNSView(context: Context) -> NSView {
    let container = Container()
    if let engine = EngineView.existing(session) {
      engine.removeFromSuperview()
      container.addSubview(engine)
      container.resizeSubviews(withOldSize: .zero)
    }
    return container
  }

  func updateNSView(_ container: NSView, context: Context) {}

  static func dismantleNSView(_ container: NSView, coordinator: ()) {
    for case let engine as EngineView in container.subviews { engine.removeFromSuperview() }
  }
}

/// Holds the engine at its top edge, as tall as the rows that fit: SwiftTerm lays rows out from the bottom, so the
/// part of a row left over would otherwise show above the first line. The engine reaches past the trailing edge by
/// its scroller, which the container clips: SwiftTerm 1.11.2 always shows a legacy scroller and has no setting for it,
/// and 138B has none (the wheel and the trackpad still scroll).
private final class Container: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    clipsToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    for case let engine as EngineView in subviews {
      let height = engine.wholeRows(of: bounds.height)
      engine.frame = NSRect(
        x: 0, y: bounds.height - height, width: bounds.width + EngineView.scrollerWidth, height: height)
    }
  }
}

/// Forgets a closed session's terminal view (its scrollback) for good.
@MainActor
func dropTerminalView(_ id: String) { EngineView.drop(id) }

/// 全部恢复: the session's view, on screen or not, gets the new daemon's process (`EngineView.restart`); false when it
/// has no view.
@MainActor
func restartTerminalView(_ id: String, _ terminal: DaemonTerminal, _ request: HostSpawnRequest) -> Bool {
  guard let view = EngineView.existing(id) else { return false }
  if view.session !== terminal { view.restart(terminal, request: request) }
  return true
}

/// Puts the keyboard in a session's terminal, when it is on screen (a split pane got the keyboard).
@MainActor
func focusTerminalView(_ id: String) { EngineView.focus(id) }

/// ⌘+ / ⌘- / ⌘0 (registry.ts `stepTerminalZoom`): one session's terminal a point bigger or smaller, within the font
/// size setting's limits (settings.ts `LIMITS.fontSize`, 9–28), or back to the base size; the other terminals keep
/// theirs. A view made later for the session starts at its size.
@MainActor
enum TerminalZoom {
  enum Step {
    case bigger, smaller, reset
  }

  /// The terminals' size (P4 makes it the 外观 setting's).
  static let baseSize = 13
  static let limits = 9...28
  private static var steps: [String: Int] = [:]

  static func size(_ id: String) -> Int { baseSize + (steps[id] ?? 0) }

  /// Every terminal back to the base size (the split ended).
  static func resetAll() {
    let ids = Array(steps.keys)
    steps = [:]
    for id in ids { EngineView.existing(id)?.setFontSize(baseSize) }
  }

  /// A closed session's step goes with it.
  static func forget(_ id: String) { steps[id] = nil }

  static func step(_ id: String, _ step: Step) {
    let wanted =
      switch step {
      case .reset: baseSize
      case .bigger: size(id) + 1
      case .smaller: size(id) - 1
      }
    let next = min(max(wanted, limits.lowerBound), limits.upperBound) - baseSize
    steps[id] = next == 0 ? nil : next
    EngineView.existing(id)?.setFontSize(size(id))
  }
}

/// ⌘F (TerminalSearch.tsx): the next match of `term` in a session's terminal, above the last one (`backwards`, older
/// output) or below it, selected and scrolled into view; the search wraps round. False when nothing matches or the
/// session has no view.
@MainActor
func findInTerminal(_ id: String, _ term: String, backwards: Bool) -> Bool {
  guard let view = EngineView.existing(id) else { return false }
  return backwards ? view.findPrevious(term) : view.findNext(term)
}

/// Ends a search: the selection goes.
@MainActor
func clearTerminalFind(_ id: String) { EngineView.existing(id)?.clearSearch() }

/// How many times `term` occurs in a session's terminal, scrollback included, as SwiftTerm's search steps through them
/// (case ignored, matches inside one line joined across its wraps, none overlapping).
@MainActor
func terminalMatchCount(_ id: String, _ term: String) -> Int {
  guard !term.isEmpty, let terminal = EngineView.existing(id)?.getTerminal() else { return 0 }
  let text = terminal.getText(start: Position(col: 0, row: 0), end: Position(col: terminal.cols, row: Int(Int32.max)))
  var count = 0
  for line in text.replacingOccurrences(of: "\u{0}", with: "").split(separator: "\n", omittingEmptySubsequences: true) {
    var from = line.startIndex
    while let found = line.range(of: term, options: .caseInsensitive, range: from..<line.endIndex) {
      count += 1
      from = found.upperBound
    }
  }
  return count
}

/// A terminal's own title (OSC 0 / 2), by terminal id: Terminals routes it to the right panel's 终端 tabs and to the
/// live status.
@MainActor
enum TerminalTitles {
  static var changed: ((_ id: String, _ title: String) -> Void)?
}

/// The text of a terminal's buffer (scrollback and screen); nil when it has no view. The debug checks read it.
@MainActor
func terminalText(_ id: String) -> String? { EngineView.text(id) }

/// The text of a terminal's viewport (its rows on screen, not the scrollback); nil when it has no view. 恢复后发送“继续”
/// reads it while it types (Usage/UsageModel), every 100 ms, so it never copies the whole buffer; the split check reads
/// it while text streams.
@MainActor
func terminalScreen(_ id: String) -> String? { EngineView.screen(id) }

/// Whether a terminal has a view (its title and screen can be read): the status ticks fast until it has.
@MainActor
func hasTerminalView(_ id: String) -> Bool { EngineView.existing(id) != nil }

/// Prints a line of Wavi's own into a terminal's view, not into its process (the install hint after a missing CLI);
/// nothing when it has no view.
@MainActor
func printInTerminalView(_ id: String, _ text: String) { EngineView.existing(id)?.feed(text: text) }

/// The user's keys in a session's terminal, by terminal id: 恢复后发送“继续” calls its send off when the user types.
@MainActor
enum TerminalInput {
  static var typed: ((_ id: String, _ text: String) -> Void)?
}

#if DEBUG
  /// A terminal's view, for the debug checks (whether it is the same view after a split moved it).
  @MainActor
  func terminalView(_ id: String) -> NSView? { EngineView.existing(id) }

  /// A terminal's selected text and font size (what ⌘F found, what ⌘+ made it), for the menu check.
  @MainActor
  func terminalSelection(_ id: String) -> String? { EngineView.existing(id)?.getSelection() }

  @MainActor
  func terminalFontSize(_ id: String) -> CGFloat? { EngineView.existing(id)?.font.pointSize }

  @MainActor
  func terminalColumns(_ id: String) -> Int? { EngineView.existing(id)?.getTerminal().cols }

  /// Told the terminal id each time a terminal's screen changed (the split check's input latency).
  @MainActor
  enum TerminalChanges {
    static var changed: ((String) -> Void)?

    /// Makes a terminal report its display updates to `changed`.
    static func watch(_ id: String) { EngineView.existing(id)?.notifyUpdateChanges = true }
  }
#endif

/// SwiftTerm's view bound to one daemon session.
@MainActor
private final class EngineView: TerminalView {
  private static var views: [String: EngineView] = [:]

  static func view(for terminal: DaemonTerminal, request: HostSpawnRequest, held: Bool) -> EngineView {
    if let view = views[terminal.id] {
      // A view kept from a daemon that died: the new daemon's process starts in it (全部恢复).
      if view.session !== terminal { view.restart(terminal, request: request) }
      return view
    }
    let view = EngineView(terminal: terminal, request: request, held: held)
    views[terminal.id] = view
    return view
  }

  static func text(_ id: String) -> String? {
    views[id].map { String(decoding: $0.getTerminal().getBufferAsData(), as: UTF8.self) }
  }

  static func screen(_ id: String) -> String? {
    guard let terminal = views[id]?.getTerminal() else { return nil }
    return (0..<terminal.rows).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
      .joined(separator: "\n")
  }

  static func focus(_ id: String) {
    guard let view = views[id], let window = view.window else { return }
    window.makeFirstResponder(view)
  }

  static func existing(_ id: String) -> EngineView? { views[id] }

  /// Drops a closed session's view and its scrollback.
  static func drop(_ id: String) {
    views[id]?.removeFromSuperview()
    views[id] = nil
    TerminalZoom.forget(id)
  }

  /// Drops the view of a session whose process has ended, once no pane shows it.
  static func forgetIfEnded(_ view: EngineView) {
    switch view.session.state {
    case .exited, .failed:
      if views[view.session.id] === view { views[view.session.id] = nil }
    default: break
    }
  }

  /// The width SwiftTerm keeps for its scroller (`Container` clips it).
  static let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

  private(set) var session: DaemonTerminal
  private var request: HostSpawnRequest
  private var held: Bool
  /// Whether it takes the keyboard when it comes on screen.
  var takesFocus = true
  /// What the input method is composing, drawn at the caret until it commits.
  private var marked = ""
  private lazy var markedLabel: NSTextField = {
    let label = NSTextField(labelWithString: "")
    label.drawsBackground = true
    addSubview(label)
    return label
  }()

  private init(terminal: DaemonTerminal, request: HostSpawnRequest, held: Bool) {
    session = terminal
    self.request = request
    self.held = held
    super.init(
      frame: CGRect(x: 0, y: 0, width: 800, height: 600), font: Self.font(size: TerminalZoom.size(terminal.id)))
    terminalDelegate = self
    optionAsMetaKey = false
    getTerminal().changeHistorySize(10_000)
    applyColors()
    // Before the process: a right-panel shell's id comes back for a later run's new shell, so an old screen under it
    // is not this one's.
    if !held, !PanelTerminalId.isPanel(terminal.id), let snapshot = TerminalSnapshots.load(terminal.id) {
      feed(text: snapshot.data)
    }
    listen()
  }

  private func listen() {
    session.onOutput = { [weak self] text in
      guard let self else { return }
      feed(text: text)
      session.parsed(text.utf16.count)
    }
  }

  /// The process this view showed died with the daemon: a new one starts in the same view, below its scrollback
  /// (session-terminal.ts `restart`). The dead one may have left the alternate screen, mouse reporting, bracketed paste
  /// or a hidden caret on: each is switched off by itself, since SwiftTerm's soft reset (`ESC [ ! p`, xterm.js's
  /// choice) homes the caret, as its leaving the alternate screen does even when it is not on it, and the line below
  /// would overwrite the old screen.
  func restart(_ terminal: DaemonTerminal, request: HostSpawnRequest) {
    session.onOutput = nil
    session = terminal
    self.request = request
    held = false
    if getTerminal().isCurrentBufferAlternate { feed(text: "\u{1b}[?1049l") }
    feed(text: "\u{1b}[0m\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?2004l\u{1b}[?25h")
    feed(text: "\r\n\u{1b}[2m\(String(localized: "[终端进程已重启]"))\u{1b}[0m\r\n")
    listen()
    if window != nil { session.setVisible(true) }
    startIfSized(frame.size)
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  /// SF Mono, PingFang SC next for CJK (src/renderer/terminal/appearance.ts keeps a CJK family in every stack).
  private static func font(size: Int) -> NSFont {
    let points = CGFloat(size)
    let base = NSFont.monospacedSystemFont(ofSize: points, weight: .regular)
    let cascade = base.fontDescriptor.addingAttributes([
      .cascadeList: [NSFontDescriptor(name: "PingFang SC", size: points)]
    ])
    return NSFont(descriptor: cascade, size: points) ?? base
  }

  /// A new size: SwiftTerm measures the cell again and resizes the grid, and the container fits the rows again.
  func setFontSize(_ size: Int) {
    font = Self.font(size: size)
    superview?.resizeSubviews(withOldSize: superview?.bounds.size ?? .zero)
  }

  /// One cell's size.
  private var cell: CGSize {
    let terminal = getTerminal()
    let size = getOptimalFrameSize().size
    guard terminal.cols > 0, terminal.rows > 0 else { return .zero }
    return CGSize(
      width: (size.width - Self.scrollerWidth) / CGFloat(terminal.cols), height: size.height / CGFloat(terminal.rows))
  }

  /// The largest height up to `height` that is a whole number of rows.
  func wholeRows(of height: CGFloat) -> CGFloat {
    let row = cell.height
    return row > 0 ? (height / row).rounded(.down) * row : height
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      session.setVisible(false)
      return
    }
    session.setVisible(true)
    if takesFocus { window?.makeFirstResponder(self) }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    startIfSized(newSize)
  }

  /// Started once the view has its real size, so the shell sees the right columns and rows from its first line.
  private func startIfSized(_ newSize: NSSize) {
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
      let background = NSColor.sessionColumn.usingColorSpace(.sRGB) ?? .white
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
    showMarked()
  }

  // MARK: - Marked text

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    showMarked()
  }

  override func unmarkText() {
    marked = ""
    showMarked()
  }

  override func hasMarkedText() -> Bool { !marked.isEmpty }

  override func markedRange() -> NSRange {
    NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count)
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    marked = ""
    showMarked()
    super.insertText(string, replacementRange: replacementRange)
  }

  /// The composition over the cells from the caret on, underlined as text fields show it.
  private func showMarked() {
    markedLabel.isHidden = marked.isEmpty
    guard !marked.isEmpty else { return }
    markedLabel.attributedStringValue = NSAttributedString(
      string: marked,
      attributes: [
        .font: font, .foregroundColor: nativeForegroundColor,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
      ])
    markedLabel.backgroundColor = nativeBackgroundColor
    let (column, row) = getTerminal().getCursorLocation()
    markedLabel.frame = NSRect(
      x: CGFloat(column) * cell.width, y: bounds.height - CGFloat(row + 1) * cell.height,
      width: markedLabel.fittingSize.width, height: cell.height)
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
    // The wire carries text. Bytes that are not UTF-8 (legacy mouse reports past column or row 95) are dropped, as the
    // Electron app drops them (it reads xterm's onData, not onBinary).
    guard let text = String(bytes: data, encoding: .utf8) else { return }
    TerminalInput.typed?(session.id, text)
    session.write(text)
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    session.resize(cols: newCols, rows: newRows)
  }

  func setTerminalTitle(source: TerminalView, title: String) { TerminalTitles.changed?(session.id, title) }

  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

  func scrolled(source: TerminalView, position: Double) {}

  /// A link click (PRD F17 终端里的链接): an http(s) address or a worktree `.html` file opens in the session's page of
  /// the built-in browser, anything else in the system. SwiftTerm 1.11.2 reports only ⌘-click on an OSC 8 link, so
  /// that click is the one that reaches the built-in browser here.
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    BrowserPages.shared.terminalLink(session: session.id, link: link, external: false)
  }

  func bell(source: TerminalView) { NSSound.beep() }

  func clipboardCopy(source: TerminalView, content: Data) {
    guard let text = String(data: content, encoding: .utf8) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
    #if DEBUG
      TerminalChanges.changed?(session.id)
    #endif
  }
}
