// Wavi: a program that redraws its screen hides the cursor, draws with it, then parks it and shows it again (Claude
// Code's fullscreen TUI: `?25l`, ~70 moves, `ESC[40;1H ESC[37;3H ?25h`, captured 2026-12-19). A display update in the
// middle of such a frame left the caret's frame at a mid-frame cell, and `?25h` showed it there, in the text, until
// the next display update moved it to the input line.
#if os(macOS)
import AppKit
import XCTest

@testable import SwiftTerm

@MainActor
final class RedrawCaretTests: XCTestCase {
  func testShowingTheCursorPutsTheCaretWhereTheCursorIs() {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    view.feed(text: "\u{1b}[?1049h\u{1b}[2J\u{1b}[6;3H")
    view.updateCursorPosition()
    // The frame starts: the cursor hidden and moved to draw a line far from the input.
    view.feed(text: "\u{1b}[?25l\u{1b}[2;20Hsome transcript text")
    // A display update while the frame is half written.
    view.updateCursorPosition()
    // The frame ends: the cursor back on the input line and shown.
    view.feed(text: "\u{1b}[6;3H\u{1b}[?25h")
    XCTAssertNotNil(view.caretView.superview)
    let shown = view.caretView.frame.origin
    view.updateCursorPosition()
    XCTAssertEqual(shown, view.caretView.frame.origin, "the caret showed at a mid-frame cell, not the cursor's")
  }
}
#endif
