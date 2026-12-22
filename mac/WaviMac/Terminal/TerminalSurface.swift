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
// Files dropped on a session's terminal or pasted into it go in as paths (TerminalFileInput, PRD F19). Plain-text URLs
// and paths of the worktree's files under the pointer are links (PRD F17, xterm-surface.ts's link providers): hovered,
// they are underlined with the hand pointer and a hint; a click opens them (TerminalLinkActions), a right-click shows
// their menu. Rows a long line wrapped onto are read as one line. The wheel goes to a program with mouse reporting on
// (Claude Code's full-screen TUI, vim) as wheel reports, and to one on the alternate screen as ↑ / ↓ (TerminalWheel).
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
  /// False while `request` only names a held session whose launch is still being prepared.
  var prepared = true

  func makeNSView(context: Context) -> NSView {
    let engine = EngineView.view(for: terminal, request: request, held: held, prepared: prepared)
    engine.takesFocus = takesFocus
    // SwiftUI sizes the container; the engine view moves between containers when sessions switch.
    let container = Container()
    engine.removeFromSuperview()
    container.addSubview(engine)
    return container
  }

  func updateNSView(_ container: NSView, context: Context) {}

  func sizeThatFits(_ proposal: ProposedViewSize, nsView container: NSView, context: Context) -> CGSize? {
    (container as? Container)?.proposed(proposal)
    return nil
  }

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
    }
    return container
  }

  func updateNSView(_ container: NSView, context: Context) {}

  func sizeThatFits(_ proposal: ProposedViewSize, nsView container: NSView, context: Context) -> CGSize? {
    (container as? Container)?.proposed(proposal)
    return nil
  }

  static func dismantleNSView(_ container: NSView, coordinator: ()) {
    for case let engine as EngineView in container.subviews { engine.removeFromSuperview() }
  }
}

/// Holds the engine at its top edge, as tall as the rows that fit: SwiftTerm lays rows out from the bottom, so the
/// part of a row left over would otherwise show above the first line. The engine reaches past the trailing edge by
/// its scroller, which the container clips: SwiftTerm 1.11.2 always shows a legacy scroller and has no setting for it,
/// and 138B has none (the wheel and the trackpad still scroll). While the window animates the column's width itself
/// (TerminalWidthAnimation), the engine keeps its size.
private final class Container: NSView {
  /// Its terminal has been fitted to it once: until then it is fitted at once, even while the column's width animates
  /// (a session shown as the right panel opens or closes).
  private var placed = false
  /// The size SwiftUI last laid it out at (`sizeThatFits`): while the column's width animates, the size of the last
  /// frame, where its frames so far are steps on the way.
  private var laidOut: NSSize?

  override init(frame: NSRect) {
    super.init(frame: frame)
    clipsToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    // The user resizing the window reflows every step, as always. The window's live resize, not the view's: the split
    // view's own animation of the sidebar column (TerminalWidthAnimation.beginSplit) puts its views in live resize too.
    if placed, !resizingWindow, TerminalWidthAnimation.holds(self) {
      for case let engine as TerminalView in subviews {
        engine.setFrameOrigin(NSPoint(x: 0, y: bounds.height - engine.frame.height))
      }
      return
    }
    fit()
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    TerminalWidthAnimation.splitEnded(self)
  }

  /// The user is resizing the window: the terminal follows each step.
  fileprivate var resizingWindow: Bool { window?.inLiveResize ?? false }

  fileprivate func proposed(_ proposal: ProposedViewSize) {
    guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return }
    laidOut = NSSize(width: width, height: height)
  }

  /// Fits the terminal to `size` (the container's own by default), its top edge at the container's.
  fileprivate func fit(to size: NSSize? = nil) {
    let size = size ?? bounds.size
    for case let engine as TerminalView in subviews {
      // A phone shows it at the phone's size: that many columns and rows at the top left, or its last rows when they do
      // not fit, until the phone leaves.
      if let pinned = (engine as? EngineView)?.pinnedFrame {
        placed = true
        engine.frame = NSRect(origin: NSPoint(x: 0, y: max(0, bounds.height - pinned.height)), size: pinned)
        continue
      }
      // Not laid out yet (a new container is zero; SwiftUI sizes it later): the engine keeps its size. Shrunk to it,
      // SwiftTerm cuts the screen to 2 × 1, and a full-screen program's rows are gone for good: the PTY's size comes
      // back unchanged, so the program gets no SIGWINCH and never redraws them (xterm-surface.ts `fit` skips a
      // container with no layout).
      guard engine.fits(in: size) else { continue }
      placed = true
      let height = engine.wholeRows(of: size.height)
      engine.frame = NSRect(
        x: 0, y: bounds.height - height, width: size.width + EngineView.scrollerWidth, height: height)
    }
  }

  /// The width animation has as good as arrived: the terminal takes the size of its last frame, unless it follows the
  /// user's drag of the window, which has its own size.
  fileprivate func fitLaidOut() {
    if !resizingWindow { fit(to: laidOut) }
  }
}

/// The window's own animation of the session column's width (the right panel opening or closing, the sidebar hidden or
/// shown, MainWindow): while it runs, every terminal on screen keeps its columns and rows, cut off by the narrowing
/// column or with room beside it in the widening one, and takes the final size once, when the column is seen to have
/// arrived: one buffer resize and one size (one SIGWINCH) for its program, where every frame used to resize both, 10–48
/// ms on the main thread each (ROADMAP P14). The old size is kept rather than the final one taken at the start: the screen shows what the program
/// drew for the size it has all through the motion (taken at the start, a full-screen program's rows would show cut to
/// the new width until it redrew), and the resize comes after the frames instead of holding up the first one. The
/// user's own resizing (the window's live resize, a split divider, the panel's edge) is not an animation of the
/// window's and reflows every step, even when it starts while the animation runs.
@MainActor
enum TerminalWidthAnimation {
  /// The animation running now, 0 for none; one started while another runs (the panel toggled again) takes over.
  private static var running = 0
  /// The one running is the split view's (beginSplit): it ends when the split view ends its live resize.
  private static var splitView = false
  private static var started = 0
  /// The containers that kept their terminal's size while it ran.
  private static var held: [WeakContainer] = []

  private struct WeakContainer {
    weak var container: Container?
  }

  /// From the transaction that animates the width: the terminals keep their size until its animations are over.
  static func begin(_ transaction: inout Transaction) {
    guard let run = start(transaction, splitView: false) else { return }
    transaction.addAnimationCompletion(criteria: .logicallyComplete) { arrived(run) }
    transaction.addAnimationCompletion(criteria: .removed) { end(run) }
  }

  /// From the transaction that hides or shows the sidebar: NavigationSplitView's NSSplitView animates the column's
  /// width itself, after the transaction's own animations are over (none of SwiftUI's: its completions come about 50 ms
  /// after the change, before the split view's first frame), with the column's views in live resize. The terminals
  /// keep their size until the split view ends that live resize (`viewDidEndLiveResize`), after its last frame.
  static func beginSplit(_ transaction: inout Transaction) {
    _ = start(transaction, splitView: true)
  }

  private static func start(_ transaction: Transaction, splitView: Bool) -> Int? {
    guard transaction.animation != nil, !transaction.disablesAnimations else { return nil }
    started += 1
    let run = started
    running = run
    Self.splitView = splitView
    // An end that never came would keep them for good.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { end(run) }
    return run
  }

  /// The split view's live resize of `container` ended: a split view animation that held it is over.
  fileprivate static func splitEnded(_ container: Container) {
    guard splitView, running != 0, held.contains(where: { $0.container === container }) else { return }
    end(running)
  }

  /// Whether `container` keeps its terminal's size now; one that did is fitted when the animation ends.
  fileprivate static func holds(_ container: Container) -> Bool {
    guard running != 0 else { return false }
    if !held.contains(where: { $0.container === container }) { held.append(WeakContainer(container: container)) }
    return true
  }

  /// Logically complete (a spring's last frames, about another 0.25 s, move the column by a point or two): each
  /// terminal takes the size of the last frame now, where the panel is seen to have arrived, and keeps it to the end.
  private static func arrived(_ run: Int) {
    guard running == run else { return }
    for container in held.compactMap(\.container) { container.fitLaidOut() }
  }

  private static func end(_ run: Int) {
    guard running == run else { return }
    running = 0
    let containers = held.compactMap(\.container)
    held = []
    for container in containers { container.fit() }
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

/// A phone shows the session's terminal (RemoteWindowSide): its view, on screen or not, takes the phone's size until
/// `unpinTerminalView`. The terminal, or nil when it has no view.
@MainActor
func pinTerminalView(_ id: String, cols: Int, rows: Int) -> Terminal? {
  guard let view = EngineView.existing(id) else { return nil }
  view.pin(cols: cols, rows: rows)
  return view.getTerminal()
}

@MainActor
func unpinTerminalView(_ id: String) { EngineView.existing(id)?.unpin() }

/// What the user typed on the phone, into a terminal that has a view (as its own keys: `write`); false when it has none.
@MainActor
func typeInTerminalView(_ id: String, _ text: String) -> Bool {
  guard let view = EngineView.existing(id) else { return false }
  view.write(text)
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
func terminalScreen(_ id: String) -> String? {
  #if DEBUG
    if EngineView.existing(id) == nil, let view = checkTerminals[id] {
      let terminal = view.getTerminal()
      return (0..<terminal.rows).map { terminal.getLine(row: $0)?.screenText ?? "" }
        .joined(separator: "\n")
    }
  #endif
  return EngineView.screen(id)
}

/// A terminal's live screen (its bottom rows, wherever its view is scrolled) and up to `scrollback` lines above it; nil
/// when it has no view. What the send protocol reads (registry.ts `readScreen(200)`, `readViewport` with 0).
@MainActor
func terminalLiveText(_ id: String, scrollback: Int) -> String? {
  #if DEBUG
    if EngineView.existing(id) == nil, let view = checkTerminals[id] {
      return view.getTerminal().liveText(scrollback: scrollback)
    }
  #endif
  return EngineView.existing(id)?.getTerminal().liveText(scrollback: scrollback)
}

extension Terminal {
  /// The live screen and up to `scrollback` lines above it, each row as the live status reads it (`screenText`).
  func liveText(scrollback: Int) -> String {
    var bottom = rows
    while getLine(screenRow: bottom) != nil { bottom += 1 }
    let top = max(bottom - rows - scrollback, -buffer.yDisp)
    return (top..<bottom).map { getLine(screenRow: $0)?.screenText ?? "" }.joined(separator: "\n")
  }
}

/// Whether a terminal has a view (its title and screen can be read): the status ticks fast until it has.
@MainActor
func hasTerminalView(_ id: String) -> Bool { EngineView.existing(id) != nil }

/// Prints a line of Wavi's own into a terminal's view, not into its process (the install hint after a missing CLI);
/// nothing when it has no view.
@MainActor
func printInTerminalView(_ id: String, _ text: String) { EngineView.existing(id)?.feed(text: text) }

/// Whether the program in a terminal turned bracketed paste on (`acceptsBracketedPaste`); false when it has no view.
@MainActor
func terminalBracketedPaste(_ id: String) -> Bool {
  #if DEBUG
    if EngineView.existing(id) == nil, let view = checkTerminals[id] { return view.getTerminal().bracketedPasteMode }
  #endif
  return EngineView.existing(id)?.getTerminal().bracketedPasteMode ?? false
}

/// The user's keys in a session's terminal, by terminal id: 恢复后发送“继续” calls its send off when the user types,
/// and `typing` keeps when they last typed and whether a draft may be in the input line (typing.ts), which Wavi's own
/// typing into a terminal waits for.
@MainActor
enum TerminalInput {
  static var typed: ((_ id: String, _ text: String) -> Void)?
  static var typing = TerminalTyping()

  static var nowMs: Double { Date().timeIntervalSince1970 * 1000 }
}

#if DEBUG
  /// A terminal's view, for the debug checks (whether it is the same view after a split moved it).
  @MainActor
  func terminalView(_ id: String) -> NSView? { EngineView.existing(id) }

  /// The links a terminal finds in the line on screen row `row` (its rows joined) once the worktree's files are
  /// checked: the line's text and each link's text and target.
  @MainActor
  func terminalLinks(_ id: String, row: Int) async -> (text: String, links: [(text: String, link: TerminalLink)])? {
    let view: TerminalView? = EngineView.existing(id) ?? checkTerminals[id]
    guard let line = await view?.checkedLinks(at: row, terminal: id) else { return nil }
    let text = line.text as NSString
    return (
      line.text,
      line.links.map { (text.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)), $0) }
    )
  }

  /// A view with no process for the checks: `text` fed to it as output, sized to `columns` × `rows`. Its id names
  /// the session (or the panel shell) whose worktree its links resolve against.
  @MainActor
  func makeCheckTerminal(_ id: String, columns: Int, rows: Int, text: String) -> NSView {
    let view = PreviewEngine(frame: CGRect(x: 0, y: 0, width: 1200, height: 600))
    view.getTerminal().resize(cols: columns, rows: rows)
    view.feed(text: text)
    checkTerminals[id] = view
    checkHovers[id] = nil
    return view
  }

  @MainActor private var checkTerminals: [String: TerminalView] = [:]
  @MainActor private var checkHovers: [String: TerminalLinkHover] = [:]

  /// Forgets the check's terminals.
  @MainActor
  func dropCheckTerminals() {
    checkTerminals = [:]
    checkHovers = [:]
  }

  /// What the pointer over a check terminal shows: the hovered link's text, its underline (in cells: row, first
  /// column, count), how many times a line was read from the buffer, and the hint.
  struct CheckHover: Equatable {
    var link: String?
    var underline: [[Int]]
    var reads: Int
    var hint: String?
  }

  /// Moves the pointer over cell (`row`, `col`) of a check terminal (`col` nil: off the view), or feeds it `output`
  /// (each as the live view does), then says what it shows.
  @MainActor
  func terminalHover(
    _ id: String, row: Int? = nil, col: Int? = nil, output: String? = nil, command: Bool = false
  ) -> CheckHover? {
    guard let view = checkTerminals[id] else { return nil }
    let hover = checkHovers[id] ?? TerminalLinkHover(view: view, terminal: id)
    checkHovers[id] = hover
    let size = view.cell
    if let output {
      view.feed(text: output)
      hover.outputFed()
    }
    hover.commandChanged(command)
    if let row, let col {
      hover.moved(
        to: NSPoint(x: (CGFloat(col) + 0.5) * size.width, y: view.bounds.height - (CGFloat(row) + 0.5) * size.height),
        command: command)
    }
    let text = hover.hovered.map { hovered in
      (hovered.line.text as NSString).substring(
        with: NSRange(location: hovered.link.start, length: hovered.link.end - hovered.link.start))
    }
    let underline = hover.segments.map { segment in
      [
        Int(((view.bounds.height - segment.minY + 1) / size.height).rounded()) - 1,
        Int((segment.minX / size.width).rounded()), Int((segment.width / size.width).rounded()),
      ]
    }
    return CheckHover(link: text, underline: underline, reads: hover.reads, hint: view.toolTip)
  }

  /// A terminal's selected text and font size (what ⌘F found, what ⌘+ made it), for the menu check.
  @MainActor
  func terminalSelection(_ id: String) -> String? { EngineView.existing(id)?.getSelection() }

  @MainActor
  func terminalFontSize(_ id: String) -> CGFloat? { EngineView.existing(id)?.font.pointSize }

  @MainActor
  func terminalColumns(_ id: String) -> Int? { EngineView.existing(id)?.getTerminal().cols }

  @MainActor
  func terminalRows(_ id: String) -> Int? { EngineView.existing(id)?.getTerminal().rows }

  /// What the acceptance check (P14) reads of a terminal: its caret (column and screen row), grid, whether the
  /// alternate screen is on, its cell in points and its font.
  struct TerminalProbe {
    var column: Int
    var row: Int
    var cols: Int
    var rows: Int
    var alternate: Bool
    var cell: CGSize
    var font: NSFont
  }

  @MainActor
  func terminalProbe(_ id: String) -> TerminalProbe? {
    guard let view = EngineView.existing(id) else { return nil }
    let terminal = view.getTerminal()
    let caret = terminal.getCursorLocation()
    return TerminalProbe(
      column: caret.x, row: caret.y, cols: terminal.cols, rows: terminal.rows,
      alternate: terminal.isCurrentBufferAlternate, cell: view.cell, font: view.font)
  }

  /// Screen row `row`'s cells as the terminal holds them: each cell's character and width (0 for the cell a wide
  /// character covers), and whether the row continues the one above it (a wrap).
  @MainActor
  func terminalCells(_ id: String, row: Int) -> (cells: [(character: Character, width: Int)], wrapped: Bool)? {
    guard let terminal = EngineView.existing(id)?.getTerminal(), let line = terminal.getLine(row: row) else {
      return nil
    }
    return ((0..<line.count).map { (terminal.getCharacter(for: line[$0]), Int(line[$0].width)) }, line.isWrapped)
  }

  /// Every line of a terminal's buffer, scrollback first, as drawn: emoji and other clusters whole, the cell a wide
  /// character covers left out (`terminalText` reads a cluster's cell as its index).
  @MainActor
  func terminalLines(_ id: String) -> [String]? {
    guard let terminal = EngineView.existing(id)?.getTerminal() else { return nil }
    var lines: [String] = []
    var row = -terminal.buffer.yDisp
    while let line = terminal.getLine(screenRow: row) {
      lines.append(
        line.translateToString(trimRight: true, skipNullCellsFollowingWide: true) { terminal.getCharacter(for: $0) })
      row += 1
    }
    return lines
  }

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

  /// How many times a terminal's view has drawn itself (the acceptance check's redraws per second).
  @MainActor
  func terminalDrawCount(_ id: String) -> Int? { EngineView.existing(id)?.drawCount }

  /// How many times a terminal's grid (its buffer) changed size with its view and how many sizes it sent its PTY, and
  /// when the grid last changed (the acceptance check's panel part).
  struct TerminalResizes {
    var buffer = 0
    var pty = 0
    var last: CFTimeInterval = 0
  }

  @MainActor
  func terminalResizes(_ id: String) -> TerminalResizes? { EngineView.existing(id)?.resizes }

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

  static func view(for terminal: DaemonTerminal, request: HostSpawnRequest, held: Bool, prepared: Bool = true)
    -> EngineView
  {
    followAppearance
    if let view = views[terminal.id] {
      // A view kept from a daemon that died: the new daemon's process starts in it (全部恢复).
      if view.session !== terminal { view.restart(terminal, request: request) }
      return view
    }
    let view = EngineView(terminal: terminal, request: request, held: held, prepared: prepared)
    views[terminal.id] = view
    return view
  }

  static func text(_ id: String) -> String? {
    views[id].map { String(decoding: $0.getTerminal().getBufferAsData(), as: UTF8.self) }
  }

  static func screen(_ id: String) -> String? {
    guard let terminal = views[id]?.getTerminal() else { return nil }
    return (0..<terminal.rows).map { terminal.getLine(row: $0)?.screenText ?? "" }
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
  private var prepared: Bool
  /// Whether it takes the keyboard when it comes on screen.
  var takesFocus = true
  /// A reattach screen is being fed at the size it was captured at (`onScreenSize`): once it lands, the view goes back
  /// to its own size through SwiftTerm's own size change (`setFrameSize`), which also resets the scroller, the
  /// selection and search, and tells the session (not the view's `resize`, whose soft reset would drop the modes the
  /// screen just set).
  private var fitAfterScreen = false
  /// The size a phone shows it at, and the frame it had before one did.
  private var pinned: (cols: Int, rows: Int)?
  private var unpinnedSize: NSSize?
  /// What the input method is composing, drawn at the caret until it commits.
  private var marked = ""
  private lazy var markedLabel: NSTextField = {
    let label = NSTextField(labelWithString: "")
    label.drawsBackground = true
    addSubview(label)
    return label
  }()

  private init(terminal: DaemonTerminal, request: HostSpawnRequest, held: Bool, prepared: Bool) {
    session = terminal
    self.request = request
    self.held = held
    self.prepared = prepared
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
    // The right panel's shells take no files (TerminalArea.tsx).
    if !PanelTerminalId.isPanel(terminal.id) { registerForDraggedTypes([.fileURL]) }
    listen()
  }

  private func listen() {
    session.onScreenSize = { [weak self] cols, rows in
      guard let self, cols > 0, rows > 0 else { return }
      let terminal = getTerminal()
      guard cols != terminal.cols || rows != terminal.rows else { return }
      terminal.resize(cols: cols, rows: rows)
      fitAfterScreen = true
    }
    session.onOutput = { [weak self] text in
      guard let self else { return }
      feed(text: text)
      if fitAfterScreen {
        fitAfterScreen = false
        setFrameSize(frame.size)
      }
      // What is under the pointer may have changed: the link there is looked up again, and stays drawn when it is the
      // same (xterm.js's Linkifier re-asks at the last mouse position when its line is rendered).
      linkHover.outputFed()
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
    session.onScreenSize = nil
    session = terminal
    self.request = request
    held = false
    prepared = true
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

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      session.setVisible(false)
      return
    }
    session.setVisible(true)
    // Not when the sidebar's ↑/↓ showed it: the sidebar keeps the keyboard (SessionFocus).
    // Nor from a field the user is typing in (a tab's rename, the find bar).
    if takesFocus, SessionFocus.sidebarKeeps != session.id, let window, SessionFocus.mayTake(window) {
      window.makeFirstResponder(self)
    }
  }

  #if DEBUG
    var resizes = TerminalResizes()
  #endif

  override func setFrameSize(_ newSize: NSSize) {
    #if DEBUG
      let grid = (getTerminal().cols, getTerminal().rows)
    #endif
    super.setFrameSize(newSize)
    #if DEBUG
      if grid != (getTerminal().cols, getTerminal().rows) {
        resizes.buffer += 1
        resizes.last = CACurrentMediaTime()
      }
    #endif
    startIfSized(newSize)
  }

  /// Started once the view has its real size, so the shell sees the right columns and rows from its first line.
  private func startIfSized(_ newSize: NSSize) {
    guard session.state == .idle, newSize.width > 50, newSize.height > 30 else { return }
    let terminal = getTerminal()
    request.cols = terminal.cols
    request.rows = terminal.rows
    session.start(request, held: held, prepared: prepared)
  }

  /// The frame that holds the phone's columns and rows (half a point over: SwiftTerm rounds what fits down).
  fileprivate var pinnedFrame: NSSize? {
    guard let pinned, cell.width > 0, cell.height > 0 else { return nil }
    return NSSize(
      width: cell.width * CGFloat(pinned.cols) + EngineView.scrollerWidth + 0.5,
      height: cell.height * CGFloat(pinned.rows) + 0.5)
  }

  func pin(cols: Int, rows: Int) {
    if let pinned, pinned == (cols, rows), (getTerminal().cols, getTerminal().rows) == (cols, rows) { return }
    if pinned == nil { unpinnedSize = frame.size }
    pinned = (cols, rows)
    refit(pinnedFrame)
  }

  func unpin() {
    guard pinned != nil else { return }
    pinned = nil
    refit(unpinnedSize)
    unpinnedSize = nil
  }

  /// Its container fits it; one with no container takes `size`.
  private func refit(_ size: NSSize?) {
    if let container = superview as? Container { container.fit() } else if let size { setFrameSize(size) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyColors()
  }

  /// The colours last painted. A session switch takes the view out of the window and puts it back, which changes its
  /// effective appearance but not its colours: painting the same colours again clears SwiftTerm's cached attributes and
  /// draws the whole screen a second time (ROADMAP P14).
  private var painted: SystemColors?

  private func applyColors() {
    let colors = systemColors()
    guard colors != painted else { return }
    painted = colors
    paintSystemColors(colors)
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
    return (0..<terminal.rows).map { terminal.getLine(row: $0)?.screenText ?? "" }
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

  // MARK: - Files in (PRD F19)

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard TerminalFileInput.hasFiles(sender.draggingPasteboard) else { return [] }
    TerminalDrops.shared.target = session.id
    return .copy
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    TerminalFileInput.hasFiles(sender.draggingPasteboard) ? .copy : []
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    if TerminalDrops.shared.target == session.id { TerminalDrops.shared.target = nil }
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    draggingExited(sender)
    return TerminalFileInput.drop(sender.draggingPasteboard, into: session.id)
  }

  /// ⌘V of files or of a picture puts their paths in (`pastedFiles`); ordinary text pastes as always. The right
  /// panel's shells paste text only.
  override func paste(_ sender: Any) {
    if !PanelTerminalId.isPanel(session.id), let paths = TerminalFileInput.pastedPaths(.general) {
      TerminalFileInput.add(session.id, paths)
      return
    }
    super.paste(sender)
  }

  // MARK: - Links (PRD F17)

  private var pressedCell: (row: Int, col: Int)?
  /// A ⌘-press on a link with mouse reporting on: the click is the link's, not the program's.
  private var pressedLink = false
  /// SwiftTerm opened an OSC 8 link during this mouse-up.
  fileprivate var openedOsc8 = false
  private lazy var linkHover = TerminalLinkHover(view: self, terminal: session.id)
  private var linkTracking: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let linkTracking { removeTrackingArea(linkTracking) }
    let area = NSTrackingArea(
      rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
    addTrackingArea(area)
    linkTracking = area
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    linkHover.moved(to: convert(event.locationInWindow, from: nil), command: event.modifierFlags.contains(.command))
  }

  private let wheel = TerminalWheel()
  /// The wheel reports of one event, gathered so they reach the process as one write (SessionTerminal coalesces them).
  private var wheelBatch: String?

  override func scrollWheel(with event: NSEvent) {
    wheelBatch = ""
    let handled = wheel.handle(event, in: self)
    let batch = wheelBatch ?? ""
    wheelBatch = nil
    if !batch.isEmpty { write(batch) }
    if !handled { super.scrollWheel(with: event) }
  }

  override func flagsChanged(with event: NSEvent) {
    super.flagsChanged(with: event)
    linkHover.commandChanged(event.modifierFlags.contains(.command))
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    linkHover.exited()
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let cell = linkHover.cellAt(point)
    pressedCell = event.clickCount == 1 ? cell : nil
    pressedLink =
      event.clickCount == 1 && getTerminal().mouseMode != .off && event.modifierFlags.contains(.command)
      && cell.flatMap(linkHover.link(at:)) != nil
    if pressedLink { return }
    super.mouseDown(with: event)
  }

  /// A click on a link (the pointer still on the cell it was pressed on, nothing selected) opens it
  /// (`TerminalLinkActions.click`): plain in the app, ⌘ outside it; with mouse reporting on only ⌘, in the app.
  override func mouseUp(with event: NSEvent) {
    let pressed = pressedCell
    let ownClick = pressedLink
    pressedCell = nil
    pressedLink = false
    openedOsc8 = false
    if !ownClick { super.mouseUp(with: event) }
    // ⌘ on an OSC 8 link: SwiftTerm opened it (`requestOpenLink`).
    if openedOsc8 { return }
    let point = convert(event.locationInWindow, from: nil)
    guard let pressed, let cell = linkHover.cellAt(point), cell == pressed, !selectionActive,
      let link = linkHover.link(at: cell),
      let external = TerminalLinkActions.click(
        mouseReporting: getTerminal().mouseMode != .off, command: event.modifierFlags.contains(.command))
    else { return }
    TerminalLinkActions.open(link.target, terminal: session.id, external: external)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow, from: nil)
    if let cell = linkHover.cellAt(point), let link = linkHover.link(at: cell) {
      return TerminalLinkActions.menu(link.target, terminal: session.id)
    }
    return super.menu(for: event)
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

/// The hovered link's underline over the terminal's cells; it takes no clicks.
private final class LinkUnderline: NSView {
  var segments: [NSRect] = [] {
    didSet { needsDisplay = true }
  }
  var color: NSColor = .labelColor

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    color.setFill()
    for segment in segments { segment.fill() }
  }
}

/// The links in a terminal's lines under the pointer (PRD F17): found as the pointer moves over a line, the worktree's
/// files checked in the background, the link under it underlined, its hint the tooltip, the pointer a hand. A line is
/// read once while the screen stays the same; output, a scroll or a resize has it read again.
@MainActor
private final class TerminalLinkHover {
  /// One line as the terminal shows it: its screen rows (a long line wraps onto several, above or below the screen
  /// too), its text and the cell of every UTF-16 offset of it, and the links found in it (paths once they are
  /// checked).
  struct LineLinks {
    var rows: ClosedRange<Int>
    var text: String
    var cells: [Int]
    var links: [TerminalLink]
    /// What the screen showed when the line was read.
    var screen: ScreenKey
  }

  struct ScreenKey: Equatable {
    var shown: Int
    var scrolled: Int
    var cols: Int
  }

  private weak var view: TerminalView?
  /// The session or panel shell whose worktree paths resolve against.
  private let terminal: String
  /// Counts the output chunks fed, so a line read before one is read again.
  private var shown = 0
  /// Where the pointer is over the view; nil once it left. A link found later is looked for here.
  private var hoverPoint: NSPoint?
  /// ⌘ is held: with mouse reporting on, only then are links shown.
  private var command = false
  /// The link under the pointer and the line it is in.
  private(set) var hovered: (line: LineLinks, link: TerminalLink)?
  /// The line read last and its links found so far.
  private var line: LineLinks?
  private var resolving: Task<Void, Never>?
  private lazy var underline: LinkUnderline = {
    let underline = LinkUnderline()
    view?.addSubview(underline)
    return underline
  }()
  #if DEBUG
    /// How many times a line was read from the buffer (the checks read it).
    private(set) var reads = 0
    var segments: [NSRect] { underline.segments }
  #endif

  init(view: TerminalView, terminal: String) {
    self.view = view
    self.terminal = terminal
  }

  func moved(to point: NSPoint, command: Bool) {
    hoverPoint = point
    self.command = command
    hover(at: point)
  }

  /// ⌘ went down or up with the pointer still: with mouse reporting on, the link under it shows or goes.
  func commandChanged(_ command: Bool) {
    guard command != self.command else { return }
    self.command = command
    if let hoverPoint { hover(at: hoverPoint) }
  }

  /// A TUI took the mouse: plain clicks and moves are its own.
  private var mouseReporting: Bool { view.map { $0.getTerminal().mouseMode != .off } ?? false }

  func exited() {
    hoverPoint = nil
    clearHover()
  }

  /// Output was fed: the link under the pointer is looked up again and stays drawn when it is the same (xterm.js's
  /// Linkifier re-asks at the last mouse position when its line is rendered).
  func outputFed() {
    shown &+= 1
    if hovered != nil, let hoverPoint { hover(at: hoverPoint) }
  }

  /// The screen cell under a point of the view (SwiftTerm's `calculateMouseHit`, without the scrollback).
  func cellAt(_ point: NSPoint) -> (row: Int, col: Int)? {
    guard let view else { return nil }
    let size = view.cell
    guard size.width > 0, size.height > 0 else { return nil }
    let terminal = view.getTerminal()
    let col = Int(point.x / size.width)
    let row = Int((view.bounds.height - point.y) / size.height)
    guard (0..<terminal.cols).contains(col), (0..<terminal.rows).contains(row) else { return nil }
    return (row, col)
  }

  /// The link drawn over a screen cell, if any.
  func link(at cell: (row: Int, col: Int)) -> TerminalLink? {
    guard let line = links(at: cell.row) else { return nil }
    return link(in: line, at: cell)
  }

  private var screenKey: ScreenKey {
    guard let terminal = view?.getTerminal() else { return ScreenKey(shown: shown, scrolled: 0, cols: 0) }
    return ScreenKey(shown: shown, scrolled: terminal.buffer.yDisp, cols: terminal.cols)
  }

  /// The links of the line at `row`: URLs at once, the worktree's files once checked (then the pointer's place is
  /// looked at again). A row of the line read last costs nothing while the screen has not changed.
  private func links(at row: Int) -> LineLinks? {
    let key = screenKey
    if let line, line.screen == key, line.rows.contains(row) { return line }
    #if DEBUG
      reads += 1
    #endif
    guard let read = view?.linkLine(at: row) else { return nil }
    if var line, line.rows == read.rows, line.text == read.text {
      line.screen = key
      self.line = line
      return line
    }
    let found = TerminalLinkActions.find(read.text)
    let next = LineLinks(rows: read.rows, text: read.text, cells: read.cells, links: found.urls, screen: key)
    line = next
    resolving?.cancel()
    let id = terminal
    resolving = Task { [weak self] in
      let files = await TerminalLinkActions.resolve(found.candidates, terminal: id)
      guard !Task.isCancelled, let self, var current = self.line, current.rows == next.rows, current.text == next.text
      else { return }
      current.links = (current.links + files).sorted { $0.start < $1.start }
      self.line = current
      if let hoverPoint { hover(at: hoverPoint) }
    }
    return next
  }

  /// The link drawn over `cell` of a line, if any.
  private func link(in line: LineLinks, at cell: (row: Int, col: Int)) -> TerminalLink? {
    guard let cols = view?.getTerminal().cols else { return nil }
    let offset = (cell.row - line.rows.lowerBound) * cols + cell.col
    return line.links.first { link in
      link.start < link.end && link.end < line.cells.count && line.cells[link.start] <= offset
        && offset < line.cells[link.end]
    }
  }

  private func hover(at point: NSPoint) {
    if mouseReporting && !command { return clearHover() }
    guard let cell = cellAt(point), let line = links(at: cell.row) else { return clearHover() }
    guard let link = link(in: line, at: cell) else { return clearHover() }
    if let hovered, hovered.link == link, hovered.line.rows == line.rows { return }
    hovered = (line, link)
    showUnderline(line, link)
    view?.toolTip = TerminalLinkActions.hint(link.target, mouseReporting: mouseReporting)
    NSCursor.pointingHand.set()
  }

  private func clearHover() {
    guard hovered != nil else { return }
    hovered = nil
    underline.segments = []
    view?.toolTip = nil
    NSCursor.iBeam.set()
  }

  /// One underline per screen row the link covers, in the text colour.
  private func showUnderline(_ line: LineLinks, _ link: TerminalLink) {
    guard let view else { return }
    let cols = view.getTerminal().cols
    let size = view.cell
    let from = line.cells[link.start]
    let to = line.cells[link.end]
    var segments: [NSRect] = []
    var offset = from
    while offset < to {
      let row = line.rows.lowerBound + offset / cols
      let col = offset % cols
      let count = min(cols - col, to - offset)
      let y = view.bounds.height - CGFloat(row + 1) * size.height
      segments.append(NSRect(x: CGFloat(col) * size.width, y: y + 1, width: CGFloat(count) * size.width, height: 1))
      offset += count
    }
    underline.frame = view.bounds
    underline.color = view.nativeForegroundColor
    underline.segments = segments
  }
}

/// The wheel over a terminal, as xterm-surface.ts `attachTuiWheel` and xterm.js route it. SwiftTerm 1.11.2 only scrolls
/// the scrollback, which the alternate screen does not have, so a full-screen program (Claude Code's `"tui":
/// "fullscreen"`, vim, less) never moved. With mouse reporting on the program gets one wheel report per row the gesture
/// covered (TuiWheel), at the cell under the pointer; on the alternate screen without it (X10 reporting has no wheel, so
/// it counts as none), ↑ / ↓ per row as xterm.js sends them, counted by TuiWheel too where xterm.js has its own count;
/// with ⇧ held or on the main screen without reporting, the scrollback moves by the rows the gesture covered, as
/// xterm.js turns a wheel event's pixels into rows (SwiftTerm's own handler moved at least a row per event and jumped
/// 3, 10 or a page by the event's size, so a trackpad swipe ran far past what the fingers covered).
@MainActor
final class TerminalWheel {
  private var state = TuiWheel.State()
  /// Scrollback rows the gesture has covered but not scrolled yet: a trackpad's points arrive in fractions of a row.
  private var scrollbackRows = 0.0

  /// Whether the wheel was handled; false leaves it to SwiftTerm (an event with no vertical movement).
  func handle(_ event: NSEvent, in view: TerminalView) -> Bool {
    let terminal = view.getTerminal()
    let reporting = terminal.mouseMode != .off && terminal.mouseMode != .x10
    guard !event.modifierFlags.contains(.shift), reporting || terminal.isCurrentBufferAlternate else {
      state = TuiWheel.State()
      return scrollScrollback(event, in: view)
    }
    scrollbackRows = 0
    // NSEvent's deltas are positive upward, the DOM's (TuiWheel's) downward; a trackpad's are points, a wheel's lines.
    let input = TuiWheel.Input(
      deltaY: -event.scrollingDeltaY, mode: event.hasPreciseScrollingDeltas ? .pixel : .line,
      timeStamp: event.timestamp * 1000)
    let cell = view.cell
    let count = TuiWheel.reportCount(
      input, &state, metrics: TuiWheel.Metrics(cellHeight: Double(cell.height), rows: terminal.rows))
    guard count > 0 else { return true }
    let up = input.deltaY < 0
    if reporting {
      let point = view.convert(event.locationInWindow, from: nil)
      // Pixels from the top left for SGR-Pixel (1016), as SwiftTerm's own mouse events give them.
      let x = min(max(point.x, 0), view.bounds.width)
      let y = view.bounds.height - min(max(point.y, 0), view.bounds.height)
      let col = cell.width > 0 ? min(max(Int(x / cell.width), 0), terminal.cols - 1) : 0
      let row = cell.height > 0 ? min(max(Int(y / cell.height), 0), terminal.rows - 1) : 0
      let flags = terminal.encodeButton(
        button: up ? 4 : 5, release: false, shift: false, meta: event.modifierFlags.contains(.option),
        control: event.modifierFlags.contains(.control))
      for _ in 0..<count {
        terminal.sendEvent(buttonFlags: flags, x: col, y: row, pixelX: Int(x), pixelY: Int(y))
      }
    } else {
      let arrow = "\u{1b}" + (terminal.applicationCursor ? "O" : "[") + (up ? "A" : "B")
      view.send(data: ArraySlice(String(repeating: arrow, count: count).utf8))
    }
    return true
  }

  /// Points from a trackpad or a Magic Mouse, lines from a notched wheel (NSEvent's deltas are positive upward); the
  /// part of a row left over waits for the next event in the same direction.
  private func scrollScrollback(_ event: NSEvent, in view: TerminalView) -> Bool {
    let delta = Double(event.scrollingDeltaY)
    guard delta != 0 else { return false }
    let cellHeight = Double(view.cell.height)
    let rows = event.hasPreciseScrollingDeltas ? (cellHeight > 0 ? delta / cellHeight : 0) : delta
    if scrollbackRows != 0, (rows > 0) != (scrollbackRows > 0) { scrollbackRows = 0 }
    scrollbackRows += rows
    let whole = Int(scrollbackRows)
    scrollbackRows -= Double(whole)
    if whole > 0 { view.scrollUp(lines: whole) } else if whole < 0 { view.scrollDown(lines: -whole) }
    return true
  }
}

#if DEBUG
  /// The layout check (`-WaviTerminalLayoutCheck`): a terminal with a full alternate screen moves into a new container
  /// as a reused session view does (TerminalSurface `makeNSView`), the container is laid out at zero and then at its
  /// size; returns the screen's rows before and after.
  @MainActor
  func terminalLayoutRoundTrip(alternate: Bool) -> (before: [String], after: [String], size: String) {
    let view = WheelCheckTerminal(columns: 80, rows: 24)
    var text = alternate ? "\u{1b}[?1049h\u{1b}[H" : ""
    for row in 1...view.getTerminal().rows {
      text += "row \(row) 中文 " + String(repeating: "x", count: 30) + (row < view.getTerminal().rows ? "\r\n" : "")
    }
    view.feed(text: text)
    func screen() -> [String] {
      let terminal = view.getTerminal()
      return (0..<terminal.rows).map { terminal.getLine(row: $0)?.screenText ?? "" }
    }
    let before = screen()
    let size = view.frame.size
    let container = Container()
    container.addSubview(view)
    container.resizeSubviews(withOldSize: .zero)
    container.setFrameSize(NSSize(width: size.width - EngineView.scrollerWidth, height: size.height))
    let terminal = view.getTerminal()
    return (before, screen(), "\(terminal.cols)x\(terminal.rows)")
  }

  /// The wheel check's terminal (`-WaviWheelCheck`): no process; what the wheel would send to it is kept in `sent`.
  final class WheelCheckTerminal: TerminalView, @preconcurrency TerminalViewDelegate {
    private let wheel = TerminalWheel()
    private(set) var sent = ""

    init(columns: Int, rows: Int) {
      super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 400))
      terminalDelegate = self
      getTerminal().resize(cols: columns, rows: rows)
      getTerminal().changeHistorySize(10_000)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The first row on screen, counted in the buffer with its scrollback.
    var topRow: Int { getTerminal().getTopVisibleRow() }

    /// A row's height in points.
    var rowHeight: CGFloat { cell.height }

    func clearSent() { sent = "" }

    override func scrollWheel(with event: NSEvent) {
      if !wheel.handle(event, in: self) { super.scrollWheel(with: event) }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += String(decoding: data, as: UTF8.self) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }
#endif

extension BufferLine {
  /// A screen row as xterm.js reads it, for the live status and the checks: a wide character once (not followed by its
  /// second cell), a cell nothing was written to as a space. Claude Code moves past the spaces between its words with
  /// `CSI n G`, so its footer read `auto\u{0}mode\u{0}on` and matched none of the screen patterns.
  fileprivate var screenText: String {
    translateToString(trimRight: true, skipNullCellsFollowingWide: true).replacingOccurrences(of: "\u{0}", with: " ")
  }
}

extension TerminalView {
  /// Whether a container of `size` holds at least one row of two columns.
  fileprivate func fits(in size: NSSize) -> Bool {
    let cell = cell
    return cell.height > 0 && size.height >= cell.height && size.width >= 2 * cell.width
  }

  /// The largest height up to `height` that is a whole number of rows.
  fileprivate func wholeRows(of height: CGFloat) -> CGFloat {
    let row = cell.height
    return row > 0 ? (height / row).rounded(.down) * row : height
  }

  /// One cell's size.
  fileprivate var cell: CGSize {
    let terminal = getTerminal()
    let size = getOptimalFrameSize().size
    guard terminal.cols > 0, terminal.rows > 0 else { return .zero }
    return CGSize(
      width: (size.width - EngineView.scrollerWidth) / CGFloat(terminal.cols),
      height: size.height / CGFloat(terminal.rows))
  }

  /// The rows a wrapped line is read over on either side of the row looked at (xterm-surface.ts `WRAPPED_ROWS_MAX`).
  fileprivate static var wrappedRowsMax: Int { 16 }

  /// The screen rows of the line `row` is part of, its text and cells (`cellText` over the rows joined). A wrapped line
  /// is read back into the scrollback above the screen and on below it while scrolled back. A wide character that did
  /// not fit at the end of a row leaves that row's last cell empty: it is no part of the text (xterm.js's
  /// `getWrappedLineTrimmedLength`), so a CJK word or path reads whole across the wrap.
  fileprivate func linkLine(at row: Int) -> (rows: ClosedRange<Int>, text: String, cells: [Int])? {
    let terminal = getTerminal()
    guard terminal.getLine(row: row) != nil else { return nil }
    let cols = terminal.cols
    let reach = Self.wrappedRowsMax
    var first = row
    while row - first < reach, terminal.getLine(screenRow: first)?.isWrapped == true,
      terminal.getLine(screenRow: first - 1) != nil
    {
      first -= 1
    }
    var last = row
    while last - row < reach, terminal.getLine(screenRow: last + 1)?.isWrapped == true { last += 1 }
    var cells: [TerminalLinks.Cell] = []
    /// Where a row's empty last cell was left out, counted in the cells kept (each moves the cells after it by one).
    var leftOut: [Int] = []
    var kept = 0
    for index in first...last {
      guard let bufferLine = terminal.getLine(screenRow: index) else { continue }
      let next = index < last ? terminal.getLine(screenRow: index + 1) : nil
      let endsEmpty =
        next.map { $0[0].width == 2 && terminal.getCharacter(for: bufferLine[cols - 1]) == "\u{0}" } ?? false
      var wide = false
      for col in 0..<cols {
        let data = bufferLine[col]
        let character = terminal.getCharacter(for: data)
        let empty = character == "\u{0}"
        if empty && (wide || (endsEmpty && col == cols - 1)) {
          if !wide { leftOut.append(kept) }
          cells.append(TerminalLinks.Cell(chars: "", width: 0))
          wide = false
          continue
        }
        let width = max(1, Int(data.width))
        cells.append(TerminalLinks.Cell(chars: empty ? "" : String(character), width: width))
        kept += width
        wide = data.width == 2
      }
    }
    var joined = TerminalLinks.cellText(cells)
    if !leftOut.isEmpty {
      joined.cells = joined.cells.map { cell in cell + leftOut.count(where: { $0 <= cell }) }
    }
    return (first...last, joined.text, joined.cells)
  }

  #if DEBUG
    /// The links of the line on screen row `row` once the worktree's files are checked (the checks read them).
    fileprivate func checkedLinks(at row: Int, terminal id: String) async -> TerminalLinkHover.LineLinks? {
      guard let read = linkLine(at: row) else { return nil }
      let found = TerminalLinkActions.find(read.text)
      let files = await TerminalLinkActions.resolve(found.candidates, terminal: id)
      return TerminalLinkHover.LineLinks(
        rows: read.rows, text: read.text, cells: read.cells,
        links: (found.urls + files).sorted { $0.start < $1.start }, screen: .init(shown: 0, scrolled: 0, cols: 0))
    }
  #endif
}

/// A terminal's colours from the system palette of an appearance (`paintSystemColors`).
private struct SystemColors: Equatable {
  let background: NSColor
  let foreground: NSColor
  /// The 16 ANSI colours, as the terminal takes them.
  let ansi: [SwiftTerm.Color]
  /// What else tells two palettes apart, as the terminal takes them: the background, the foreground and the caret's
  /// colour (the accent colour as it resolves now; the caret itself is given the dynamic colour).
  let rest: [SwiftTerm.Color]

  static func == (a: SystemColors, b: SystemColors) -> Bool { a.ansi == b.ansi && a.rest == b.rest }
}

extension TerminalView {
  /// Foreground, background, caret and the 16 ANSI colours from the system palette of the current appearance.
  fileprivate func systemColors() -> SystemColors {
    var colors: SystemColors?
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let background = NSColor.sessionColumn.usingColorSpace(.sRGB) ?? .white
      let dim = Self.blend(.secondaryLabelColor, over: background)
      let ansi: [NSColor] = [
        Self.blend(.labelColor, over: background), .systemRed, .systemGreen, .systemOrange, .systemBlue,
        .systemPurple, .systemCyan, dim,
        dim, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPink, .systemTeal,
        Self.blend(.tertiaryLabelColor, over: background),
      ]
      let foreground = Self.blend(.labelColor, over: background)
      colors = SystemColors(
        background: background, foreground: foreground, ansi: ansi.map(Self.terminalColor),
        rest: [background, foreground, .controlAccentColor].map(Self.terminalColor))
    }
    return colors!
  }

  /// Paints the colours of the current appearance (`systemColors`, or `colors` when they were just read).
  fileprivate func paintSystemColors(_ colors: SystemColors? = nil) {
    let colors = colors ?? systemColors()
    nativeBackgroundColor = colors.background
    nativeForegroundColor = colors.foreground
    caretColor = .controlAccentColor
    installColors(colors.ansi)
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
    if let batch = wheelBatch {
      wheelBatch = batch + text
      return
    }
    write(text)
  }

  fileprivate func write(_ text: String) {
    TerminalInput.typing.noteInput(session.id, text, now: TerminalInput.nowMs)
    TerminalInput.typed?(session.id, text)
    session.write(text)
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    #if DEBUG
      resizes.pty += 1
    #endif
    session.resize(cols: newCols, rows: newRows)
  }

  func setTerminalTitle(source: TerminalView, title: String) { TerminalTitles.changed?(session.id, title) }

  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

  func scrolled(source: TerminalView, position: Double) {}

  /// A link click (PRD F17 终端里的链接): an http(s) address or a worktree `.html` file opens in the session's page of
  /// the built-in browser, anything else in the system. SwiftTerm 1.11.2 reports only ⌘-click on an OSC 8 link, so
  /// that click is the one that reaches the built-in browser here.
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    openedOsc8 = true
    // SwiftTerm opens an OSC 8 link on a ⌘-click: outside Wavi, as a ⌘-click on a plain-text link (the TS).
    BrowserPages.shared.terminalLink(session: session.id, link: link, external: true)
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
    engine.inert = true
    addSubview(engine)
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The font the preview draws with (the appearance check).
  var font: NSFont { engine.font }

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
  /// The settings preview: Tab passes it by (PreviewTerminal.tsx is `inert`); its host already takes no clicks.
  /// SwiftTerm's `acceptsFirstResponder` cannot be overridden here.
  var inert = false

  override var canBecomeKeyView: Bool { inert ? false : super.canBecomeKeyView }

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
