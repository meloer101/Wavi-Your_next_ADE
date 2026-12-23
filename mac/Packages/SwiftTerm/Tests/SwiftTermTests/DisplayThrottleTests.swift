// Wavi: output after a quiet frame, and the first output right after input, update the view on the next turn of the
// main queue instead of 1/60 s later (TerminalView.queuePendingDisplay, ROADMAP P14); output within a frame of earlier
// output, and more output after the input's first, still waits for the frame.
#if os(macOS)
import AppKit
import XCTest

@testable import SwiftTerm

@MainActor
final class DisplayThrottleTests: XCTestCase {
  /// A frame far longer than a spin, so a slow machine does not reach its end while a test expects to be within it.
  private let frame: TimeInterval = 2

  private func spin(_ seconds: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

  private func makeView() -> TerminalView {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    view.displayFrame = UInt64(frame * 1_000_000_000)
    return view
  }

  func testOutputAfterAQuietFrameUpdatesOnTheNextTurn() {
    let view = makeView()
    view.feed(text: "a")
    XCTAssertTrue(view.pendingDisplay)
    spin()
    XCTAssertFalse(view.pendingDisplay)
  }

  func testOutputWithinAFrameOfEarlierOutputWaitsForTheFrame() {
    let view = makeView()
    view.feed(text: "a")
    view.feed(text: "b")
    spin()
    // "a" updated on the next turn; "b", within a frame of it, is still waiting.
    view.feed(text: "c")
    XCTAssertTrue(view.pendingDisplay)
    spin()
    XCTAssertTrue(view.pendingDisplay)
    spin(frame + 0.1)
    XCTAssertFalse(view.pendingDisplay)
  }

  func testOutputRightAfterInputIsNotHeldForTheFrame() {
    let view = makeView()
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
