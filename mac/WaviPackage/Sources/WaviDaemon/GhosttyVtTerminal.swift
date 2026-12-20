// The headless terminal engine: libghostty-vt 1.0 (MIT, the official prebuilt C library, fetched by
// mac/fetch-vendor.sh; PRD §6.21). Everything that knows about libghostty-vt is in this file (HeadlessTerminal).
import CGhosttyVt

/// libghostty-vt prunes scrollback in whole pages and can keep fewer lines than the limit it is given (the spike kept
/// 1872 of 2000), so it is given this many more; `serialize` cuts history to the rows asked for.
private let scrollbackMargin = 1000

final class GhosttyVtTerminal: HeadlessTerminal {
  private let handle: GhosttyTerminal

  /// Nil when libghostty-vt refuses the size or cannot allocate.
  init?(cols: Int, rows: Int, scrollback: Int = mirrorScrollback) {
    var created: GhosttyTerminal?
    let result = ghostty_terminal_new(nil, &created, UInt16(clamping: cols), UInt16(clamping: rows))
    guard result == GHOSTTY_SUCCESS, let created else {
      log("ghostty_terminal_new(\(cols), \(rows)) failed: \(result)")
      return nil
    }
    handle = created
    // The byte limit (10 KB by default) would end history long before the line limit.
    var bytes = Int.max
    ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
    var lines = scrollback + scrollbackMargin
    ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
    // xterm's headless terminal keeps no images; neither does the mirror (a snapshot could not carry them anyway).
    var images: UInt64 = 0
    ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &images)
  }

  private init(adopting handle: GhosttyTerminal) { self.handle = handle }

  deinit { ghostty_terminal_free(handle) }

  var cols: Int { Int(get(GHOSTTY_TERMINAL_DATA_COLS, UInt16(0))) }
  var rows: Int { Int(get(GHOSTTY_TERMINAL_DATA_ROWS, UInt16(0))) }

  func write(_ bytes: UnsafeRawBufferPointer) {
    guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
    ghostty_terminal_vt_write(handle, base.assumingMemoryBound(to: UInt8.self), bytes.count)
  }

  func resize(cols: Int, rows: Int) {
    _ = ghostty_terminal_resize(handle, UInt16(clamping: max(1, cols)), UInt16(clamping: max(1, rows)), 0, 0)
  }

  var title: String {
    var title = GhosttyString()
    guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_TITLE, &title) == GHOSTTY_SUCCESS, let ptr = title.ptr
    else {
      return ""
    }
    return String(decoding: UnsafeBufferPointer(start: ptr, count: title.len), as: UTF8.self)
  }

  var cursor: (x: Int, y: Int)? {
    var x: UInt16 = 0
    var y: UInt16 = 0
    guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x) == GHOSTTY_SUCCESS,
      ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y) == GHOSTTY_SUCCESS
    else { return nil }
    return (Int(x), Int(y))
  }

  /// The active screen's rows, one per line, soft wraps not joined.
  func visibleRows() -> String { format(scrollback: 0, unwrapRows: false) }

  func modes() -> MirrorModes {
    var modes = MirrorModes()
    modes.applicationCursor = mode(1)
    modes.applicationKeypad = mode(66)
    modes.bracketedPaste = mode(2004)
    modes.focusEvents = mode(1004)
    modes.cursorHidden = !get(GHOSTTY_TERMINAL_DATA_CURSOR_VISIBLE, true)
    // xterm keeps one tracking mode and one encoding (the last one set); libghostty-vt keeps each DEC mode. A program
    // sets one of each, so the widest that is on stands for it.
    modes.mouseTracking =
      mode(1003) ? .any : mode(1002) ? .drag : mode(1000) ? .vt200 : mode(9) ? .x10 : .none
    modes.mouseEncoding =
      mode(1016) ? .sgrPixels : mode(1006) ? .sgr : mode(1015) ? .urxvt : mode(1005) ? .utf8 : .standard
    return modes
  }

  func serialize(scrollback: Int) -> String {
    guard get(GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, GHOSTTY_TERMINAL_SCREEN_PRIMARY) == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    else { return format(scrollback: scrollback) }
    // The formatter writes the active screen only. The primary screen is reached through a copy of the terminal that
    // leaves the alternate screen (which also puts the primary cursor back where the program saved it).
    let alternate = format(scrollback: 0)
    guard let primary = copy() else { return alternate }
    primary.write(Array("\u{1b}[?1049l".utf8))
    return primary.format(scrollback: scrollback) + "\u{1b}[?1049h\u{1b}[H" + alternate
  }

  // MARK: - libghostty-vt calls

  private func get<Value: BitwiseCopyable>(_ data: GhosttyTerminalData, _ fallback: Value) -> Value {
    var value = fallback
    return ghostty_terminal_get(handle, data, &value) == GHOSTTY_SUCCESS ? value : fallback
  }

  private func mode(_ number: UInt16) -> Bool {
    var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(number, false), value: false)
    return ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS && config.value
  }

  private func write(_ bytes: [UInt8]) { bytes.withUnsafeBytes { write($0) } }

  /// A full copy through the snapshot codec; nil when either half fails.
  private func copy() -> GhosttyVtTerminal? {
    var ptr: UnsafeMutablePointer<UInt8>?
    var len = 0
    guard ghostty_snapshot_encode_alloc(handle, nil, &ptr, &len) == GHOSTTY_SUCCESS, let ptr else { return nil }
    defer { ghostty_free(nil, ptr, len) }
    var decoder: GhosttySnapshotDecoder?
    guard ghostty_snapshot_decoder_new_buf(nil, &decoder, ptr, len) == GHOSTTY_SUCCESS else { return nil }
    defer { ghostty_snapshot_decoder_free(decoder) }
    var copied: GhosttyTerminal?
    guard ghostty_snapshot_decoder_decode(decoder, &copied) == GHOSTTY_SUCCESS, let copied else { return nil }
    return GhosttyVtTerminal(adopting: copied)
  }

  /// The active screen as VT: text and styles, soft-wrapped rows joined (so the replaying terminal wraps them itself),
  /// the last `scrollback` rows of history, and the cursor position.
  private func format(scrollback: Int, unwrapRows: Bool = true) -> String {
    var formatter: GhosttyFormatter?
    guard ghostty_formatter_terminal_new(nil, &formatter, handle) == GHOSTTY_SUCCESS else { return "" }
    defer { ghostty_formatter_free(formatter) }
    var emit = GHOSTTY_FORMATTER_FORMAT_VT
    var extras = GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRA_CURSOR)
    var trim = false
    var unwrap = unwrapRows
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras)
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim)
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
    let history = get(GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, 0)
    if history > scrollback, var selection = rows(from: history - scrollback) {
      ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
    }
    var ptr: UnsafeMutablePointer<UInt8>?
    var len = 0
    guard ghostty_formatter_format_alloc(formatter, nil, &ptr, &len) == GHOSTTY_SUCCESS, let ptr else { return "" }
    defer { ghostty_free(nil, ptr, len) }
    return withoutHyperlinks(UnsafeBufferPointer(start: ptr, count: len))
  }

  /// The screen from history row `first` (screen coordinates) to its last cell.
  private func rows(from first: Int) -> GhosttySelection? {
    let total = get(GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, 0)
    guard total > first else { return nil }
    var start = GhosttyGridRef()
    var end = GhosttyGridRef()
    guard ghostty_terminal_grid_ref(handle, point(x: 0, y: first), &start) == GHOSTTY_SUCCESS,
      ghostty_terminal_grid_ref(handle, point(x: max(0, cols - 1), y: total - 1), &end) == GHOSTTY_SUCCESS
    else { return nil }
    var selection = GhosttySelection()
    selection.start = start
    selection.end = end
    selection.rectangle = false
    return selection
  }

  private func point(x: Int, y: Int) -> GhosttyPoint {
    var point = GhosttyPoint()
    point.tag = GHOSTTY_POINT_TAG_SCREEN
    point.value.coordinate = GhosttyPointCoordinate(x: UInt16(clamping: x), y: UInt32(clamping: y))
    return point
  }
}

/// The formatter's output without OSC 8 hyperlinks (`ESC ] 8 ; params ; uri ST`, ST being `ESC \` or BEL). The TS mirror
/// drops them on input (ROADMAP L0), so its snapshots carry the text only; these match that.
func withoutHyperlinks(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
  var out: [UInt8] = []
  out.reserveCapacity(bytes.count)
  var i = 0
  let n = bytes.count
  while i < n {
    if bytes[i] == 0x1B, i + 3 < n, bytes[i + 1] == 0x5D, bytes[i + 2] == 0x38, bytes[i + 3] == 0x3B {
      var j = i + 4
      while j < n, bytes[j] != 0x07, !(bytes[j] == 0x1B && j + 1 < n && bytes[j + 1] == 0x5C) { j += 1 }
      i = j < n && bytes[j] == 0x07 ? j + 1 : min(n, j + 2)
      continue
    }
    out.append(bytes[i])
    i += 1
  }
  return String(decoding: out, as: UTF8.self)
}
