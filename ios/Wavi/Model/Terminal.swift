// A session's terminal as the phone has it (PRD F22; design docs/prd/2026-12-22-design-phone-terminal.md): the rows the
// Mac sent, and where each piece of a row goes on the grid of cells. Pure; WaviTests/TerminalTests.swift.
import Foundation

struct TerminalScreen: Equatable, Sendable {
  struct Row: Equatable, Sendable, Identifiable {
    /// Counted from the first line the terminal ever had.
    let id: Int
    var runs: [TerminalRun]
  }

  var rows: [Row] = []
  var cols = 0
  var cursor: TerminalUpdate.Cursor?
  var full = false

  /// The rows `start ..< end`: those kept, those the update brings; one never sent is blank.
  func applying(_ update: TerminalUpdate) -> TerminalScreen {
    var kept: [Int: [TerminalRun]] = [:]
    if update.reset != true { for row in rows where row.id >= update.start && row.id < update.end { kept[row.id] = row.runs } }
    for row in update.rows { kept[row.at] = row.runs }
    // A row count no Mac sends is no reason to fill the memory.
    let end = min(update.end, update.start + 2000)
    let next = (update.start..<max(update.start, end)).map { Row(id: $0, runs: kept[$0] ?? []) }
    return TerminalScreen(rows: next, cols: update.cols, cursor: update.cursor, full: update.full == true)
  }
}

/// Text drawn at one cell: a whole run when its characters are the font's own, else one character, whose glyph may come
/// from another font with another width.
struct TerminalPiece: Equatable {
  let text: String
  let col: Int
  let cells: Int
  let run: Int
}

func terminalPieces(_ runs: [TerminalRun]) -> [TerminalPiece] {
  var out: [TerminalPiece] = []
  var col = 0
  for (index, run) in runs.enumerated() {
    let width = run.has(64) ? 2 : 1
    if width == 1, run.t.utf8.allSatisfy({ $0 < 0x80 }) {
      out.append(TerminalPiece(text: run.t, col: col, cells: run.t.count, run: index))
      col += run.t.count
    } else {
      for character in run.t {
        out.append(TerminalPiece(text: String(character), col: col, cells: width, run: index))
        col += width
      }
    }
  }
  return out
}

/// The columns and rows that fit `width` × `height`, within what the Mac takes; nil before there is a size.
func terminalSize(width: CGFloat, height: CGFloat, cell: CGSize) -> (cols: Int, rows: Int)? {
  guard width > 0, height > 0, cell.width > 0, cell.height > 0 else { return nil }
  // A hair over: 51 cells that fit exactly are 51, whatever the rounding.
  let cols = Int((width / cell.width + 0.001).rounded(.down)), rows = Int((height / cell.height + 0.001).rounded(.down))
  return (min(max(cols, 20), 500), min(max(rows, 10), 500))
}

/// ANSI colours 16–255 as every terminal has them: a 6 × 6 × 6 cube, then 24 greys. Red, green, blue, 0–255.
func ansiCube(_ code: Int) -> (Int, Int, Int) {
  if code >= 232 {
    let grey = 8 + (min(code, 255) - 232) * 10
    return (grey, grey, grey)
  }
  let n = max(code, 16) - 16
  func level(_ v: Int) -> Int { v == 0 ? 0 : 55 + v * 40 }
  return (level(n / 36), level(n / 6 % 6), level(n % 6))
}
