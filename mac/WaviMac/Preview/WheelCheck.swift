// Debug builds only: `-WaviWheelCheck <out.json>` (with `-WaviProfile <dir>`) checks how the wheel reaches a terminal's
// program (TerminalWheel, xterm-surface.ts `attachTuiWheel`), then quits (0 when every check passed). The terminals
// have no process: the modes a program would switch on are fed to them, and what the wheel would write is read back.
// - mouse reporting on (Claude Code's `"tui": "fullscreen"`: alternate screen, 1000 / 1002 / 1003, SGR 1006): a
//   wheel notch up sends SGR wheel-up reports, as many as TuiWheel counts, down sends wheel-down, a trackpad's points
//   send reports in proportion, ⇧ sends none, legacy (non-SGR) encoding is used when SGR is off, SGR-Pixel gets the
//   pointer in pixels;
// - the alternate screen without reporting: ↑ / ↓ per row, `ESC O` under application cursor keys;
// - the main screen, and X10 reporting (no wheel in it): the scrollback moves and nothing is sent; a trackpad moves it
//   by the rows its points cover; output leaves a scrolled-up view in place.
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum WheelCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviWheelCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          var results = run()
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    /// A wheel event: `amount` lines for a notched wheel, points for a trackpad (`precise`); positive scrolls up.
    private static func wheelEvent(_ amount: Int32, precise: Bool = false, shift: Bool = false) -> NSEvent? {
      guard
        let cg = CGEvent(
          scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1, wheel1: amount, wheel2: 0,
          wheel3: 0)
      else { return nil }
      if precise { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
      if shift { cg.flags = .maskShift }
      return NSEvent(cgEvent: cg)
    }

    /// The reports TuiWheel counts for these events from a fresh state.
    private static func expected(_ events: [NSEvent], _ terminal: WheelCheckTerminal) -> Int {
      var state = TuiWheel.State()
      let height = terminal.getOptimalFrameSize().size.height / CGFloat(terminal.getTerminal().rows)
      return events.reduce(0) { total, event in
        let input = TuiWheel.Input(
          deltaY: -event.scrollingDeltaY, mode: event.hasPreciseScrollingDeltas ? .pixel : .line,
          timeStamp: event.timestamp * 1000)
        return total
          + TuiWheel.reportCount(
            input, &state, metrics: TuiWheel.Metrics(cellHeight: Double(height), rows: terminal.getTerminal().rows))
      }
    }

    private static func count(_ text: String, _ pattern: String) -> Int? {
      guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))+$") else { return nil }
      guard regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return nil }
      let one = try? NSRegularExpression(pattern: pattern)
      return one?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func terminal(_ feed: String) -> WheelCheckTerminal {
      let terminal = WheelCheckTerminal(columns: 80, rows: 24)
      terminal.feed(text: feed)
      return terminal
    }

    private static func run() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let esc = "\u{1b}"
      let fullscreen = "\(esc)[?1049h\(esc)[?1000h\(esc)[?1002h\(esc)[?1003h\(esc)[?1006h"

      // Mouse reporting, a notch up then a notch down.
      let reporting = terminal(fullscreen)
      if let up = wheelEvent(3) {
        reporting.scrollWheel(with: up)
        let want = expected([up], reporting)
        let got = count(reporting.sent, "\(esc)\\[<64;\\d+;\\d+M")
        check(
          "reporting: a notch up sends SGR wheel-up reports", want > 0 && got == want,
          "want \(want) got \(reporting.sent.debugDescription)")
      }
      reporting.clearSent()
      if let down = wheelEvent(-3) {
        reporting.scrollWheel(with: down)
        let want = expected([down], reporting)
        let got = count(reporting.sent, "\(esc)\\[<65;\\d+;\\d+M")
        check(
          "reporting: a notch down sends SGR wheel-down reports", want > 0 && got == want,
          "want \(want) got \(reporting.sent.debugDescription)")
      }

      // A trackpad: points, in proportion, the remainder carried between events.
      let trackpad = terminal(fullscreen)
      let strokes = (0..<6).compactMap { _ in wheelEvent(14, precise: true) }
      for stroke in strokes { trackpad.scrollWheel(with: stroke) }
      let wantTrackpad = expected(strokes, trackpad)
      let gotTrackpad = count(trackpad.sent, "\(esc)\\[<64;\\d+;\\d+M")
      check(
        "reporting: trackpad points send reports in proportion",
        strokes.first?.hasPreciseScrollingDeltas == true
          && wantTrackpad > 0 && gotTrackpad == wantTrackpad,
        "want \(wantTrackpad) got \(trackpad.sent.debugDescription)")

      // ⇧: nothing to the program.
      let shifted = terminal(fullscreen)
      if let up = wheelEvent(3, shift: true) { shifted.scrollWheel(with: up) }
      check("reporting: ⇧ wheel sends nothing", shifted.sent.isEmpty, shifted.sent.debugDescription)

      // Reporting without SGR: the legacy encoding (button 64 + 32 = "`").
      let legacy = terminal("\(esc)[?1049h\(esc)[?1000h")
      if let up = wheelEvent(1) { legacy.scrollWheel(with: up) }
      check(
        "reporting without SGR: legacy wheel-up report", legacy.sent.hasPrefix("\(esc)[M`"),
        legacy.sent.debugDescription)

      // SGR-Pixel (1016): the position in the view's pixels, not the cell SGR (1006) reports for the same event.
      func position(_ modes: String, _ event: NSEvent) -> [Int] {
        let view = terminal(modes)
        view.scrollWheel(with: event)
        let regex = try? NSRegularExpression(pattern: "^\(esc)\\[<64;(\\d+);(\\d+)M")
        guard let match = regex?.firstMatch(in: view.sent, range: NSRange(view.sent.startIndex..., in: view.sent))
        else { return [] }
        return (1...2).compactMap { Range(match.range(at: $0), in: view.sent).flatMap { Int(view.sent[$0]) } }
      }
      if let up = wheelEvent(1) {
        let pixels = position("\(esc)[?1049h\(esc)[?1000h\(esc)[?1016h", up)
        let cells = position(fullscreen, up)
        let bounds = WheelCheckTerminal(columns: 80, rows: 24).bounds
        check(
          "SGR-Pixel: the position is in the view's pixels",
          pixels.count == 2 && cells.count == 2 && pixels != cells && pixels[0] <= Int(bounds.width)
            && pixels[1] <= Int(bounds.height), "pixels \(pixels) cells \(cells)")
      }

      // The alternate screen without reporting: arrows.
      let alternate = terminal("\(esc)[?1049h")
      if let up = wheelEvent(3) {
        alternate.scrollWheel(with: up)
        let want = expected([up], alternate)
        check(
          "alternate screen: ↑ per row", want > 0 && count(alternate.sent, "\(esc)\\[A") == want,
          "want \(want) got \(alternate.sent.debugDescription)")
      }
      let application = terminal("\(esc)[?1049h\(esc)[?1h")
      if let down = wheelEvent(-2) {
        application.scrollWheel(with: down)
        let want = expected([down], application)
        check(
          "alternate screen, application cursor keys: ESC O B per row",
          want > 0 && count(application.sent, "\(esc)OB") == want,
          "want \(want) got \(application.sent.debugDescription)")
      }

      // The main screen: the scrollback moves, nothing is sent.
      let lines = (1...200).map { "line \($0)" }.joined(separator: "\r\n")
      let main = terminal(lines)
      let bottom = main.topRow
      if let up = wheelEvent(3) { main.scrollWheel(with: up) }
      check(
        "main screen: the scrollback moves", main.topRow < bottom && main.sent.isEmpty,
        "top \(bottom) → \(main.topRow), sent \(main.sent.debugDescription)")

      // A trackpad on the main screen: the rows its points cover, the remainder carried (not a row or more per event).
      let swiped = terminal(lines)
      let swipeBottom = swiped.topRow
      let small = (0..<12).compactMap { _ in wheelEvent(3, precise: true) }
      for stroke in small { swiped.scrollWheel(with: stroke) }
      let points = small.reduce(0.0) { $0 + Double($1.scrollingDeltaY) }
      let wantRows = Int(points / Double(swiped.rowHeight))
      check(
        "main screen: trackpad points move the scrollback by the rows they cover",
        small.first?.hasPreciseScrollingDeltas == true && wantRows > 0 && swipeBottom - swiped.topRow == wantRows,
        "\(points) points, row \(swiped.rowHeight): want \(wantRows) rows, moved \(swipeBottom - swiped.topRow)")

      // Output arriving while the scrollback is scrolled up leaves the view where it is.
      let reading = terminal(lines)
      if let up = wheelEvent(5) { reading.scrollWheel(with: up) }
      let readingTop = reading.topRow
      reading.feed(text: "\r\nnew output 1\r\nnew output 2")
      check(
        "main screen: output leaves a scrolled-up view in place",
        readingTop < swipeBottom && reading.topRow == readingTop,
        "top \(readingTop) → \(reading.topRow)")

      // X10 reporting has no wheel: the scrollback, as with no reporting.
      let x10 = terminal(lines + "\(esc)[?9h")
      let x10Bottom = x10.topRow
      if let up = wheelEvent(3) { x10.scrollWheel(with: up) }
      check(
        "X10 reporting: the scrollback moves", x10.topRow < x10Bottom && x10.sent.isEmpty,
        "top \(x10Bottom) → \(x10.topRow), sent \(x10.sent.debugDescription)")
      return results
    }
  }
#endif
