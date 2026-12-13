// Wavi: a CSI with a prefix or intermediates its handler does not read is ignored (EscapeSequenceParser
// `withoutPrefixOnly`), as xterm.js ignores an unregistered prefix / intermediates / final combination.
import XCTest

@testable import SwiftTerm

final class CsiPrefixTests: XCTestCase {
  private final class Sink: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
  }

  private let sink = Sink()

  private func cursor(after text: String) -> (col: Int, row: Int) {
    let terminal = Terminal(delegate: sink, options: TerminalOptions(cols: 80, rows: 24))
    terminal.feed(text: text)
    let at = terminal.getCursorLocation()
    return (at.x, at.y)
  }

  /// A cursor saved at the top left, then moved to row 6, column 3 (1-based 7;4).
  private let moved = "\u{1b}7\u{1b}[7;4H"

  func testKittyKeyboardSequencesLeaveTheCursor() {
    // Claude Code's startup query, then push, pop and set.
    for sequence in ["\u{1b}[?u", "\u{1b}[>1u", "\u{1b}[<u", "\u{1b}[<1u", "\u{1b}[=1;1u"] {
      let at = cursor(after: moved + sequence)
      XCTAssertEqual(at.col, 3, "column after \(sequence.debugDescription)")
      XCTAssertEqual(at.row, 6, "row after \(sequence.debugDescription)")
    }
  }

  func testXtsaveDoesNotSaveTheCursor() {
    let at = cursor(after: "\u{1b}[7;4H\u{1b}[?25s\u{1b}[1;1H\u{1b}8")
    XCTAssertEqual(at.col, 0)
    XCTAssertEqual(at.row, 0)
  }

  func testPrefixedMovesDoNothing() {
    for sequence in ["\u{1b}[>3A", "\u{1b}[?3B", "\u{1b}[ 3C", "\u{1b}[?1;1H"] {
      let at = cursor(after: moved + sequence)
      XCTAssertEqual(at.col, 3, "column after \(sequence.debugDescription)")
      XCTAssertEqual(at.row, 6, "row after \(sequence.debugDescription)")
    }
  }

  func testPlainSequencesStillWork() {
    XCTAssertEqual(cursor(after: moved + "\u{1b}[u").row, 0)
    XCTAssertEqual(cursor(after: moved + "\u{1b}8").row, 0)
    XCTAssertEqual(cursor(after: moved + "\u{1b}[2A").row, 4)
    let at = cursor(after: "\u{1b}[7;4H\u{1b}[s\u{1b}[1;1H\u{1b}[u")
    XCTAssertEqual(at.col, 3)
    XCTAssertEqual(at.row, 6)
  }
}
