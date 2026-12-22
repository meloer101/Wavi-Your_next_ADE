// The terminals phones show (PRD F22; design docs/prd/2026-12-22-design-phone-terminal.md): each takes the phone's size
// while one shows it and its own again after; ten times a second its screen, and the lines that left it since, are read
// and handed to the phone server, which sends each phone what it does not have. The phone's keys go in as the user's.
import AppKit
import SwiftTerm
import WaviKit

@MainActor
final class PhoneTerminals {
  private struct Shown {
    var size: (cols: Int, rows: Int)
    /// The first row that can have changed since the last read: that read's first screen row.
    var from: Int?
    var full = false
    var cols = 0
    var end = 0
    var clears = 0
  }

  private let terminals: Terminals
  private let read: (String, RemoteTerminal) -> Void
  private var shown: [String: Shown] = [:]
  private var reading: Task<Void, Never>?

  init(_ terminals: Terminals, read: @escaping (String, RemoteTerminal) -> Void) {
    self.terminals = terminals
    self.read = read
    // The processes outlive the app: they get their own size back while it can still say so.
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.show([:]) } }
  }

  func show(_ sizes: [String: (cols: Int, rows: Int)]) {
    for id in shown.keys where sizes[id] == nil {
      shown[id] = nil
      terminals.offPhone(id)
    }
    for (id, size) in sizes {
      // Read whole again: a phone that just came has none of it.
      shown[id] = Shown(size: size)
    }
    if shown.isEmpty {
      reading?.cancel()
      reading = nil
    } else if reading == nil {
      reading = Task { [weak self] in
        while !Task.isCancelled {
          self?.readAll()
          try? await Task.sleep(for: .milliseconds(100))
        }
      }
    }
  }

  func press(_ key: TerminalKey, in id: String) -> Bool {
    guard let terminal = terminal(id) else { return false }
    return terminals.typeFromPhone(id, key.bytes(application: terminal.applicationCursor))
  }

  /// Only a full-screen program scrolls its own view; the lines above any other are on the phone.
  func scroll(_ id: String, rows: Int) -> Bool {
    guard let terminal = terminal(id) else { return false }
    guard terminal.isCurrentBufferAlternate || terminal.mouseMode != .off else { return true }
    return terminals.wheel(id, terminal, rows: rows)
  }

  private func terminal(_ id: String) -> Terminal? {
    shown[id].flatMap { terminals.onPhone(id, cols: $0.size.cols, rows: $0.size.rows) }
  }

  private func readAll() {
    for id in shown.keys {
      guard var state = shown[id], let terminal = terminal(id) else { continue }
      let all = terminal.invariantRows
      let screen = terminal.screenRows
      let full = terminal.isCurrentBufferAlternate
      // Another size, another screen or a cleared scrollback: its rows are numbered anew.
      let reset =
        state.from.map { $0 < all.lowerBound || $0 > screen.lowerBound } ?? true || state.cols != terminal.cols
        || state.full != full || all.upperBound < state.end || state.clears != terminal.scrollbackClears
      // Never more than a phone keeps: a program can print thousands of lines between two reads.
      let newest = max(all.lowerBound, screen.upperBound - RemoteTerminal.kept)
      let from = reset ? newest : max(state.from ?? newest, newest)
      let rows = (from..<screen.upperBound).map { row in
        terminal.getScrollInvariantLine(row: row).map { Self.runs($0, terminal) } ?? []
      }
      state.from = screen.lowerBound
      (state.full, state.cols, state.end, state.clears) = (
        full, terminal.cols, all.upperBound, terminal.scrollbackClears
      )
      shown[id] = state
      read(
        id,
        RemoteTerminal(
          start: from, rows: rows, cols: terminal.cols,
          cursor: terminal.invariantCursor.map { RemoteTerminal.Cursor(at: $0.row, col: $0.col) }, full: full,
          reset: reset))
    }
  }

  /// A row as pieces of one style, without the blank cells at its end.
  static func runs(_ line: BufferLine, _ terminal: Terminal) -> [RemoteTerminal.Run] {
    var out: [RemoteTerminal.Run] = []
    var last: Attribute?
    var wide = false
    var col = 0
    while col < line.count {
      let cell = line[col]
      let isWide = cell.width == 2
      let character = terminal.getCharacter(for: cell)
      let text = character == "\u{0}" ? " " : String(character)
      if let last, last == cell.attribute, wide == isWide, !out.isEmpty {
        out[out.count - 1].text += text
      } else {
        out.append(run(text, cell.attribute, wide: isWide))
      }
      last = cell.attribute
      wide = isWide
      col += isWide ? 2 : 1
    }
    while let end = out.last, end.background == nil, !end.style.contains(.inverse), !end.style.contains(.underline) {
      let kept = String(end.text.reversed().drop { $0 == " " }.reversed())
      if !kept.isEmpty {
        out[out.count - 1].text = kept
        break
      }
      out.removeLast()
    }
    return out
  }

  private static func run(_ text: String, _ attribute: Attribute, wide: Bool) -> RemoteTerminal.Run {
    var style: RemoteTerminal.Style = wide ? .wide : []
    let pairs: [(CharacterStyle, RemoteTerminal.Style)] = [
      (.bold, .bold), (.dim, .dim), (.italic, .italic), (.underline, .underline), (.inverse, .inverse),
      (.crossedOut, .struck),
    ]
    for (from, to) in pairs where attribute.style.contains(from) { style.insert(to) }
    return RemoteTerminal.Run(
      attribute.style.contains(.invisible) ? String(repeating: " ", count: text.count) : text,
      foreground: color(attribute.fg), background: color(attribute.bg), style: style)
  }

  private static func color(_ color: Attribute.Color) -> RemoteTerminal.Color? {
    switch color {
    case .ansi256(let code): .ansi(code)
    case .trueColor(let red, let green, let blue): .rgb(red, green, blue)
    case .defaultColor, .defaultInvertedColor: nil
    }
  }
}
