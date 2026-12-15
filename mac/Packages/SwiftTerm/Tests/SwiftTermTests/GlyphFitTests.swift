// Wavi: a wide glyph whose advance is wider than its 2 cells (an emoji in Apple Color Emoji) is drawn scaled to fit
// them; CJK glyphs, which fit, and single-cell glyphs keep scale 1 (TerminalView.fittingScales).
#if os(macOS)
import AppKit
import CoreText
import XCTest

@testable import SwiftTerm

final class GlyphFitTests: XCTestCase {
  private let font = NSFont(name: "Menlo", size: 13)!
  private var cell: CGFloat { font.advancement(forGlyph: font.glyph(withName: "W")).width }

  private func scales(_ text: String, columns: Int) -> [CGFloat] {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    return runs.flatMap {
      TerminalView.fittingScales(run: $0, count: CTRunGetGlyphCount($0), columns: columns, cellWidth: cell)
    }
  }

  func testAnEmojiWiderThanItsCellsIsScaledToFit() {
    let scale = scales("😀", columns: 2)
    XCTAssertEqual(scale.count, 1)
    XCTAssertLessThan(scale[0], 1)
    XCTAssertGreaterThan(scale[0], 0.5)
  }

  func testEveryEmojiOfALineIsScaledAndItsChineseIsNot() {
    let row = scales("😀😀😀", columns: 2)
    XCTAssertEqual(row.count, 3)
    XCTAssertTrue(row.allSatisfy { $0 < 1 }, "\(row)")
    let mixed = scales("😀中🚀文", columns: 2)
    XCTAssertEqual(mixed.count, 4)
    XCTAssertLessThan(mixed[0], 1)
    XCTAssertEqual(mixed[1], 1)
    XCTAssertLessThan(mixed[2], 1)
    XCTAssertEqual(mixed[3], 1)
  }

  func testChineseAndSingleCellGlyphsKeepTheirSize() {
    XCTAssertEqual(scales("中文，", columns: 2), [1, 1, 1])
    XCTAssertEqual(scales("😀", columns: 1), [1])
    XCTAssertEqual(scales("Ab", columns: 1), [1, 1])
  }
}
#endif
