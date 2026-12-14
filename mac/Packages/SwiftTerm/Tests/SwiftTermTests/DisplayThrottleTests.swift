// Wavi: output after a quiet frame, and the first output right after input, update the view on the next turn of the
// main queue instead of 1/60 s later (TerminalView.queuePendingDisplay, ROADMAP P14); output within a frame of earlier
// output, and more output after the input's first, still waits for the frame.
#if os(macOS)
import AppKit
import XCTest

@testable import SwiftTerm

@MainActor
final class DisplayThrottleTests: XCTestCase {
  private func spin(_ seconds: TimeInterval = 0.003) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

  func testOutputAfterAQuietFrameUpdatesOnTheNextTurn() {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    spin(0.02)
    view.feed(text: "a")
    XCTAssertTrue(view.pendingDisplay)
    spin()
    XCTAssertFalse(view.pendingDisplay)
  }

  func testOutputWithinAFrameOfEarlierOutputWaitsForTheFrame() {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    view.feed(text: "a")
    view.feed(text: "b")
    spin()
    // "a" updated on the next turn; "b", within a frame of it, is still waiting.
    view.feed(text: "c")
    XCTAssertTrue(view.pendingDisplay)
    spin()
    XCTAssertTrue(view.pendingDisplay)
    spin(0.03)
    XCTAssertFalse(view.pendingDisplay)
  }

  func testOutputRightAfterInputIsNotHeldForTheFrame() {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    view.feed(text: "a")
    view.send(txt: "k")
    view.feed(text: "k")
    XCTAssertTrue(view.pendingEchoDisplay)
    spin()
    XCTAssertFalse(view.pendingEchoDisplay)
    // Once per input: more output in the window waits for the frame.
    view.feed(text: "more")
    XCTAssertFalse(view.pendingEchoDisplay)
    spin()
    XCTAssertTrue(view.pendingDisplay)
  }
}
#endif
