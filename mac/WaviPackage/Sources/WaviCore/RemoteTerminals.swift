// The terminals phones look at (PRD F22; design docs/prd/2026-12-22-design-phone-terminal.md): who shows which session
// at what size, the rows each has, and to each phone only the rows it does not have. The window reads the screens
// (`changed` tells it which, and at what size) and hands them over (`take`). Used by RemoteService, on its actor.
import Foundation
import WaviKit

struct RemoteTerminals {
  struct Size: Hashable, Sendable {
    var cols: Int
    var rows: Int
  }

  private struct Look {
    var session: String
    var size: Size
    /// Which look is the latest: its size is the terminal's.
    var order: Int
    /// It has nothing of the terminal yet.
    var fresh = true
  }

  private struct Screen {
    var start = 0
    var rows: [[RemoteTerminal.Run]] = []
    var cols = 0
    var cursor: RemoteTerminal.Cursor?
    var full = false
    var end: Int { start + rows.count }
  }

  private var looks: [String: Look] = [:]
  private var screens: [String: Screen] = [:]
  private var order = 0

  /// The sessions shown now, each at the size of the phone that asked last.
  var shown: [String: Size] {
    var latest: [String: Look] = [:]
    for look in looks.values where latest[look.session].map({ $0.order < look.order }) ?? true {
      latest[look.session] = look
    }
    return latest.mapValues(\.size)
  }

  mutating func show(_ connection: String, _ session: String, _ size: Size) {
    order += 1
    looks[connection] = Look(session: session, size: size, order: order)
    forgetUnseen()
  }

  /// The phone left the session, or went away.
  mutating func leave(_ connection: String) {
    looks[connection] = nil
    forgetUnseen()
  }

  private mutating func forgetUnseen() {
    let seen = Set(looks.values.map(\.session))
    screens = screens.filter { seen.contains($0.key) }
  }

  /// The window read `read` of the session's terminal: what each phone showing it is sent.
  mutating func take(_ session: String, _ read: RemoteTerminal) -> [(connection: String, event: OrderedJSON)] {
    let viewers = looks.filter { $0.value.session == session }
    guard !viewers.isEmpty else { return [] }
    let before = screens[session]
    var next = Screen()
    let anew = read.reset || before.map { read.start < $0.start || read.start > $0.end } ?? true
    if anew {
      next.start = read.start
      next.rows = read.rows
    } else if let before {
      next.start = before.start
      next.rows = Array(before.rows.prefix(read.start - before.start)) + read.rows
    }
    let extra = next.rows.count - RemoteTerminal.kept
    if extra > 0 {
      next.rows.removeFirst(extra)
      next.start += extra
    }
    (next.cols, next.cursor, next.full) = (read.cols, read.cursor, read.full)
    screens[session] = next
    let all = next.rows.enumerated().map { (at: next.start + $0.offset, runs: $0.element) }
    let changed = all.filter { row in
      guard !anew, let before, row.at >= before.start, row.at < before.end else { return true }
      return before.rows[row.at - before.start] != row.runs
    }
    let same =
      changed.isEmpty && before?.start == next.start && before?.end == next.end && before?.cursor == next.cursor
      && before?.full == next.full && before?.cols == next.cols
    var out: [(String, OrderedJSON)] = []
    for (connection, look) in viewers.sorted(by: { $0.value.order < $1.value.order }) {
      if same, !look.fresh { continue }
      looks[connection]?.fresh = false
      let whole = look.fresh || anew
      out.append(
        (
          connection,
          RemoteTerminal.event(
            session, start: next.start, end: next.end, changed: whole ? all : changed, cols: next.cols,
            cursor: next.cursor, full: next.full, reset: whole)
        ))
    }
    return out
  }
}
