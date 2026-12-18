// Wavi: a view scrolled up into the scrollback shows no caret, as Ghostty draws it; the caret follows the program's
// live cursor, so over the scrollback it hopped across old lines while an agent redrew its screen.
#if os(macOS)
import AppKit
import XCTest

@testable import SwiftTerm

@MainActor
final class ScrolledCaretTests: XCTestCase {
  /// 100 lines of output, the cursor 5 rows above the last one (where an agent's input box keeps it).
  private func view() -> TerminalView {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    view.feed(text: (1...100).map { "line \($0)" }.joined(separator: "\r\n") + "\u{1b}[5A")
    view.updateCursorPosition()
    return view
  }

  func testAViewAtTheBottomShowsTheCaret() {
    XCTAssertNotNil(view().caretView.superview)
  }

  func testAViewScrolledUpShowsNoCaretThoughItsRowIsInView() {
    let view = view()
    view.scrollUp(lines: 2)
    XCTAssertNil(view.caretView.superview)
  }

  func testShowingTheCursorWhileScrolledUpShowsNoCaret() {
    let view = view()
    view.scrollUp(lines: 2)
    view.feed(text: "\u{1b}[?25l\u{1b}[?25h")
    // Before the next display update, so `showCursor` itself is what keeps the caret out.
    XCTAssertNil(view.caretView.superview)
  }

  func testScrollingBackDownShowsTheCaretAgain() {
    let view = view()
    view.scrollUp(lines: 2)
    view.scrollDown(lines: 2)
    XCTAssertNotNil(view.caretView.superview)
  }
}
#endif
