// A terminal's rows on the phone (Model/Terminal.swift): kept, replaced and blank ones, and each character on its cell.
import CoreGraphics
import Foundation
import Testing
@testable import Wavi

@Suite struct TerminalTests {
  private func update(_ start: Int, _ end: Int, _ rows: [(Int, String)], reset: Bool? = nil) -> TerminalUpdate {
    TerminalUpdate(session: "s", start: start, end: end, cols: 51, reset: reset, rows: rows.map { .init(at: $0.0, runs: [TerminalRun(t: $0.1)]) })
  }
  private func texts(_ screen: TerminalScreen) -> [String] { screen.rows.map { $0.runs.map(\.t).joined() } }

  @Test func rowsAreKeptReplacedAndDropped() {
    let first = TerminalScreen().applying(update(0, 3, [(0, "a"), (1, "b"), (2, "c")], reset: true))
    #expect(texts(first) == ["a", "b", "c"])
    let next = first.applying(update(1, 4, [(2, "C"), (3, "d")]))
    #expect(texts(next) == ["b", "C", "d"] && next.rows.map(\.id) == [1, 2, 3])
    // Anew: nothing from before; a row it does not bring is blank.
    #expect(texts(next.applying(update(0, 2, [(1, "x")], reset: true))) == ["", "x"])
  }

  @Test func everyCharacterSitsOnItsCell() {
    let runs = [TerminalRun(t: "> "), TerminalRun(t: "续期", s: 64), TerminalRun(t: "│x"), TerminalRun(t: " ok")]
    let pieces = terminalPieces(runs)
    #expect(pieces.map(\.text) == ["> ", "续", "期", "│", "x", " ok"])
    #expect(pieces.map(\.col) == [0, 2, 4, 6, 7, 8] && pieces.map(\.cells) == [2, 2, 2, 1, 1, 3])
  }

  @Test func theSizeIsWhatFits() throws {
    let cell = CGSize(width: 7.2, height: 16)
    let size = try #require(terminalSize(width: 370, height: 690, cell: cell))
    #expect(size == (51, 43))
    #expect(terminalSize(width: 0, height: 690, cell: cell) == nil)
  }

  @Test func theColourCube() {
    #expect(ansiCube(16) == (0, 0, 0) && ansiCube(196) == (255, 0, 0) && ansiCube(231) == (255, 255, 255))
    #expect(ansiCube(232) == (8, 8, 8) && ansiCube(255) == (238, 238, 238))
  }
}
