// A headless terminal fed with everything a session's PTY prints, so a client that (re)attaches gets the live screen
// at once: scrollback, the alternate screen of a full-screen agent, and the input modes it switched on. Ported from
// src/pty-host/headless-mirror.ts; the terminal itself is a HeadlessTerminal (GhosttyVtTerminal.swift).
//
// `modeSequences` is ported from the TS file, which adapted it from Orca's terminal-mode-rehydrate-sequences.ts
// (https://github.com/stablyai/orca @ 37beafdd, MIT, Copyright (c) 2026 Lovecast Inc.). See THIRD_PARTY_NOTICES.md.
import WaviKit

/// Rows of scrollback kept; also the most a reattach replays (the cold-path snapshot uses the same steps).
/// `MIRROR_SCROLLBACK` of headless-mirror.ts.
let mirrorScrollback = 2000
private let screenScrollbackSteps = [mirrorScrollback, 500, 0]
/// The largest snapshot sent, in UTF-16 units (the TS limit counts JS string length).
let screenMaxChars = 2 * 1024 * 1024

enum MouseTracking: Equatable { case none, x10, vt200, drag, any }
enum MouseEncoding: Equatable { case standard, sgr, sgrPixels, urxvt, utf8 }

struct MirrorModes: Equatable {
  var applicationCursor = false
  var applicationKeypad = false
  var bracketedPaste = false
  var focusEvents = false
  var cursorHidden = false
  var mouseTracking = MouseTracking.none
  /// Nil when the engine cannot tell.
  var mouseEncoding: MouseEncoding?
}

/// The terminal engine behind a HeadlessMirror. Everything engine-specific is in the one type that implements it, so an
/// engine swap stays one file.
protocol HeadlessTerminal: AnyObject {
  var cols: Int { get }
  var rows: Int { get }
  func write(_ bytes: UnsafeRawBufferPointer)
  func resize(cols: Int, rows: Int)
  /// What xterm's SerializeAddon writes with `excludeModes`: up to `scrollback` rows of history, the primary screen and
  /// its cursor; an active alternate screen follows after `ESC[?1049h ESC[H`. No hyperlinks (the TS mirror drops them).
  func serialize(scrollback: Int) -> String
  func modes() -> MirrorModes
  /// The last OSC 0/2 title; empty when none was set.
  var title: String { get }
  /// The active screen's rows, one per line, soft wraps not joined.
  func visibleRows() -> String
  /// Cursor position within the active screen (0-indexed cells), nil when unknown.
  var cursor: (x: Int, y: Int)? { get }
}

/// Escape sequences that switch the modes back on in a fresh terminal (the screen itself, including an active alternate
/// screen, comes from `serialize`). Only what differs from a fresh terminal is emitted.
func modeSequences(_ modes: MirrorModes) -> String {
  var out = ""
  if modes.applicationCursor { out += "\u{1b}[?1h" }
  if modes.applicationKeypad { out += "\u{1b}=" }
  if modes.bracketedPaste { out += "\u{1b}[?2004h" }
  if modes.focusEvents { out += "\u{1b}[?1004h" }
  switch modes.mouseTracking {
  case .x10: out += "\u{1b}[?9h"
  case .vt200: out += "\u{1b}[?1000h"
  case .drag: out += "\u{1b}[?1002h"
  case .any: out += "\u{1b}[?1003h"
  case .none: break
  }
  // The report encoding is a mode of its own. When it cannot be read, a program that tracks the mouse is assumed to use
  // SGR: every full-screen agent we host does, and the default encoding breaks past column 223.
  let encoding = modes.mouseEncoding ?? (modes.mouseTracking == .none ? .standard : .sgr)
  switch encoding {
  case .sgr: out += "\u{1b}[?1006h"
  case .sgrPixels: out += "\u{1b}[?1016h"
  case .urxvt: out += "\u{1b}[?1015h"
  case .utf8: out += "\u{1b}[?1005h"
  case .standard: break
  }
  if modes.cursorHidden { out += "\u{1b}[?25l" }
  return out
}

/// One session's mirror. Parsing is synchronous, so a capture is exactly as of every write before it.
final class HeadlessMirror {
  private var terminal: HeadlessTerminal?
  /// UTF-16 units written so far: the stream position.
  private(set) var position = 0

  /// Nil when the engine could not make a terminal.
  init?(cols: Int, rows: Int, makeTerminal: (Int, Int) -> HeadlessTerminal? = { GhosttyVtTerminal(cols: $0, rows: $1) })
  {
    guard let terminal = makeTerminal(cols, rows) else { return nil }
    self.terminal = terminal
  }

  /// Restores the stream position after replaying a checkpoint's output tail into a fresh mirror: the session's
  /// `seq` is the position the previous daemon counted to, not the tail's length.
  func restorePosition(_ position: Int) {
    self.position = position
  }

  /// `text` is the decoded PTY output; `utf16Count` its length in UTF-16 units.
  func write(_ text: String, utf16Count: Int) {
    guard let terminal, utf16Count > 0 else { return }
    position += utf16Count
    var text = text
    text.withUTF8 { terminal.write(UnsafeRawBufferPointer($0)) }
  }

  func resize(cols: Int, rows: Int) {
    guard let terminal, cols != terminal.cols || rows != terminal.rows else { return }
    terminal.resize(cols: cols, rows: rows)
  }

  /// The screen as of everything written so far, and that stream position. `visibleOnly` leaves out scrollback:
  /// what the send loop's echo wait and draft check need, without serializing 2000 rows per read.
  func capture(visibleOnly: Bool = false) -> (seq: Int, screen: HostScreen) {
    guard let terminal else { return (position, HostScreen(data: "", cols: 0, rows: 0, modes: "")) }
    var data = ""
    for scrollback in visibleOnly ? [0] : screenScrollbackSteps {
      data = terminal.serialize(scrollback: scrollback)
      if data.utf16.count <= screenMaxChars { break }
    }
    if data.utf16.count > screenMaxChars { data = "" }
    let title = terminal.title
    return (
      position,
      HostScreen(
        data: data, cols: terminal.cols, rows: terminal.rows, modes: modeSequences(terminal.modes()),
        title: title.isEmpty ? nil : title)
    )
  }

  /// The active screen's rows, one per line, without scrollback.
  func visibleRows() -> String { terminal?.visibleRows() ?? "" }

  /// The cursor's (column, row) on the active screen, 0-indexed cells; nil when unknown.
  func cursor() -> (x: Int, y: Int)? { terminal?.cursor }

  func dispose() { terminal = nil }
}
