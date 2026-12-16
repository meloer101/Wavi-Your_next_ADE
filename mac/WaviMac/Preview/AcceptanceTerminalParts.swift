// Debug builds only: AcceptanceCheck's terminal parts (cjk, switch, cjk8, tui, output, latency); see AcceptanceCheck.
#if DEBUG
  import AppKit
  import QuartzCore
  import SwiftTerm
  import SwiftUI
  import WaviCore
  import WaviKit

  /// How often the window's large views ran (Debug builds): the `switch` part checks that a session switch runs only
  /// the views that show the session, never the whole window (ROADMAP P14).
  @MainActor
  enum SwitchCounts {
    enum Part: Hashable {
      /// MainWindow's `body`, and its init (the scene making the window again).
      case window, windowInit
      /// The detail column (the session screen) and the sidebar's list.
      case detail, sidebar
      /// MainWindow's ShownFollowers, which publish the menus' commands.
      case followers
      /// The session toolbar's content (SessionToolbar): its items read the shown session, it does not.
      case toolbar
      /// A chat's screen drawn (SessionDetail), its composer drawn and its editor made, its transcript drawn, a block of
      /// it, one of your messages in it, the dispatch bars over its composer.
      case chat, composer, composerMade, transcript, block, userMessage, dispatchBars
    }

    private(set) static var counts: [Part: Int] = [:]
    /// What each window's ShownFollowers last published as the menus' commands (nil inside: none, the menus greyed), by
    /// its panes: no focused value reaches the menu bar in a launch from `open`, so the checks read it here.
    private(set) static var published: [ObjectIdentifier: WindowCommands?] = [:]

    static func publish(_ commands: WindowCommands?, for panes: PaneLayout) {
      published[ObjectIdentifier(panes)] = .some(commands)
    }

    static func note(_ part: Part) { counts[part, default: 0] += 1 }

    /// The runs since `before`.
    static func since(_ before: [Part: Int]) -> [Part: Int] {
      counts.reduce(into: [:]) { runs, entry in runs[entry.key] = entry.value - (before[entry.key] ?? 0) }
    }
  }

  extension AcceptanceRun {
    // MARK: cjk — Chinese takes 2 cells

    func cjk() async {
      guard let id = await shell(), let probe = terminalProbe(id) else { return }
      // Mixed output while the program is still running (no newline yet): the caret is where the text ends.
      let sample: [(String, Int)] = [("A", 1), ("中", 2), ("文", 2), ("B", 1), ("😀", 2), ("C", 1), ("，", 2), ("。", 2)]
      let text = sample.map(\.0).joined()
      daemon.terminal(id).write("clear; printf '@@C''JK@@ \(text)'; sleep 3\r")
      let shown = await Self.wait(10) { self.screenLines(id).contains { $0.hasPrefix("@@CJK@@ ") } }
      let caret = terminalProbe(id)
      let row = screenLines(id).firstIndex { $0.hasPrefix("@@CJK@@ ") } ?? -1
      let cells = terminalCells(id, row: row)?.cells ?? []
      let drawn = cells.dropFirst(8).filter { $0.width > 0 }.prefix(sample.count).map {
        (String($0.character), $0.width)
      }
      let expected = 8 + sample.map(\.1).reduce(0, +)
      check(
        "cjk: after `A中文B😀C，。` the caret is at column \(expected): Chinese, fullwidth punctuation and emoji 2 cells, "
          + "ASCII 1",
        shown && caret?.column == expected && caret?.row == row && drawn.map(\.0) == sample.map(\.0)
          && drawn.map(\.1) == sample.map(\.1),
        "caret column \(caret?.column ?? -1) row \(caret?.row ?? -1) (text on row \(row)); cells "
          + drawn.map { "\($0.0)=\($0.1)" }.joined(separator: " "))
      // The `sleep 3` ends before the next command.
      await Self.settle(3200)

      // A wide character that does not fit the last column wraps whole; no row holds more than its columns.
      let cols = probe.cols
      let lead = cols % 2 == 0 ? "A" : ""
      let han = Array("中文字符测试终端宽度")
      let count = cols / 2 + 2
      let line = lead + String((0..<count).map { han[$0 % han.count] })
      await run(id, "clear; printf '@@W''RAP@@\\n%s\\n' '\(line)'")
      let lines = screenLines(id)
      let top = (lines.firstIndex { $0 == "@@WRAP@@" } ?? -2) + 1
      let first = terminalCells(id, row: top)
      let second = terminalCells(id, row: top + 1)
      let firstWidth = first?.cells.reduce(0) { $0 + $1.width } ?? 0
      let lastCell = first?.cells.last
      let fitting = (cols - lead.count) / 2
      check(
        "cjk: a Chinese character that does not fit the last column wraps to the next row whole (\(cols) columns)",
        first?.cells.count == cols && firstWidth <= cols && lastCell?.width == 1
          && (lastCell?.character == " " || lastCell?.character == "\u{0}") && second?.wrapped == true
          && second?.cells.first?.character == han[fitting % han.count] && second?.cells.first?.width == 2,
        "row 1: \(first?.cells.count ?? 0) cells, widths sum \(firstWidth), last cell "
          + "\(lastCell.map { "\($0.character.unicodeScalars.map { String($0.value, radix: 16) })=\($0.width)" } ?? "none"); "
          + "row 2 wrapped \(second?.wrapped ?? false), starts \(second?.cells.first.map { "\($0.character)=\($0.width)" } ?? "none")"
      )

      // The glyphs the font cascade draws fit the 2 cells they are placed in (SwiftTerm puts each glyph at its cell).
      let cell = probe.cell
      func fits(_ glyphs: [String]) -> (advances: String, over: [String]) {
        var advances: [String] = []
        var over: [String] = []
        for glyph in glyphs {
          let advance = Self.advance(of: glyph, in: probe.font)
          advances.append("\(glyph) \(String(format: "%.2f", advance))")
          if advance > 2 * cell.width + 0.5 { over.append(glyph) }
        }
        return (advances.joined(separator: ", "), over)
      }
      let size = String(
        format: "cell %.2f × %.2f pt (2 cells %.2f), font %@ %.1f pt", cell.width, cell.height, 2 * cell.width,
        (probe.font.familyName ?? "?") as NSString, probe.font.pointSize)
      let letters = fits(["中", "文", "，", "。", "한", "あ"])
      check(
        "cjk: the font's Chinese, kana, hangul and fullwidth punctuation glyphs fit the 2 cells they are drawn in",
        letters.over.isEmpty && cell.width > 0,
        "\(size); advances \(letters.advances); wider than 2 cells: \(letters.over)")
      // Emoji are wider than 2 cells in the font (Apple Color Emoji), so what is drawn is measured: each wide glyph is
      // followed by a space, the view draws itself off screen, and the space's cell must have no ink.
      let emoji = fits(["😀", "✅", "🚀"])
      let glyphs = ["😀", "✅", "🚀", "中", "文", "，", "한"]
      await run(id, "clear; printf '@@I''NK@@\\n%s\\n' '\(glyphs.map { $0 + " " }.joined())'")
      let inkRow = (screenLines(id).firstIndex { $0 == "@@INK@@" } ?? -2) + 1
      let spill = Self.spill(id, row: inkRow, cell: cell)
      check(
        "cjk: emoji and CJK glyphs as drawn stay inside their 2 cells (the cell after each has no ink)",
        cell.width > 0 && spill.map(\.glyph) == glyphs && spill.allSatisfy { $0.own > 0.02 && $0.next < 0.002 },
        "\(size); font advances \(emoji.advances); ink in the glyph's cells / the next cell: "
          + spill.map { "\($0.glyph) \(String(format: "%.3f / %.4f", $0.own, $0.next))" }.joined(separator: ", "))
      // Wide glyphs side by side in one run (one CTLine segment): every one is fitted, not only the first. Each one's ink
      // in its own 2 cells is what it is alone (above, within 15 %: one drawn larger, or spilling into its neighbour,
      // changes it), and the cell after the run is blank.
      let runs = ["😀✅🚀", "😀中🚀文"]
      await run(id, "clear; printf '@@R''UNS@@\\n%s\\n%s\\n' '\(runs[0]) ' '\(runs[1]) '")
      let runRow = (screenLines(id).firstIndex { $0 == "@@RUNS@@" } ?? -2) + 1
      let alone = Dictionary(spill.map { ($0.glyph, $0.own) }, uniquingKeysWith: { a, _ in a })
      var runDetail: [String] = []
      var runsFit = true
      for (offset, text) in runs.enumerated() {
        let drawn = Self.spill(id, row: runRow + offset, cell: cell)
        runsFit = runsFit && drawn.map(\.glyph) == text.map(String.init) && (drawn.last?.next ?? 1) < 0.002
        for glyph in drawn {
          let reference = alone[glyph.glyph] ?? 0
          runsFit = runsFit && reference > 0 && abs(glyph.own - reference) <= 0.15 * reference
          runDetail.append("\(glyph.glyph) \(String(format: "%.3f (alone %.3f)", glyph.own, reference))")
        }
        runDetail.append("after \(text) \(String(format: "%.4f", drawn.last?.next ?? -1))")
      }
      check(
        "cjk: emoji side by side and mixed with Chinese in one line are each fitted to their 2 cells", runsFit,
        runDetail.joined(separator: ", "))
    }

    /// Draws the terminal `id` off screen (its own drawing, no screen capture) and gives, for each wide character on
    /// screen row `row`, the share of inked pixels in its 2 cells and in the cell after it.
    static func spill(_ id: String, row: Int, cell: CGSize) -> [(glyph: String, own: Double, next: Double)] {
      guard let view = terminalView(id), let cells = terminalCells(id, row: row)?.cells, row >= 0,
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      else { return [] }
      view.cacheDisplay(in: view.bounds, to: rep)
      let scale = CGFloat(rep.pixelsWide) / view.bounds.width
      let top = Int((CGFloat(row) * cell.height * scale).rounded())
      let bottom = min(rep.pixelsHigh, Int((CGFloat(row + 1) * cell.height * scale).rounded()))
      // The background: the row's last cell, which the text does not reach.
      let background = rep.colorAt(x: Int((CGFloat(cells.count - 1) + 0.5) * cell.width * scale), y: top + 1)
      func ink(_ from: Int, _ count: Int) -> Double {
        let left = Int((CGFloat(from) * cell.width * scale).rounded())
        let right = min(rep.pixelsWide, Int((CGFloat(from + count) * cell.width * scale).rounded()))
        guard right > left, bottom > top, let background else { return 0 }
        var inked = 0
        for y in top..<bottom {
          for x in left..<right {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
              let base = background.usingColorSpace(.deviceRGB)
            else { continue }
            let difference = max(
              abs(color.redComponent - base.redComponent), abs(color.greenComponent - base.greenComponent),
              abs(color.blueComponent - base.blueComponent))
            if difference > 0.15 { inked += 1 }
          }
        }
        return Double(inked) / Double((right - left) * (bottom - top))
      }
      var result: [(String, Double, Double)] = []
      var column = 0
      for (character, width) in cells {
        if width == 2 { result.append((String(character), ink(column, 2), ink(column + 2, 1))) }
        column += width
      }
      return result
    }

    /// The advance the font (its cascade for characters it lacks) gives `text`'s glyphs, in points.
    static func advance(of text: String, in font: NSFont) -> CGFloat {
      let ct = CTFontCreateForString(font as CTFont, text as CFString, CFRange(location: 0, length: text.utf16.count))
      let units = Array(text.utf16)
      var glyphs = [CGGlyph](repeating: 0, count: units.count)
      _ = CTFontGetGlyphsForCharacters(ct, units, &glyphs, units.count)
      // A character outside the BMP gets its glyph in the first of its two slots and 0 in the second.
      let drawn = glyphs.filter { $0 != 0 }
      var advances = [CGSize](repeating: .zero, count: drawn.count)
      return CGFloat(CTFontGetAdvancesForGlyphs(ct, .horizontal, drawn, &advances, drawn.count))
    }

    // MARK: switch — no blank frame

    /// terminal-flicker.spec.ts: a terminal area with under 1 % ink is a blank frame; before the run it had > 5 %.
    static let blankInk = 0.01

    func switching() async {
      var ids: [String] = []
      for n in 1...4 {
        guard let id = await shell() else { return }
        await run(
          id,
          "clear; i=1; while [ $i -le 300 ]; do echo \"SW\(n) 第${i}行 中文切换测试 ASCII \(n)\(n)\(n) 0123456789 "
            + "abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ\"; i=$((i+1)); done")
        ids.append(id)
      }
      layout.setActive(ids[0])
      await Self.settle(800)
      let ticksBefore = frames.ticks
      let missedBefore = frames.missed
      var blank: [String] = []
      var minimumBefore = 1.0
      var minimumAfter = 1.0
      var latest = 0
      var sampled = 0
      var captured = 0
      var missedAt: [Int: Int] = [:]
      var captureMs: [Double] = []
      var switchMs: [Double] = []
      for step in 0..<20 {
        let from = ids[step % 4]
        let to = ids[(step + 1) % 4]
        guard let area = terminalView(from)?.superview, area.window === window else {
          check("switch", false, "session \(from) is not on screen before the switch")
          return
        }
        let pixels = Self.pixels(area.convert(area.bounds, to: nil), in: window)
        if let image = WindowSnapshot.image(of: window) {
          minimumBefore = min(minimumBefore, await Self.ink(image, pixels))
        }
        let switched = CACurrentMediaTime()
        layout.setActive(to)
        var arrived = 0
        // Read back at each of the 8 frames; the ink is counted after them, off the main thread (counting it here, in
        // a Debug build, held the main thread so long that the display link missed frames: the check measured itself).
        var images: [(frame: Int, image: CGImage)] = []
        for frame in 1...8 {
          let missedNow = frames.missed
          await frames.next()
          if frame == 1 { switchMs.append((CACurrentMediaTime() - switched) * 1000) }
          if frames.missed > missedNow { missedAt[frame, default: 0] += 1 }
          sampled += 1
          if arrived == 0, terminalView(to)?.window === window { arrived = frame }
          let capture = CACurrentMediaTime()
          let snapshot = WindowSnapshot.image(of: window)
          captureMs.append((CACurrentMediaTime() - capture) * 1000)
          guard let image = snapshot else { continue }
          captured += 1
          images.append((frame, image))
        }
        for (frame, image) in images {
          let ink = await Self.ink(image, pixels)
          minimumAfter = min(minimumAfter, ink)
          if ink < Self.blankInk {
            blank.append("switch \(step + 1) frame \(frame): \(String(format: "%.2f", ink * 100)) %")
          }
        }
        latest = max(latest, arrived == 0 ? 99 : arrived)
        await Self.settle(150)
      }
      // What the user sees: after each of 10 more switches, the window is read back every 8 ms until the terminal area
      // differs from before the switch.
      var shownMs: [Double] = []
      for step in 0..<10 {
        let to = ids[(step + 1) % 4]
        guard let area = terminalView(ids[step % 4])?.superview else { break }
        let pixels = Self.pixels(area.convert(area.bounds, to: nil), in: window)
        guard let before = WindowSnapshot.image(of: window) else { break }
        let reference = await Self.fingerprint(before, pixels)
        let switched = CACurrentMediaTime()
        layout.setActive(to)
        while CACurrentMediaTime() - switched < 1 {
          try? await Task.sleep(for: .milliseconds(8))
          guard let image = WindowSnapshot.image(of: window) else { continue }
          if await Self.fingerprint(image, pixels) != reference {
            shownMs.append((CACurrentMediaTime() - switched) * 1000)
            break
          }
        }
        await Self.settle(200)
      }
      let ticks = frames.ticks - ticksBefore
      // Without the display link the samples are 100 ms apart and a one-frame blank goes unseen: not measured.
      let missed = frames.missed - missedBefore
      check(
        "switch: 20 switches between four full terminals composite no blank terminal frame (each sample taken at a "
          + "display frame, else not measured)",
        blank.isEmpty && captured == sampled && minimumBefore > 0.05 && latest <= 2 && ticks >= sampled && missed == 0,
        String(
          format:
            "%d frames after switches read from the window server (%d captured; display link %d ticks, %d samples "
            + "without a display frame, which fail as not measured); ink "
            + "before ≥ %.1f %%, after ≥ %.1f %% (blank < 1 %%); the new terminal in the window by frame %d; blank: %@",
          sampled, captured, ticks, missed, minimumBefore * 100, minimumAfter * 100, latest,
          (blank.isEmpty ? "none" : blank.joined(separator: ", ")) as NSString)
          + "; misses by frame after the switch \(missedAt.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }); "
          + "switch to the first frame p50 / max \(Self.median(switchMs)) / \(Int(switchMs.max() ?? 0)) ms; "
          + "window read-back p50 / max \(Self.median(captureMs)) / \(Int(captureMs.max() ?? 0)) ms; "
          + "switch to the new terminal in the read-back p50 / max \(Self.median(shownMs)) / "
          + "\(Int(shownMs.max() ?? 0)) ms (\(shownMs.count) of 10)")
      await switchCosts(terminals: ids)
    }

    /// The main thread may stall this long while a switch shows the new session (quiet machine).
    static let switchStallBudgetMs = 50
    /// The new session is complete in the window within this many display frames.
    static let switchFramesBudget = 2

    /// One switch, as the user sees it: from `setActive` to the read-back of the session area that stays the same
    /// twice in a row (the new session drawn complete; a terminal's caret left out, see `caret`), the display frames
    /// between them and the longest main-thread stall meanwhile.
    struct SwitchCost {
      var contentMs = 0.0
      /// Display frames (the display link's callbacks) from the switch to the read-back that showed the content; not
      /// the ones that came while the check went on to compare that read-back on another thread.
      var frames = 0
      var stallMs = 0
      /// The first read-back that differs from before the switch.
      var firstMs = 0.0
      /// CPU time the main thread spent from the switch to the content, the check's read-backs left out: unlike the
      /// times above, it hardly moves with the machine's load.
      var cpuMs = 0.0
      /// How often the window's large views ran from the switch to the content (SwitchCounts).
      var runs: [SwitchCounts.Part: Int] = [:]
      /// The session switched to is a terminal, and how often it drew its screen from the switch to 400 ms after it.
      var toTerminal = false
      var draws = 0
      /// The app was active and the window key as the switch began: in the background (another app in front, which a
      /// launch from `open` often leaves) the main thread runs slower, about a third in Debug builds on this Mac.
      var front = false
    }

    /// The calling thread's CPU time, in ms.
    static func threadCPU() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }

    /// The rect of a terminal's caret in the window (top-left origin, as `layout.outer`), nil for a chat. SwiftTerm's
    /// caret fades in and out without ever holding still (an eased 0.7 s opacity animation), so with it no two
    /// read-backs of a terminal are the same: the time to the content ran to the 2 s cap, and the CPU time with it.
    func caret(_ id: String) -> CGRect? {
      func find(_ view: NSView) -> NSView? {
        for sub in view.subviews {
          if String(describing: type(of: sub)) == "CaretView" { return sub }
          if let found = find(sub) { return found }
        }
        return nil
      }
      guard let view = terminalView(id), view.window === window, let caret = find(view) else { return nil }
      let rect = caret.convert(caret.bounds, to: nil)
      return CGRect(x: rect.minX, y: window.frame.height - rect.maxY, width: rect.width, height: rect.height)
    }

    func switchCost(to id: String) async -> SwitchCost? {
      let area = (rect: layout.outer, window: window.frame.size)
      guard area.rect.width > 0, let first = WindowSnapshot.image(of: window) else { return nil }
      // The caret of the session switched from, and of the one switched to once it is in the window.
      let from = layout.active().flatMap(caret)
      var last = await Self.fingerprint(first, area, leaving: [from].compactMap { $0 })
      let stalls = StallMeter()
      stalls.start()
      let runs = SwitchCounts.counts
      let cpuBefore = Self.threadCPU()
      var readBackCPU = 0.0
      let front = NSApp.isActive && window.isKeyWindow
      let switched = CACurrentMediaTime()
      layout.setActive(id)
      var changed = false
      var cost: SwitchCost?
      while CACurrentMediaTime() - switched < 2 {
        try? await Task.sleep(for: .milliseconds(4))
        let readBack = Self.threadCPU()
        let snapshot = WindowSnapshot.image(of: window)
        readBackCPU += Self.threadCPU() - readBack
        guard let image = snapshot else { continue }
        let now = CACurrentMediaTime()
        // The frames up to this read-back: the ones that come while the read-back is compared are not the switch's.
        let seen = frames.times.count(where: { $0 > switched && $0 <= now })
        let print = await Self.fingerprint(image, area, leaving: [from, caret(id)].compactMap { $0 })
        if print != last {
          let first = changed ? cost?.firstMs ?? 0 : (now - switched) * 1000
          changed = true
          cost = SwitchCost(
            contentMs: (now - switched) * 1000, frames: seen, firstMs: first,
            cpuMs: Self.threadCPU() - cpuBefore - readBackCPU, runs: SwitchCounts.since(runs), front: front)
        } else if changed {
          break
        }
        last = print
      }
      let stall = stalls.stop()
      guard changed, var done = cost else { return nil }
      done.stallMs = stall
      return done
    }

    /// `switchcost`: the switch part's timing alone, on two fresh terminals (for profiling it).
    func switchCostsAlone() async {
      var ids: [String] = []
      for n in 1...2 {
        guard let id = await shell() else { return }
        await run(id, "clear; i=1; while [ $i -le 300 ]; do echo \"SC\(n) 第${i}行 中文切换测试\"; i=$((i+1)); done")
        ids.append(id)
      }
      await switchCosts(terminals: ids)
    }

    /// Switches between terminals and GUI sessions with long transcripts (300 items each), each way six times.
    func switchCosts(terminals ids: [String]) async {
      var guis: [String] = []
      var states: [String: GuiState] = [:]
      for n in 1...2 {
        // Gemini CLI: a GUI agent (ACP) not installed here, so no agent starts and the chat holds what is put in it.
        guard
          let id = store.createGui(
            NewSessionRequest(project: project, plan: .current, agent: .agent(.gemini), ui: .gui, task: nil))
        else { break }
        layout.setActive(id)
        await Self.settle(1500)
        let chat = chats.session(id)
        var state = GuiState()
        var changes: [GuiItemChange] = []
        for i in 0..<100 {
          changes.append(GuiItemChange(index: 3 * i, item: GuiChatCheck.user("u\(i)", "第 \(n) 个会话的第 \(i) 个问题：切换要快")))
          changes.append(
            GuiItemChange(
              index: 3 * i + 1,
              item: GuiChatCheck.text(
                "t\(i)",
                // The two transcripts look different at a glance (the switch is seen by the area's pixels changing).
                n == 1
                  ? "回答 \(i)：**加粗** 和 `code`，以及一段较长的文字，让每条消息有两三行高，像真实的 agent 回复那样。\n\n"
                    + "```swift\nlet value = \(i)\nprint(value)\n```"
                  : "## Answer \(i)\n\n- one\n- two\n- three\n\n> A quoted line that is long enough to wrap once."
              )))
          changes.append(
            GuiItemChange(index: 3 * i + 2, item: GuiChatCheck.tool("c\(i)", "Bash", "ls -la src/\(i)", .ok)))
        }
        state.apply([.items(changes)])
        GuiChatMap().apply(state, context: nil, failure: nil, catalog: nil, to: chat)
        guis.append(id)
        states[id] = state

      }
      guard guis.count == 2, ids.count >= 2 else {
        check("switch: cost", false, "could not open two GUI sessions")
        return
      }
      layout.setActive(ids[0])
      await Self.settle(1500)
      var costs: [String: [SwitchCost]] = [:]
      let routes: [(String, String, String)] = [
        ("terminal → terminal", ids[0], ids[1]), ("terminal → GUI", ids[1], guis[0]), ("GUI → GUI", guis[0], guis[1]),
        ("GUI → terminal", guis[1], ids[0]),
      ]
      // For profiling (`switchcost`): one direction only, more rounds (AcceptanceCheck's header).
      let only = UserDefaults.standard.string(forKey: "WaviSwitchRoute").flatMap { Int($0) }
      let rounds = UserDefaults.standard.string(forKey: "WaviSwitchRounds").flatMap { Int($0) } ?? 6
      for _ in 0..<rounds {
        for (index, (name, from, to)) in routes.enumerated() where only == nil || only == index {
          if layout.active() != from {
            layout.setActive(from)
            await Self.settle(600)
          }
          let drawn = (terminalView(to) as? TerminalView)?.drawCount ?? 0
          var cost = await switchCost(to: to)
          await Self.settle(400)
          cost?.toTerminal = terminalView(to) != nil
          cost?.draws = ((terminalView(to) as? TerminalView)?.drawCount ?? 0) - drawn
          if let cost { costs[name, default: []].append(cost) }
        }
      }
      let expected = rounds * (only == nil ? routes.count : 1)
      var all: [SwitchCost] = []
      var lines: [String] = []
      for (name, _, _) in routes {
        let list = costs[name] ?? []
        all += list
        let content = list.map(\.contentMs)
        let firsts = list.map(\.firstMs)
        let cpu = list.map(\.cpuMs)
        let stalls = list.map { Double($0.stallMs) }
        let frames = list.map { Double($0.frames) }
        let runs = { (part: SwitchCounts.Part) in list.map { $0.runs[part] ?? 0 }.max() ?? 0 }
        let sum = { (part: SwitchCounts.Part) in list.map { $0.runs[part] ?? 0 }.reduce(0, +) }
        let screens = list.map(\.draws).reduce(0, +)
        lines.append(
          "\(name) (\(list.count)): main-thread CPU p50 \(Self.median(cpu)) / max \(Int(cpu.max() ?? 0)) ms, first change p50 \(Self.median(firsts)) / max \(Int(firsts.max() ?? 0)) ms, content p50 \(Self.median(content)) / p95 \(Self.percentile(content, 0.95)) / max "
            + "\(Int(content.max() ?? 0)) ms, frames p50 \(Self.median(frames)) / max \(Int(frames.max() ?? 0)), stall p50 "
            + "\(Self.median(stalls)) / p95 \(Self.percentile(stalls, 0.95)) / max \(Int(stalls.max() ?? 0)) ms, runs per "
            + "switch (max): window body \(runs(.window)), window init \(runs(.windowInit)), detail column "
            + "\(runs(.detail)), sidebar list \(runs(.sidebar)), toolbar \(runs(.toolbar)); in all: composers made "
            + "\(sum(.composerMade)), chats drawn \(sum(.chat)), transcripts drawn \(sum(.transcript)), terminal "
            + "screens drawn \(screens)")
      }
      let worstStall = all.map(\.stallMs).max() ?? 999
      let frames = all.map { Double($0.frames) }
      let front = all.count(where: \.front)
      check(
        "switch: terminal and GUI sessions (300-item transcripts) show complete within \(Self.switchFramesBudget) "
          + "display frames (p50) and the main thread never stalls more than \(Self.switchStallBudgetMs) ms",
        all.count == expected && worstStall <= Self.switchStallBudgetMs
          && Self.median(frames) <= Self.switchFramesBudget,
        lines.joined(separator: "; ") + "; content = the session area's read-back stays the same twice in a row; the "
          + "app was in front for \(front) of \(all.count) switches")
      // A terminal coming back into the window draws its screen once: taken out of the window and put back, its colours
      // are the same and are not painted again (painting them drops SwiftTerm's cached attributes and draws the whole
      // screen a second time; ROADMAP P14).
      let toTerminal = all.filter { $0.toTerminal }
      check(
        "switch: a terminal shown again draws its screen once",
        !toTerminal.isEmpty && toTerminal.allSatisfy { $0.draws == 1 },
        "screens drawn by each switch to a terminal, to 400 ms after it: \(toTerminal.map(\.draws))")
      // The window itself never runs again for a switch, nor the toolbar's content: only the views that show the
      // session do (ROADMAP P14).
      let windowRuns = all.map { ($0.runs[.window] ?? 0) + ($0.runs[.windowInit] ?? 0) }.max() ?? 0
      let toolbarRuns = all.map { $0.runs[.toolbar] ?? 0 }.max() ?? 0
      check(
        "switch: a session switch runs neither MainWindow's body nor its init, nor the toolbar's content (the views "
          + "showing the session do)",
        all.count == expected && windowRuns == 0 && toolbarRuns == 0,
        "most runs in one switch: window body and init \(windowRuns), toolbar \(toolbarRuns) (of \(all.count) switches)"
      )
      // Grouped by project, the sidebar's list does not run for a switch either: each row reads its own worktree's
      // shown tab, so a switch to another tab runs that row only (ROADMAP P14).
      let sidebarRuns = all.map { $0.runs[.sidebar] ?? 0 }.max() ?? 0
      check(
        "switch: grouped by project, a session switch does not run the sidebar's list (the rows whose worktree shows "
          + "another tab run)",
        all.count == expected && !store.savedSidebar.groupByStatus && sidebarRuns == 0,
        "most runs of the sidebar list in one switch: \(sidebarRuns) (of \(all.count) switches), grouped by "
          + (store.savedSidebar.groupByStatus ? "status" : "project"))
      await keptChatsStayStill(guis[0], states[guis[0]] ?? GuiState(), other: ids[1])
      await keptChatsTakeNoKeys(guis: guis, terminal: ids[0])
      // A chat shown again is the view it was (SplitArea keeps the last ones off screen): no switch makes a composer or
      // draws a transcript again. What they cost: the app's footprint with them kept, and once they are let go.
      let made = all.reduce(0) { $0 + ($1.runs[.composerMade] ?? 0) }
      let redrawn = all.reduce(0) { $0 + ($1.runs[.transcript] ?? 0) }
      let withKept = (footprint: FilesPanelCheck.footprint(), heap: Self.heapInUse())
      layout.forgetRecent()
      await Self.settle(1500)
      let withoutKept = (footprint: FilesPanelCheck.footprint(), heap: Self.heapInUse())
      check(
        "switch: a chat shown again is the one kept off screen: no switch makes its composer or draws its transcript "
          + "again",
        all.count == expected && made == 0 && redrawn == 0,
        "in \(all.count) switches: composers made \(made), transcripts drawn \(redrawn); with the \(guis.count) chats "
          + "kept off screen and once they are let go: the app's footprint \(withKept.footprint / 1_048_576) → "
          + "\(withoutKept.footprint / 1_048_576) MB, its heap in use \(withKept.heap / 1_048_576) → "
          + "\(withoutKept.heap / 1_048_576) MB")
      store.remove(guis)
    }

    /// While a chat kept off screen streams (30 item updates, a terminal shown) and the sessions' statuses change (the
    /// dispatch bars follow every session's), it runs once to draw the first change and once to stop: its transcript
    /// at most twice (its blocks with it), the chat around it, its composer and its dispatch bars at most once.
    func keptChatsStayStill(_ id: String, _ start: GuiState, other: String) async {
      guard layout.active() != id, layout.recent.contains(id) else {
        check("switch: a chat kept off screen does not follow its agent", false, "\(id) is not kept off screen")
        return
      }
      let chat = chats.session(id)
      let status = terminals.hooks.status
      var state = start
      let before = SwitchCounts.counts
      // One map for the stream, as GuiSessions keeps one per session.
      let map = GuiChatMap()
      func push() { map.apply(state, context: nil, failure: nil, catalog: nil, to: chat) }
      // The chat's own session has no agent here, so no status: another session's status changes stand in (the bars
      // read every session's), the terminal off screen seen and unseen. Only the signals that change a state count.
      var changed = 0
      var seen = false
      func signal(_ event: AgentEvent) {
        let was = (status?.state(id), status?.state(other))
        status?.signal(id, .event(event))
        seen.toggle()
        status?.signal(other, seen ? .viewed : .unviewed)
        if status?.state(id) != was.0 || status?.state(other) != was.1 { changed += 1 }
      }
      // The turn's `busy` belongs to the session's own GuiSessions entry, which writes it back whenever another writer
      // changes it: the stream here adds items only.
      signal(.promptSubmit(prompt: "stream"))
      for k in 0..<30 {
        let item = GuiChatCheck.text("streamed", "流式输出第 \(k) 段：" + String(repeating: "字", count: k))
        state.apply([.items([GuiItemChange(index: start.items.count, item: item)])])
        push()
        let input: [String: JSONValue] = ["command": .string("ls \(k)")]
        signal(
          k % 2 == 0
            ? .toolStart(tool: "Bash", input: input, agentId: nil)
            : .toolEnd(tool: "Bash", input: input, ok: true, agentId: nil))
        await Self.settle(30)
      }
      signal(.stop(message: nil, workflows: nil))
      await Self.settle(500)
      let ran = SwitchCounts.since(before)
      let runs = { (part: SwitchCounts.Part) in ran[part] ?? 0 }
      check(
        "switch: a chat kept off screen does not follow its agent: while it streams, its transcript runs at most twice "
          + "and nothing else of it runs",
        changed > 0 && runs(.transcript) <= 2 && runs(.chat) <= 1 && runs(.composer) <= 1
          && runs(.dispatchBars) <= 1 && runs(.composerMade) == 0,
        "30 item updates, \(changed) status changes: chat \(runs(.chat)), composer "
          + "\(runs(.composer)), dispatch bars \(runs(.dispatchBars)), transcript \(runs(.transcript)) (with it: "
          + "blocks \(runs(.block)), your messages \(runs(.userMessage))), composers made \(runs(.composerMade))")
    }

    /// A chat kept off screen comes back at its foot when nobody scrolled it, and takes no keys: a message being edited
    /// in it lets the keyboard go when the chat leaves the screen, and neither the key loop from the chat shown (Tab)
    /// nor, with Full Keyboard Access, its controls reach it.
    func keptChatsTakeNoKeys(guis: [String], terminal: String) async {
      let edited = guis[0]
      let chat = chats.session(edited)
      func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
      func views() -> [NSView] { window.contentView.map(all) ?? [] }
      layout.setActive(edited)
      await Self.settle(800)
      // Its items came after it appeared (setup), which leaves a chat at its top: shown again, it is at its foot.
      let foot = chatFromFoot()
      check(
        "switch: a chat kept off screen and not scrolled by hand comes back at its foot (within the 48 pt the chat "
          + "itself counts as its foot)",
        foot.map { abs($0) <= 48 } ?? false,
        "shown again \(foot.map { "\(Int($0)) pt" } ?? "no transcript found") from its foot")
      guard let user = chat.items.last(where: { if case .user = $0 { true } else { false } })?.id else {
        check("switch: a chat kept off screen takes no keys", false, "no message of yours to edit in \(edited)")
        return
      }
      // The message's edit field (an editable text view or field other than the composer): SwiftUI focuses it as it
      // appears; if not, the keyboard goes there as a click would put it.
      func editable(_ view: NSView) -> Bool {
        if let field = view as? NSTextField { return field.isEditable }
        guard let text = view as? NSTextView, !(text is ComposerTextView), !text.isFieldEditor else { return false }
        return text.isEditable
      }
      chat.editing = user
      _ = await Self.wait(3) { views().contains { editable($0) && SessionFocus.drawn($0) } }
      let edit = views().first { editable($0) && SessionFocus.drawn($0) }
      func inEdit() -> Bool {
        guard let edit, let responder = window.firstResponder as? NSView else { return false }
        return responder === edit || responder.isDescendant(of: edit)
      }
      if let edit, !(await Self.wait(1, inEdit)) { window.makeFirstResponder(edit) }
      let editing = inEdit()
      let held = window.firstResponder
      // To the other chat by the sidebar's ↑/↓, which leaves the keyboard where it is (SessionFocus.sidebarKeeps): a
      // field editor left in the edited chat would keep it there, unseen.
      SessionFocus.sidebarKeeps = guis[1]
      layout.setActive(guis[1])
      await Self.settle(800)
      SessionFocus.sidebarKeeps = nil
      // The kept chat's own views: under the first view of the edit field's that is now at no opacity.
      var container: NSView? = edit
      while let view = container, view.alphaValue != 0, !view.isHidden { container = view.superview }
      func inKept(_ view: NSView) -> Bool { container.map { view === $0 || view.isDescendant(of: $0) } ?? false }
      let after = window.firstResponder
      let leftOver = (after as? NSView).map(inKept) ?? false
      // Tab from the shown chat's composer never gets in.
      let composer = views().first { $0 is ComposerTextView && SessionFocus.drawn($0) }
      if let composer { window.makeFirstResponder(composer) }
      let start = window.firstResponder as? NSView
      var loop: [NSView] = []
      var next = start?.nextValidKeyView
      while let view = next, view !== start, loop.count < 400, !loop.contains(where: { $0 === view }) {
        loop.append(view)
        next = view.nextValidKeyView
      }
      let reached = loop.filter(inKept)
      let editKept = edit.map { $0.window === window && inKept($0) } ?? false
      // No view of the kept chat is a Tab stop (with Full Keyboard Access on, buttons and selectable text are; off, text
      // fields and text views are).
      let keptViews = container.map(all) ?? []
      let stops = keptViews.filter(\.canBecomeKeyView)
      chat.editing = nil
      // Both chats off screen again, for the memory they hold.
      layout.setActive(terminal)
      await Self.settle(800)
      func name(_ responder: NSResponder?) -> String { responder.map { String(describing: type(of: $0)) } ?? "nil" }
      check(
        "switch: a chat kept off screen takes no keys: a message being edited in it lets the keyboard go, and neither "
          + "the key loop from the chat shown nor its controls reach it",
        editing && container != nil && !leftOver && start is ComposerTextView && editKept && reached.isEmpty
          && keptViews.count > 1 && stops.isEmpty,
        "the message's edit field \(edit.map { name($0) } ?? "not drawn"), the keyboard in it \(editing) (\(name(held))); "
          + "after the switch to the other chat by the sidebar's ↑/↓ the keyboard is in \(name(after)) (in the kept chat "
          + "\(leftOver)); the edit field kept off screen \(editKept), key loop from "
          + "\(name(start)) (Full "
          + "Keyboard Access \(NSApp.isFullKeyboardAccessEnabled)) \(loop.count) views, \(reached.count) off screen; "
          + "the kept chat's views \(keptViews.count), Tab stops among them \(stops.count) "
          + "\(Set(stops.map { name($0) }).sorted())")
    }

    /// Where the shown chat's transcript is scrolled: pt from its foot (0 = at the bottom), nil without a chat.
    func chatFromFoot() -> Double? {
      func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
      let scrolls = (window.contentView.map(all) ?? []).compactMap { $0 as? NSScrollView }.filter {
        SessionFocus.drawn($0) && !($0.documentView is ComposerTextView) && $0.documentView != nil
          && ($0.documentView?.frame.height ?? 0) > 2000
      }
      guard let scroll = scrolls.first, let document = scroll.documentView else { return nil }
      let visible = scroll.contentView.bounds
      let foot = document.isFlipped ? document.frame.height - visible.maxY : visible.minY
      // Scrolled to its foot, the view shows the bottom inset (what floats over it) past the document's end.
      return Double((foot + scroll.contentInsets.bottom).rounded())
    }

    /// The bytes the app's malloc zones hold now (freed memory leaves it at once, unlike the footprint).
    static func heapInUse() -> Int {
      var stats = malloc_statistics_t()
      malloc_zone_statistics(nil, &stats)
      return Int(stats.size_in_use)
    }

    static func percentile(_ values: [Double], _ q: Double) -> Int {
      values.isEmpty ? 0 : Int(values.sorted()[min(values.count - 1, Int(q * Double(values.count)))].rounded())
    }

    /// A digest of the area's pixels, counted on a background thread; the `leaving` rects (in the window, as the area)
    /// are left out.
    static func fingerprint(
      _ image: CGImage, _ area: (rect: CGRect, window: CGSize), leaving: [CGRect] = []
    ) async -> Int {
      await Task.detached(priority: .userInitiated) {
        let scale = CGFloat(image.width) / area.window.width
        let rect = CGRect(
          x: area.rect.minX * scale, y: area.rect.minY * scale, width: area.rect.width * scale,
          height: area.rect.height * scale
        ).integral
        // The crop drawn small (its provider would be the whole window's bytes).
        let side = 128
        var data = [UInt8](repeating: 0, count: side * side * 4)
        guard let crop = image.cropping(to: rect),
          let context = CGContext(
            data: &data, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        context.interpolationQuality = .low
        context.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
        // The bitmap's rows run top to bottom, as the area's y: each rect cleared with 2 pixels round it (the scaling
        // blends its edge into its neighbours).
        let unit = (x: CGFloat(side) / area.rect.width, y: CGFloat(side) / area.rect.height)
        for left in leaving {
          let x0 = max(0, Int(((left.minX - area.rect.minX) * unit.x).rounded(.down)) - 2)
          let x1 = min(side, Int(((left.maxX - area.rect.minX) * unit.x).rounded(.up)) + 2)
          let y0 = max(0, Int(((left.minY - area.rect.minY) * unit.y).rounded(.down)) - 2)
          let y1 = min(side, Int(((left.maxY - area.rect.minY) * unit.y).rounded(.up)) + 2)
          guard x0 < x1, y0 < y1 else { continue }
          for y in y0..<y1 {
            for x in x0..<x1 { for byte in 0..<4 { data[(y * side + x) * 4 + byte] = 0 } }
          }
        }
        var hasher = Hasher()
        hasher.combine(data)
        return hasher.finalize()
      }.value
    }

    static func median(_ values: [Double]) -> Int {
      values.isEmpty ? 0 : Int(values.sorted()[values.count / 2].rounded())
    }

    /// `rect` (window points, origin bottom-left) as a rect from the window's top-left, with the window's size: what
    /// `ink` scales to a read-back's pixels.
    static func pixels(_ rect: CGRect, in window: NSWindow) -> (rect: CGRect, window: CGSize) {
      let top = window.frame.height - rect.maxY
      return (CGRect(x: rect.minX, y: top, width: rect.width, height: rect.height), window.frame.size)
    }

    /// The share of pixels in the area that differ from its most common colour, counted on a background thread.
    static func ink(_ image: CGImage, _ area: (rect: CGRect, window: CGSize)) async -> Double {
      await Task.detached(priority: .userInitiated) { inkShare(image, area.rect, window: area.window) }.value
    }

    nonisolated static func inkShare(_ image: CGImage, _ rect: CGRect, window: CGSize) -> Double {
      let scale = CGFloat(image.width) / window.width
      let pixels = CGRect(
        x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale
      ).integral
      guard let crop = image.cropping(to: pixels) else { return 0 }
      // Every second pixel each way is enough for a share.
      let width = max(1, crop.width / 2)
      let height = max(1, crop.height / 2)
      var data = [UInt8](repeating: 0, count: width * height * 4)
      guard
        let context = CGContext(
          data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return 0 }
      context.interpolationQuality = .none
      context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
      var counts: [Int: Int] = [:]
      for i in stride(from: 0, to: data.count, by: 4) {
        counts[Int(data[i] >> 3) << 10 | Int(data[i + 1] >> 3) << 5 | Int(data[i + 2] >> 3), default: 0] += 1
      }
      guard let mode = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
      let background = [(mode >> 10) & 31, (mode >> 5) & 31, mode & 31].map { $0 << 3 | 4 }
      var inked = 0
      for i in stride(from: 0, to: data.count, by: 4) {
        let difference = max(
          abs(Int(data[i]) - background[0]), abs(Int(data[i + 1]) - background[1]),
          abs(Int(data[i + 2]) - background[2]))
        if difference > 40 { inked += 1 }
      }
      return Double(inked) / Double(width * height)
    }

    // MARK: cjk8 — eight sessions printing Chinese at once

    /// Proposed (no Electron budget): the UI may not freeze for more than 100 ms (six frames) while eight sessions
    /// print at full speed.
    static let streamStallBudgetMs = 100
    static let cjkLines = 3000

    func eightSessions() async {
      let script = write("cjk8.sh", Self.cjkScript)
      var ids: [String] = []
      for _ in 1...8 {
        guard let id = await shell() else { return }
        ids.append(id)
      }
      layout.setActive(ids[0])
      await Self.settle(800)
      let stalls = StallMeter()
      stalls.start()
      let started = CACurrentMediaTime()
      for (index, id) in ids.enumerated() {
        daemon.terminal(id).write("clear; /bin/sh '\(script)' \(index + 1) \(Self.cjkLines)\r")
      }
      let done = await Self.wait(120) {
        ids.enumerated().allSatisfy { self.screen($0.element).contains("@@CJK8-\($0.offset + 1)@@") }
      }
      let elapsed = Self.ms(CACurrentMediaTime() - started)
      let stall = stalls.stop()
      var problems: [String] = []
      var verified = 0
      for (index, id) in ids.enumerated() {
        let k = index + 1
        var next = 1
        var wrong = 0
        for line in terminalLines(id) ?? [] {
          guard line.hasPrefix("S\(k) L") else { continue }
          let trimmed = line.trimmingCharacters(in: .whitespaces)
          if trimmed == Self.cjkPayload(k, next) {
            next += 1
          } else {
            wrong += 1
            if wrong <= 2 { problems.append("session \(k) line \(next): \(trimmed.prefix(80))") }
          }
        }
        if next - 1 == Self.cjkLines && wrong == 0 {
          verified += 1
        } else {
          problems.append("session \(k): \(next - 1) of \(Self.cjkLines) lines in order, \(wrong) wrong")
        }
      }
      check(
        "cjk8: eight sessions printing \(Self.cjkLines) coloured Chinese lines each at once: every line arrives in order "
          + "and intact",
        done && verified == 8, "\(verified)/8 sessions complete in \(elapsed) ms; \(problems.joined(separator: "; "))")
      check(
        "cjk8: the main thread never stalls more than \(Self.streamStallBudgetMs) ms while they print",
        done && stall <= Self.streamStallBudgetMs,
        "longest stall \(stall) ms over \(elapsed) ms; budget \(Self.streamStallBudgetMs) ms (proposed, six frames)")
    }

    // MARK: tui — full-screen programs

    func tuis() async {
      guard let id = await shell() else { return }
      let file = write("tui.txt", (1...400).map { String(format: "line %04d 中文行", $0) }.joined(separator: "\n") + "\n")
      // vim: `:echo &columns &lines` on its last row after each resize says it took the new size.
      await tui(
        id, "vim", launch: "vim -u NONE -N -n -i NONE '\(file)'", ready: { $0.contains("line 0001") },
        resized: { [self] probe in
          daemon.terminal(id).write("\u{1b}:echo &columns &lines\r")
          return await Self.wait(5) {
            self.screenLines(id)[safe: probe.rows - 1]?.trimmingCharacters(in: .whitespaces)
              == "\(probe.cols) \(probe.rows)"
          }
        }, quit: "\u{1b}:q!\r")
      // less: the file down to the row above its prompt, the prompt on the last row.
      await tui(
        id, "less", launch: "LESS= less '\(file)'", ready: { $0.contains("line 0001") },
        resized: { [self] probe in
          await Self.wait(5) {
            let lines = self.screenLines(id)
            return lines[safe: probe.rows - 2]?.hasPrefix(String(format: "line %04d", probe.rows - 1)) == true
              && lines[safe: probe.rows - 1]?.isEmpty == false
          }
        }, quit: "q")
      // top: its header redrawn for the new size.
      await tui(
        id, "top", launch: "top -s 1", ready: { $0.contains("PID") && $0.contains("Processes:") },
        resized: { [self] _ in
          try? await Task.sleep(for: .milliseconds(1500))
          return await Self.wait(5) { self.screenLines(id).first?.hasPrefix("Processes:") == true }
        }, quit: "q")
      let htop = ["/opt/homebrew/bin/htop", "/usr/local/bin/htop"].first {
        FileManager.default.isExecutableFile(atPath: $0)
      }
      if let htop {
        await tui(
          id, "htop", launch: "'\(htop)'", ready: { $0.contains("PID") },
          resized: { [self] probe in
            try? await Task.sleep(for: .milliseconds(1500))
            return await Self.wait(5) { self.screenLines(id).contains { $0.contains("PID") } && probe.alternate }
          }, quit: "q")
      } else {
        check("tui: htop", true, "skipped: htop is not installed (/opt/homebrew/bin, /usr/local/bin)")
      }
    }

    /// Runs a full-screen program: it draws on the alternate screen, follows the window getting smaller and larger
    /// again (`resized` says it redrew for the probe's size), and quitting restores the shell's screen with what was on
    /// it before.
    private func tui(
      _ id: String, _ name: String, launch: String, ready: @escaping (String) -> Bool,
      resized: @MainActor (TerminalProbe) async -> Bool, quit: String
    ) async {
      await run(id, "clear; echo '@@T''UI-\(name)@@'")
      let marker = "@@TUI-\(name)@@"
      daemon.terminal(id).write("\(launch)\r")
      let drawn = await Self.wait(10) { (terminalProbe(id)?.alternate ?? false) && ready(self.screen(id)) }
      let cols = terminalProbe(id)?.cols ?? 0
      var sizes: [String] = []
      var followed = true
      for size in [NSSize(width: 1100, height: 680), Self.size] {
        let before = terminalProbe(id)?.cols ?? 0
        window.setContentSize(size)
        let changed = await Self.wait(5) { (terminalProbe(id)?.cols ?? before) != before }
        guard changed, let probe = terminalProbe(id) else {
          followed = false
          sizes.append("no resize at \(Int(size.width))×\(Int(size.height))")
          continue
        }
        let ok = await resized(probe)
        followed = followed && ok
        sizes.append("\(probe.cols)×\(probe.rows) \(ok ? "redrawn" : "not redrawn")")
      }
      daemon.terminal(id).write(quit)
      let restored = await Self.wait(10) {
        guard let probe = terminalProbe(id), !probe.alternate else { return false }
        let lines = self.screenLines(id)
        guard let at = lines.firstIndex(of: marker) else { return false }
        return probe.row > at
      }
      check(
        "tui: \(name) draws on the alternate screen, follows a resize and quits back to the shell's screen",
        drawn && followed && restored,
        "drawn \(drawn) at \(cols) columns; resized \(sizes.joined(separator: ", ")); restored \(restored); screen "
          + (restored ? "" : screen(id).suffix(300).debugDescription))
      if !restored {
        daemon.terminal(id).write("\u{3}\u{1b}:q!\rq")
        await Self.settle(1000)
      }
    }

    // MARK: panel — the right panel and the sidebar over a full-screen program

    /// Opening and closing the right panel (MainWindow, 0.3 s) and hiding and showing the sidebar (the split view's
    /// column animation) animate the session column's width: each animation resizes the terminal's buffer once and
    /// sends its PTY one size, the final one, after the animation's frames (vim counts the SIGWINCHes it handled with
    /// `VimResized`), and vim redraws at that size (its `&columns &lines`, its first row wrapped there). A window live
    /// resize that starts during either animation is the user's and the terminal follows it.
    func panelOverTui() async {
      guard let id = await shell() else { return }
      let line = { (n: Int) in String(format: "line %04d ", n) + String(repeating: "abcdefghij", count: 30) }
      let file = write("panel.txt", (1...200).map(line).joined(separator: "\n") + "\n")
      InspectorPanels.shared.set(id, nil)
      daemon.terminal(id).write("vim -u NONE -N -n -i NONE '\(file)'\r")
      let drawn = await Self.wait(10) {
        (terminalProbe(id)?.alternate ?? false) && self.screen(id).contains("line 0001")
      }
      daemon.terminal(id).write("\u{1b}:let g:n = 0 | autocmd VimResized * let g:n += 1\r")
      await Self.settle(500)
      let open = { InspectorPanels.shared.set(id, .files) }
      let close = { InspectorPanels.shared.set(id, nil) }
      // The window's own ⌃⌘S (WindowCommands), as the menu, the toolbar button and the detail's toggle run it.
      let sidebar: () -> Void = { (SwitchCounts.published[ObjectIdentifier(self.layout)] ?? nil)?.toggleSidebar() }
      typealias Step = (name: String, drag: Bool, run: () -> Void)
      let groups: [(check: String, steps: [Step])] = [
        (
          "panel: opening and closing the right panel over vim resizes its buffer and PTY once each, after the "
            + "animation, to the final size",
          [("open", false, open), ("close", false, close)]
        ),
        (
          "panel: hiding and showing the sidebar over vim resizes its buffer and PTY once each, after the animation, "
            + "to the final size",
          [("hide sidebar", false, sidebar), ("show sidebar", false, sidebar)]
        ),
        (
          "panel: a window live resize that starts during the right panel's or the sidebar's animation resizes the "
            + "terminal with the drag",
          [
            ("open, window dragged", true, open), ("close", false, close),
            ("hide sidebar, window dragged", true, sidebar), ("show sidebar", false, sidebar),
          ]
        ),
      ]
      for group in groups {
        var pass = drawn
        var steps: [String] = []
        for step in group.steps {
          let result =
            step.drag
            ? await dragStep(id, step.name, line(1), step.run) : await widthStep(id, step.name, line(1), step.run)
          // In the drag group the other steps only put the panel and the sidebar back.
          if step.drag || !group.steps.contains(where: \.drag) { pass = pass && result.pass }
          steps.append(result.detail)
        }
        check(group.check, pass, "drawn \(drawn); " + steps.joined(separator: "; "))
      }
      InspectorPanels.shared.set(id, nil)
      daemon.terminal(id).write("\u{1b}:q!\r")
    }

    /// The window's own animations of the column's width take 0.25–0.4 s; a resize at their start lands within a frame.
    static let afterAnimationMs = 200

    /// One animation of the column's width over vim (panelOverTui): `run` starts it.
    private func widthStep(_ id: String, _ name: String, _ first: String, _ run: () -> Void) async -> (
      pass: Bool, detail: String
    ) {
      let before = terminalResizes(id) ?? TerminalResizes()
      let cols = terminalProbe(id)?.cols ?? 0
      let started = CACurrentMediaTime()
      run()
      // The animation and a spring's tail, then vim's answer to the size it got.
      await Self.settle(1500)
      let after = terminalResizes(id) ?? TerminalResizes()
      guard let size = await vimSize(id, first) else { return (false, "\(name): no terminal") }
      let buffer = after.buffer - before.buffer
      let pty = after.pty - before.pty
      let last = Self.ms(after.last - started)
      return (
        buffer == 1 && pty == 1 && last >= Self.afterAnimationMs && size.cols != cols && size.vim == "1 \(size.wanted)"
          && size.redrawn,
        "\(name): \(cols) → \(size.cols) columns, buffer resized \(buffer)×, PTY \(pty)×, the last \(last) ms after the "
          + "toggle (at least \(Self.afterAnimationMs)); vim's `g:n &columns &lines` \"\(size.vim)\" (want \"1 "
          + "\(size.wanted)\"), first rows \(size.redrawn ? "wrapped at the new width" : "not redrawn: \(size.rows)")"
      )
    }

    /// One animation of the column's width with a window live resize that starts 60 ms into it: the user's drag of the
    /// window's bottom-right corner, posted as mouse events that AppKit's own resize tracking reads, 120 pt narrower in
    /// 20 steps over 0.4 s. The terminal follows the drag (its buffer resizes while the window is in live resize, from
    /// before the animation's end) and vim ends at the final size. The window gets its size back afterwards.
    private func dragStep(_ id: String, _ name: String, _ first: String, _ run: () -> Void) async -> (
      pass: Bool, detail: String
    ) {
      let frame = window.frame
      let started = CACurrentMediaTime()
      var last = terminalResizes(id)?.buffer ?? 0
      run()
      await Self.settle(60)
      let corner = NSPoint(x: frame.width - 2, y: 2)
      let post = { [window] (type: NSEvent.EventType, x: CGFloat) in
        let event = NSEvent.mouseEvent(
          with: type, location: NSPoint(x: x, y: corner.y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 1)
        if let event { NSApp.postEvent(event, atStart: false) }
      }
      post(.leftMouseDown, corner.x)
      // When the buffer resized while the window was in live resize, in ms after the toggle.
      var followed: [Int] = []
      for step in 1...20 {
        await Self.settle(20)
        post(.leftMouseDragged, corner.x - CGFloat(step * 6))
        let now = terminalResizes(id)?.buffer ?? 0
        if window.inLiveResize, now > last { followed.append(Self.ms(CACurrentMediaTime() - started)) }
        last = now
      }
      post(.leftMouseUp, corner.x - 120)
      await Self.settle(1500)
      let dragged = frame.width - window.frame.width
      let size = await vimSize(id, first)
      window.setContentSize(Self.size)
      await Self.settle(800)
      daemon.terminal(id).write("\u{1b}:let g:n = 0\r")
      await Self.settle(300)
      guard let size else { return (false, "\(name): no terminal") }
      let pass =
        dragged >= 60 && followed.count >= 2 && (followed.first ?? .max) < Self.afterAnimationMs + 50
        && size.vim.hasSuffix(" \(size.wanted)") && size.redrawn
      return (
        pass,
        "\(name): the window \(Int(dragged)) pt narrower, the buffer resized during the drag at \(followed) ms after the "
          + "toggle (at least 2, the first before \(Self.afterAnimationMs + 50)), \(size.cols) columns at the end; vim's "
          + "`g:n &columns &lines` \"\(size.vim)\" (want \"… \(size.wanted)\"), first rows "
          + (size.redrawn ? "wrapped at the new width" : "not redrawn: \(size.rows)")
      )
    }

    /// vim's own idea of its size (`&columns &lines`, with the SIGWINCHes it handled, `g:n`) against the grid's, and
    /// the file's first line wrapped at the grid's width in its first two rows.
    private func vimSize(_ id: String, _ first: String) async -> (
      cols: Int, wanted: String, vim: String, redrawn: Bool, rows: [String]
    )? {
      guard let probe = terminalProbe(id) else { return nil }
      daemon.terminal(id).write("\u{1b}:echo g:n &columns &lines\r")
      let answer = { self.screenLines(id)[safe: probe.rows - 1]?.trimmingCharacters(in: .whitespaces) ?? "" }
      _ = await Self.wait(5) { answer().range(of: #"^\d+ \d+ \d+$"#, options: .regularExpression) != nil }
      // Only the grid's columns are read: the alternate screen keeps a narrowed row's cells past them (SwiftTerm trims
      // rows only where it reflows).
      let rows = screenLines(id).prefix(2).map { String($0.prefix(probe.cols)) }
      let wrapped = Array(first)
      let redrawn =
        rows == [String(wrapped[..<probe.cols]), String(wrapped[probe.cols..<min(2 * probe.cols, wrapped.count)])]
      let vim = answer()
      daemon.terminal(id).write("\u{1b}:let g:n = 0\r")
      await Self.settle(300)
      return (probe.cols, "\(probe.cols) \(probe.rows)", vim, redrawn, rows)
    }

    // MARK: output — 10 MB

    /// Proposed (no Electron budget): 10 MB through one shown terminal ends within 15 s and the UI never stops for more
    /// than 250 ms.
    static let bigOutputBudgetMs = 15_000
    static let bigOutputStallBudgetMs = 250

    func bigOutput() async {
      var text = ""
      var lines = 0
      let target = 10 * 1024 * 1024
      var bytes = 0
      while bytes < target {
        lines += 1
        let line = String(
          format: "B%07d 中文大输出测试 0123456789 abcdefghijklmnopqrstuvwxyz 全角，标点。\u{1b}[3%dmcolour\u{1b}[0m\n",
          lines, lines % 6 + 1)
        bytes += line.utf8.count
        text += line
      }
      let file = write("big.txt", text)
      guard let id = await shell() else { return }
      await Self.settle(500)
      let stalls = StallMeter()
      stalls.start()
      let started = CACurrentMediaTime()
      daemon.terminal(id).write("clear; cat '\(file)'; echo '@@B''IG@@'\r")
      let done = await Self.wait(120) { self.screen(id).contains("@@BIG@@") }
      let elapsed = Self.ms(CACurrentMediaTime() - started)
      let stall = stalls.stop()
      // The last lines arrived, in order, with nothing missing between them.
      let tail = (terminalLines(id) ?? [])
        .compactMap { line -> Int? in
          guard line.hasPrefix("B"), line.count > 8 else { return nil }
          return Int(line.dropFirst().prefix(7))
        }
      let lastLines = tail.suffix(5000)
      let contiguous = zip(lastLines, lastLines.dropFirst()).allSatisfy { $1 == $0 + 1 }
      check(
        "output: 10 MB (\(lines) lines) through a shown terminal ends within \(Self.bigOutputBudgetMs / 1000) s, nothing "
          + "lost at the end",
        done && elapsed <= Self.bigOutputBudgetMs && lastLines.last == lines && contiguous,
        "\(bytes / 1024) KiB in \(elapsed) ms (\(elapsed > 0 ? bytes / 1024 * 1000 / elapsed / 1024 : 0) MB/s); last line "
          + "\(lastLines.last ?? -1) of \(lines), the last \(lastLines.count) contiguous \(contiguous); budget "
          + "\(Self.bigOutputBudgetMs) ms (proposed)")
      check(
        "output: the main thread never stalls more than \(Self.bigOutputStallBudgetMs) ms during the 10 MB",
        done && stall <= Self.bigOutputStallBudgetMs,
        "longest stall \(stall) ms; budget \(Self.bigOutputStallBudgetMs) ms (proposed)")
    }

    // MARK: latency — typing in a 2×2 split

    /// PRD §1.3 / F20: input latency < 16 ms (p50, the e2e's measure).
    static let latencyBudgetMs = 16

    func splitLatency() async {
      guard let repo, let node else {
        check(
          "latency", false,
          "launch with -WaviAcceptanceRepo <checkout> (e2e/cjk-agent.mjs) and -WaviAcceptanceNode <node>")
        return
      }
      let agent = (repo as NSString).appendingPathComponent("e2e/cjk-agent.mjs")
      var ids: [String] = []
      for _ in 1...4 {
        guard let id = await shell() else { return }
        ids.append(id)
      }
      agentSessions.formUnion(ids)
      layout.load(
        PaneView(
          split: .split(
            dir: .row,
            children: [
              .split(dir: .column, children: [.pane(id: ids[0]), .pane(id: ids[2])], sizes: [0.5, 0.5]),
              .split(dir: .column, children: [.pane(id: ids[1]), .pane(id: ids[3])], sizes: [0.5, 0.5]),
            ], sizes: [0.5, 0.5]),
          activeSessionId: ids[0]))
      await Self.settle(1500)
      for (index, id) in ids.enumerated() {
        daemon.terminal(id).write("clear; exec '\(node)' '\(agent)' \(index + 1) 40 agent\r")
      }
      let ready = await Self.wait(20) {
        ids.enumerated().allSatisfy { self.screen($0.element).contains("@@ready \($0.offset + 1)@@") }
      }
      guard ready else {
        check(
          "latency: four panes run the fake agent", false, ids.map { screen($0).suffix(60) }.joined(separator: " | "))
        return
      }
      let focused = ids[0]
      focusTerminalView(focused)
      TerminalChanges.watch(focused)
      var typed = 0
      let idle = await SplitCheck.latency(window, focused, typed: &typed)
      for id in ids.dropFirst() { daemon.terminal(id).write("r") }
      try? await Task.sleep(for: .seconds(5))
      let load = await SplitCheck.latency(window, focused, typed: &typed)
      daemon.terminal(focused).write("r")
      try? await Task.sleep(for: .seconds(3))
      let busy = await SplitCheck.latency(window, focused, typed: &typed)
      for id in ids { daemon.terminal(id).write("s") }
      TerminalChanges.changed = nil
      let phases = [("idle", idle), ("three streaming", load), ("all four streaming", busy)]
      check(
        "latency: typing in a 2×2 split, every key answered, p50 < \(Self.latencyBudgetMs) ms idle and with three or "
          + "four panes streaming",
        phases.allSatisfy { $0.1.missing == 0 && $0.1.p50 < Self.latencyBudgetMs },
        phases.map { name, l in
          "\(name) p50 \(l.p50) / p95 \(l.p95) / max \(l.max) ms, unanswered \(l.missing), longest stall \(l.stall) ms"
        }.joined(separator: "; ")
          + "; key-down → display update; budget p50 < \(Self.latencyBudgetMs) ms (PRD §1.3, F20)")
      layout.load(PaneView(split: nil, activeSessionId: focused))
    }

    // MARK: ultracode — the terminal header's mark (Figma 147N)

    func ultracodeMark() async {
      guard let id = await shell() else { return }
      let marks = UltracodeMarks.shared
      /// Prints a Claude-like screen (a reply, the prompt box, the mode footer) whose top border is `top`.
      func box(_ top: String) async -> Bool {
        let rule = String(repeating: "─", count: 60)
        return await run(id, "clear; printf '%s\\n' '● done' '' '\(top)' '› ' '\(rule)' '  ⏵⏵ auto mode on'")
      }
      var seen: [String] = []
      _ = await box(String(repeating: "─", count: 48) + " ultracode ──")
      marks.read(id)
      seen.append("tag \(marks.on.contains(id))")
      _ = await run(id, "clear; printf 'Select model\\n❯ 1. Opus\\n'")
      marks.read(id)
      seen.append("no box \(marks.on.contains(id))")
      _ = await box(String(repeating: "─", count: 60))
      marks.read(id)
      seen.append("plain border \(marks.on.contains(id))")
      check(
        "ultracode: the mark follows the tag on a Claude prompt box border; a screen with no box keeps the last answer",
        seen == ["tag true", "no box true", "plain border false"], seen.joined(separator: ", "))
      // The mark goes with the process (Claude's `/exit`, or its process ending), and the tagged box still on screen
      // does not bring it back; it goes when the session closes.
      var gone: [String] = []
      _ = await box(String(repeating: "─", count: 48) + " ultracode ──")
      marks.read(id)
      gone.append("tag \(marks.on.contains(id))")
      daemon.terminal(id).write("exit\r")
      let exited = await Self.wait(10) {
        if case .running = self.daemon.terminal(id).state { return false }
        return true
      }
      gone.append("process exited \(exited), mark \(marks.on.contains(id))")
      marks.read(id)
      gone.append("box still on screen, read again \(marks.on.contains(id))")
      if let other = await shell() {
        _ = await run(other, "clear; printf '%s\\n' '\(String(repeating: "─", count: 48)) ultracode ──' '› '")
        marks.read(other)
        gone.append("other tag \(marks.on.contains(other))")
        terminals.close(other)
        gone.append("closed \(marks.on.contains(other))")
      }
      check(
        "ultracode: the mark goes when the process exits (and stays off over the box left on screen) and when the "
          + "session closes",
        gone == [
          "tag true", "process exited true, mark false", "box still on screen, read again false", "other tag true",
          "closed false",
        ], gone.joined(separator: ", "))
      // The mark as 147N draws it (97 × 36 pt, a faint capsule), in both appearances.
      var sizes: [String] = []
      var fits = true
      for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(rootView: UltracodeBadge())
        host.appearance = NSAppearance(named: appearance)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        let file = (scratch as NSString).appendingPathComponent("ultracode-\(name).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        sizes.append(String(format: "%@ %.1f × %.1f pt", name, host.bounds.width, host.bounds.height))
        fits = fits && abs(host.bounds.width - 97) <= 4 && host.bounds.height == 36
      }
      check(
        "ultracode: the mark is 147N's size (97 × 36 pt, width within 4 pt) in both appearances",
        sizes.count == 2 && fits,
        sizes.joined(separator: ", ") + "; drawn to \(scratch)/ultracode-{light,dark}.png")
    }

    // MARK: typing — keys into a pane that streams

    /// Typing must not lift the output throttles for good (the echo goes out unthrottled once per key): at most this many
    /// screen updates and draws a second.
    static let typingUpdatesPerSecond = 120
    /// Keys a second, and the daemon messages each may add.
    static let typingKeysPerSecond = 20

    struct Rates {
      var updates = 0.0
      var draws = 0.0
      var messages = 0.0
      var stall = 0
      var text: String {
        String(
          format: "%.0f updates / %.0f draws / %.0f messages a second, stall %d ms", updates, draws, messages, stall)
      }
    }

    /// 5 s of the pane `id` as it streams, typing `key` 20 times a second when it is given.
    func rates(_ id: String, typing key: String?) async -> Rates {
      var updates = 0
      var messages = 0
      TerminalChanges.changed = { if $0 == id { updates += 1 } }
      let text = daemon.onText
      daemon.onText = { changed, output in
        text?(changed, output)
        if changed == id { messages += 1 }
      }
      defer {
        daemon.onText = text
        TerminalChanges.changed = nil
      }
      let draws = terminalDrawCount(id) ?? 0
      let stalls = StallMeter()
      stalls.start()
      let started = CACurrentMediaTime()
      let interval = 1.0 / Double(Self.typingKeysPerSecond)
      for index in 0..<(5 * Self.typingKeysPerSecond) {
        if let key { SplitCheck.press(window, code: 40, key) }
        let next = started + Double(index + 1) * interval
        try? await Task.sleep(for: .seconds(max(0, next - CACurrentMediaTime())))
      }
      let seconds = CACurrentMediaTime() - started
      return Rates(
        updates: Double(updates) / seconds, draws: Double((terminalDrawCount(id) ?? 0) - draws) / seconds,
        messages: Double(messages) / seconds, stall: stalls.stop())
    }

    func typingWhileStreaming() async {
      guard let repo, let node else {
        check(
          "typing", false,
          "launch with -WaviAcceptanceRepo <checkout> (e2e/cjk-agent.mjs) and -WaviAcceptanceNode <node>")
        return
      }
      let agent = (repo as NSString).appendingPathComponent("e2e/cjk-agent.mjs")
      guard let id = await shell() else { return }
      agentSessions.insert(id)
      focusTerminalView(id)
      TerminalChanges.watch(id)
      daemon.terminal(id).write("clear; exec '\(node)' '\(agent)' 1 40 agent\r")
      guard await Self.wait(20, { self.screen(id).contains("@@ready 1@@") }) else {
        check("typing: the fake agent runs", false, screen(id).suffix(200).description)
        return
      }
      daemon.terminal(id).write("r")
      await Self.settle(1000)
      let streamQuiet = await rates(id, typing: nil)
      let streamTyped = await rates(id, typing: "k")
      daemon.terminal(id).write("s")
      await Self.settle(300)
      daemon.terminal(id).write("q")
      // A flood: perl prints as fast as the PTY takes it for 14 s; the keys go to its standard input.
      guard let flood = await shell() else { return }
      focusTerminalView(flood)
      TerminalChanges.watch(flood)
      daemon.terminal(flood).write(
        "clear; perl -e '$t = time + 14; $i = 0; "
          + "print \"F$i 中文洪水输出 0123456789 abcdefghij\\n\" while ++$i && time < $t'\r")
      await Self.settle(1500)
      let floodQuiet = await rates(flood, typing: nil)
      let floodTyped = await rates(flood, typing: "x")
      _ = await Self.wait(15) { self.screen(flood).hasSuffix("% ") || self.screen(flood).contains("\n% ") }
      daemon.terminal(flood).write("\u{15}")
      let budget = Double(Self.typingUpdatesPerSecond)
      let extra = Double(Self.typingKeysPerSecond) * 1.5
      for (name, quiet, typed) in [("40 lines/s", streamQuiet, streamTyped), ("a flood", floodQuiet, floodTyped)] {
        check(
          "typing: 20 keys/s into a pane printing \(name) keeps screen updates and draws ≤ \(Self.typingUpdatesPerSecond) "
            + "a second and adds at most about one daemon message per key",
          typed.updates <= budget && typed.draws <= budget && typed.messages <= quiet.messages + extra
            && typed.stall <= Self.bigOutputStallBudgetMs,
          "without keys \(quiet.text); typing \(typed.text); budget \(Self.typingUpdatesPerSecond) updates and draws a "
            + "second, messages ≤ without keys + \(Int(extra)), stall ≤ \(Self.bigOutputStallBudgetMs) ms")
      }
    }
  }

  extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
  }
#endif
