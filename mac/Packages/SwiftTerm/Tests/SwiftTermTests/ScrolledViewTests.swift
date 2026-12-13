// Wavi: a view scrolled up into the scrollback stays where it is while output arrives (Terminal.scroll), as xterm.js's
// isUserScrolling keeps it; a view at the bottom follows the output.
import XCTest

@testable import SwiftTerm

final class ScrolledViewTests: XCTestCase {
  private final class Sink: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
  }

  private let sink = Sink()

  private func filled() -> Terminal {
    let terminal = Terminal(delegate: sink, options: TerminalOptions(cols: 80, rows: 24))
    terminal.feed(text: (1...100).map { "line \($0)" }.joined(separator: "\r\n"))
    return terminal
  }

  func testAViewAtTheBottomFollowsTheOutput() {
    let terminal = filled()
    terminal.feed(text: "\r\nmore")
    XCTAssertEqual(terminal.buffer.yDisp, terminal.buffer.yBase)
  }

  func testOutputLeavesAViewScrolledUpInPlace() {
    let terminal = filled()
    terminal.setViewYDisp(10)
    terminal.feed(text: "\r\nmore\r\nand more")
    XCTAssertEqual(terminal.buffer.yDisp, 10)
  }

  func testAViewScrolledBackDownFollowsAgain() {
    let terminal = filled()
    terminal.setViewYDisp(10)
    terminal.setViewYDisp(terminal.buffer.yBase)
    terminal.feed(text: "\r\nmore")
    XCTAssertEqual(terminal.buffer.yDisp, terminal.buffer.yBase)
  }

  func testClearingTheScrollbackWhileScrolledUpFollowsAgain() {
    let terminal = filled()
    terminal.setViewYDisp(10)
    terminal.feed(text: "\u{1b}[3J\u{1b}[2J\u{1b}[H")
    terminal.feed(text: (1...30).map { "next \($0)" }.joined(separator: "\r\n"))
    XCTAssertEqual(terminal.buffer.yDisp, terminal.buffer.yBase)
  }
}
