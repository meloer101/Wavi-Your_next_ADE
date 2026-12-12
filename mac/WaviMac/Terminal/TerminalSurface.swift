// The terminal engine behind a CLI session: SwiftTerm's TerminalView (MIT, THIRD_PARTY_NOTICES.md) in SwiftUI. The
// only file that knows the engine, so swapping it stays one file. Like src/renderer/terminal/xterm-surface.ts: the type
// 设置 · 外观 sets (TerminalAppearance: family, Chinese family after it, size, line height, ligatures; a change redraws
// every terminal), 10 000 lines of scrollback, colours from the system palette in light and dark over the session
// column's background; screen reader mode gives VoiceOver the screen and reads out new lines; output is acknowledged
// once fed (flow control). 设置 · 外观's preview terminal (`TerminalPreview`) draws a sample the same way. A session's view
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

  /// The terminals' size: 设置 · 外观 · 字号.
  static var baseSize: Int { TerminalAppearance.current.fontSize }
  static let limits = 9...28
  private static var steps: [String: Int] = [:]

  static func size(_ id: String) -> Int {
    min(max(baseSize + (steps[id] ?? 0), limits.lowerBound), limits.upperBound)
  }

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

  @MainActor
  func terminalRows(_ id: String) -> Int? { EngineView.existing(id)?.getTerminal().rows }

  /// The terminal font's family and the families cascaded after it.
  @MainActor
  func terminalFont(_ id: String) -> (family: String, cascade: [String])? {
    guard let font = EngineView.existing(id)?.font else { return nil }
    let cascade = (font.fontDescriptor.object(forKey: .cascadeList) as? [NSFontDescriptor] ?? []).compactMap {
      $0.object(forKey: .family) as? String
    }
    return (font.familyName ?? "", cascade)
  }

  /// What VoiceOver gets from the terminal: whether it is in the tree, its role and its text.
  @MainActor
  func terminalAccessibility(_ id: String) -> (element: Bool, role: NSAccessibility.Role?, value: String)? {
    guard let view = EngineView.existing(id) else { return nil }
    return (view.isAccessibilityElement(), view.accessibilityRole(), view.accessibilityValue() as? String ?? "")
  }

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
    followAppearance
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

  /// 设置 · 外观 changed: every terminal takes the new type (each at its own ⌘+ / ⌘- size) and screen reader mode.
  private static let followAppearance: Void = {
    TerminalAppearance.follow()
    TerminalAppearance.onChange.append { appearance in
      for (id, view) in views { view.apply(appearance, size: TerminalZoom.size(id)) }
    }
  }()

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
    let appearance = TerminalAppearance.current
    super.init(
      frame: CGRect(x: 0, y: 0, width: 800, height: 600), font: appearance.font(size: TerminalZoom.size(terminal.id)))
    lineHeight = appearance.lineHeight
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
      if TerminalAppearance.current.screenReader { scheduleReading() }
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
    feed(text: "\r\n\u{1b}[2m\(String(ui: "[终端进程已重启]"))\u{1b}[0m\r\n")
    listen()
    if window != nil { session.setVisible(true) }
    startIfSized(frame.size)
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  /// A new size: SwiftTerm measures the cell again and resizes the grid, and the container fits the rows again.
  func setFontSize(_ size: Int) {
    apply(TerminalAppearance.current, size: size)
  }

  /// The type of `appearance` at `size`: the cell is measured again (once) only for what changed, the selection
  /// kept unless the font changed.
  func apply(_ appearance: TerminalAppearance, size: Int) {
    let next = appearance.font(size: size)
    let height = CGFloat(appearance.lineHeight)
    guard next != font || height != lineHeight || appearance.screenReader != reading else { return }
    if next != font || height != lineHeight {
      if height != lineHeight { lineHeight = height }
      if next != font { font = next }
      superview?.resizeSubviews(withOldSize: superview?.bounds.size ?? .zero)
      showMarked()
    }
    if appearance.screenReader != reading {
      reading = appearance.screenReader
      spoken = []
      NSAccessibility.post(element: self, notification: .layoutChanged)
    }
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

  private func applyColors() {
    paintSystemColors()
    showMarked()
  }

  // MARK: - Screen reader mode

  // 设置 · 外观 · 读屏模式 (xterm's `screenReaderMode`): VoiceOver reads the terminal as a text area holding the screen,
  // and new lines are read out as they come, a short pause after the output settles. Off, the terminal stays out of
  // the accessibility tree, as it was.

  /// The screen's lines when they were last read out.
  private var spoken: [String] = []
  /// Screen reader mode as this view last applied it.
  private var reading = TerminalAppearance.current.screenReader
  private var pendingReading: DispatchWorkItem?

  override func isAccessibilityElement() -> Bool { TerminalAppearance.current.screenReader }
  override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
  override func accessibilityRoleDescription() -> String? { String(ui: "终端") }
  override func accessibilityLabel() -> String? { String(ui: "终端") }
  override func accessibilityValue() -> Any? { screenLines().joined(separator: "\n") }

  private func screenLines() -> [String] {
    let terminal = getTerminal()
    return (0..<terminal.rows).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
  }

  private func scheduleReading() {
    pendingReading?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.readNewLines() }
    pendingReading = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
  }

  /// Reads out the lines from the first one that changed since the last reading (scrolled output shifts them all:
  /// then the new last lines), at most ten.
  private func readNewLines() {
    let lines = screenLines()
    defer { spoken = lines }
    NSAccessibility.post(element: self, notification: .valueChanged)
    let last = lines.lastIndex { !$0.isEmpty } ?? -1
    guard last >= 0 else { return }
    var first = lines.indices.first { $0 >= spoken.count || lines[$0] != spoken[$0] } ?? lines.count
    // Scrolled: the old last line moved up; read only what came after it.
    if let end = spoken.lastIndex(where: { !$0.isEmpty }), first < end,
      let moved = lines[..<end].lastIndex(of: spoken[end])
    {
      first = moved + 1
    }
    if first > last { return }
    let text = lines[max(first, last - 9)...last].filter { !$0.isEmpty }.joined(separator: "\n")
    guard !text.isEmpty else { return }
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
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

}

extension TerminalView {
  /// Foreground, background, caret and the 16 ANSI colours from the system palette of the current appearance.
  fileprivate func paintSystemColors() {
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
  }

  /// A label colour (black or white at some alpha) as the solid colour it shows over `background`.
  fileprivate static func blend(_ color: NSColor, over background: NSColor) -> NSColor {
    guard let top = color.usingColorSpace(.sRGB) else { return color }
    let a = top.alphaComponent
    return NSColor(
      srgbRed: top.redComponent * a + background.redComponent * (1 - a),
      green: top.greenComponent * a + background.greenComponent * (1 - a),
      blue: top.blueComponent * a + background.blueComponent * (1 - a), alpha: 1)
  }

  fileprivate static func terminalColor(_ color: NSColor) -> SwiftTerm.Color {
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

// MARK: - 设置 · 外观's preview

/// 设置 · 外观's preview (Figma 141A; src/renderer/settings/PreviewTerminal.tsx): a terminal with no process showing a
/// sample session in the type the rows below set, exactly as tall as the sample needs at its width (soft wraps
/// included); it takes no clicks or keys.
struct TerminalPreview: NSViewRepresentable {
  let appearance: TerminalAppearance

  func makeNSView(context: Context) -> TerminalPreviewHost { TerminalPreviewHost() }

  func updateNSView(_ host: TerminalPreviewHost, context: Context) { host.show(appearance) }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView host: TerminalPreviewHost, context: Context) -> CGSize? {
    let width = proposal.width ?? 560
    return CGSize(width: width, height: host.height(forWidth: width, appearance))
  }
}

final class TerminalPreviewHost: NSView {
  private let engine = PreviewEngine(frame: CGRect(x: 0, y: 0, width: 560, height: 200))
  private var shown: TerminalAppearance?

  init() {
    super.init(frame: .zero)
    clipsToBounds = true
    addSubview(engine)
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(_ appearance: TerminalAppearance) {
    guard appearance != shown else { return }
    shown = appearance
    engine.font = appearance.font(size: appearance.fontSize)
    engine.lineHeight = appearance.lineHeight
    layoutEngine()
  }

  /// The sample's rows at the columns `width` holds.
  func height(forWidth width: CGFloat, _ appearance: TerminalAppearance) -> CGFloat {
    let font = appearance.font(size: appearance.fontSize)
    let cellWidth = max(1, font.advancement(forGlyph: font.glyph(withName: "W")).width)
    let line = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    let cellHeight = ceil(line * max(1, appearance.lineHeight))
    let columns = max(1, Int(width / cellWidth))
    return CGFloat(PreviewSample.rows(columns: columns)) * cellHeight
  }

  override func layout() {
    super.layout()
    layoutEngine()
  }

  /// The engine a scroller wider than the host (the host clips it), the sample written again at the new size.
  private func layoutEngine() {
    let frame = CGRect(x: 0, y: 0, width: bounds.width + EngineView.scrollerWidth, height: bounds.height)
    if engine.frame != frame { engine.frame = frame }
    engine.feed(text: PreviewSample.screen)
  }
}

private final class PreviewEngine: TerminalView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    paintSystemColors()
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    paintSystemColors()
  }
}

/// The sample session (preview-sample.ts, Figma 07): a prompt, ANSI colours, and CJK and box-drawing lines that show
/// two-cell alignment at a glance. Not interface text: the same in both languages.
enum PreviewSample {
  private static let dim = "\u{1b}[90m"
  private static let green = "\u{1b}[32m"
  private static let blue = "\u{1b}[34m"
  private static let accent = "\u{1b}[38;2;224;138;94m"
  private static let bold = "\u{1b}[1m"
  private static let reset = "\u{1b}[0m"

  static let lines: [String] = [
    "\(dim)> 把登录态迁移到 httpOnly cookie，过期后自动刷新\(reset)",
    "",
    "● 我先看一下现在的会话是怎么存的。",
    "\(green)●\(reset) \(bold)Read\(reset)(src/auth/session.ts)",
    "\(dim)  ⎿  Read 84 lines\(reset)",
    "",
    "  中英混排 \(blue)abc\(reset) 对齐 \(green)123\(reset) 检查",
    "\(dim)  ┌──────────┬──────────┐\(reset)",
    "\(dim)  │ 中文宽度 │ ASCII    │\(reset)",
    "\(dim)  └──────────┴──────────┘\(reset)",
    "",
    "\(accent)✻ Simmering… \(reset)\(dim)(12s · esc to interrupt)\(reset)",
  ]

  /// A full reset, the caret hidden, then the sample: replayed whole after a resize re-wraps the screen.
  static let screen = "\u{1b}c\u{1b}[?25l" + lines.joined(separator: "\r\n")

  /// Rows the sample takes at `columns`, soft wraps counted (`sampleRows`).
  static func rows(columns: Int) -> Int {
    lines.reduce(0) { rows, line in
      let plain = line.replacingOccurrences(of: #"\u{1b}\[[0-9;]*m"#, with: "", options: .regularExpression)
      return rows + max(1, Int((Double(cells(plain)) / Double(columns)).rounded(.up)))
    }
  }

  /// Cells a line takes: CJK and full-width forms two, everything else one (`cellWidth`).
  static func cells(_ text: String) -> Int {
    text.unicodeScalars.reduce(0) { width, scalar in
      let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
        0xFF00...0xFF60, 0xFFE0...0xFFE6,
      ]
      return width + (wide.contains { $0.contains(scalar.value) } ? 2 : 1)
    }
  }
}
