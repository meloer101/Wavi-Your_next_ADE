// Debug builds only: `-WaviPaletteCheck <out.json>` checks the ⌘K palette (Figma 138E) from inside the app and quits
// (keys sent to the window, no system-wide input, the window need not be in front): the matcher against the Electron
// app's match.test.ts cases, the ranking, where the panel sits, the empty query's rows, typing, the keys (↑ ↓ Tab ⇧Tab
// ⌃N ⌃J ⌃P ⌃K ⏎ Esc ⌘K), an input method's composition, a click outside, and that ⏎ on an entry does what it says:
// a session is then the one shown, 打开设置 opens the settings window, 新建会话 its sheet, 打开看板 shows the board.
#if DEBUG
  import AppKit

  @MainActor
  enum PaletteCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ chats: ChatStore, _ overlays: Overlays, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviPaletteCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = matcher()
          results += await palette(chats, overlays)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // MARK: - The matcher (match.test.ts, entries.ts's rankEntries / stepIndex)

    private static func matcher() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func field(_ key: String, _ text: String, _ weight: Double = 1) -> MatchField {
        MatchField(key: key, text: text, weight: weight)
      }

      let tokens: [(String, [String])] = [
        ("", []), ("   ", []), ("Cookie", ["cookie"]), ("  acme  Web ", ["acme", "web"]), ("结算 页", ["结算", "页"]),
      ]
      let badTokens = tokens.filter { PaletteMatch.tokenize($0.0) != $0.1 }
      check("tokenize (5 cases)", badTokens.isEmpty, "failing: \(badTokens.map(\.0))")

      let fields = [
        field("title", "Cookie 会话迁移", 3), field("project", "acme-web", 2), field("branch", "jacob/session-cookie", 2),
      ]
      let matches: [(String, Bool)] = [
        ("", true), ("cookie", true), ("COOKIE", true), ("会话", true), ("迁移", true), ("话迁", true), ("会移", true),
        ("acme", true), ("web", true), ("jacob/sess", true), ("cookie acme", true), ("会话 web", true), ("cke", true),
        ("zzz", false), ("cookie zzz", false), ("迁会", false), ("x", false),
      ]
      let badMatches = matches.filter { (PaletteMatch.matchFields($0.0, fields) != nil) != $0.1 }
      check("whether it matches (17 cases)", badMatches.isEmpty, "failing: \(badMatches.map(\.0))")
      check(
        "rejects subsequences spread too thin, single characters, empty fields",
        PaletteMatch.matchFields("cw", [field("title", "cookie and a long way to the end of the w")]) == nil
          && PaletteMatch.matchFields("z", [field("title", "abc")]) == nil
          && PaletteMatch.matchFields("a", [field("title", "")]) == nil, "")

      func score(_ query: String, _ fields: MatchField...) -> Double {
        PaletteMatch.matchFields(query, fields)?.score ?? -1
      }
      let scoring: [(String, Bool)] = [
        (
          "prefix > word start > mid-word",
          score("web", field("t", "web client")) > score("web", field("t", "acme web"))
            && score("web", field("t", "acme web")) > score("web", field("t", "cobweb"))
        ),
        ("substring > subsequence", score("cook", field("t", "cookie")) > score("cke", field("t", "cookie"))),
        (
          "a title hit beats the same hit in a keyword field",
          score("perf", field("title", "perf work", 3)) > score("perf", field("keywords", "perf work", 1))
        ),
        (
          "a more complete substring wins",
          score("main", field("t", "main")) > score("main", field("t", "main branch of the repo"))
        ),
        (
          "tokens add up",
          score("cookie acme", field("a", "cookie"), field("b", "acme"))
            > score("cookie", field("a", "cookie"), field("b", "acme"))
        ),
        ("an empty query scores 0", score("", field("t", "anything")) == 0),
      ]
      let badScoring = scoring.filter { !$0.1 }
      check("scoring (6 cases)", badScoring.isEmpty, "failing: \(badScoring.map(\.0))")

      let ranges: [(String, String, [Range<Int>])] = [
        ("cookie", "Cookie 会话迁移", [0..<6]), ("会话", "Cookie 会话迁移", [7..<9]),
        ("会移", "Cookie 会话迁移", [7..<8, 10..<11]), ("co ok", "Cookie", [0..<4]),
        ("cookie 迁移", "Cookie 会话迁移", [0..<6, 9..<11]),
      ]
      let badRanges = ranges.filter {
        PaletteMatch.matchFields($0.0, [field("title", $0.1, 3)])?.ranges["title"] != $0.2
      }
      let winner = PaletteMatch.matchFields("web", [field("title", "Checkout", 3), field("project", "acme-web", 2)])
      check(
        "highlight ranges (5 cases), only for the field that won",
        badRanges.isEmpty && winner?.ranges == ["project": [5..<8]],
        "failing: \(badRanges.map(\.0)), web → \(String(describing: winner?.ranges))")

      let steps = [
        PaletteMatch.step(0, count: 5, by: -1), PaletteMatch.step(4, count: 5, by: 1),
        PaletteMatch.step(2, count: 5, by: 1), PaletteMatch.step(0, count: 0, by: 1),
      ]
      check("the selection stops at both ends", steps == [0, 4, 3, 0], "\(steps)")

      let entries = ShellState.preview.paletteEntries()
      let empty = PaletteMatch.rank(entries, "").map(\.entry.section)
      let settings = PaletteMatch.rank(entries, "设置").first?.entry.target
      check(
        "sessions lead on the empty query; the section with the best hit leads otherwise",
        empty.first == .sessions && settings == .settings,
        "empty starts \(String(describing: empty.first)), 设置 → \(String(describing: settings))")

      // cookie is the sidebar row of a worktree whose tabs review and auth-tests have no row of their own.
      let sessions = ShellState.preview.paletteEntries(without: ["cookie", "sidebar"]).compactMap { entry in
        if case .session(let id) = entry.target { id } else { nil }
      }
      check(
        "closed sessions leave ⌘K one by one; a closed row's open tabs stay",
        sessions == ["review", "auth-tests", "login-tests", "storage", "middleware", "tabs"], "sessions \(sessions)")
      return results
    }

    // MARK: - The palette in the window

    private static func palette(_ chats: ChatStore, _ overlays: Overlays) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
        return [Result(check: "window", pass: false, detail: "no main window")]
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
      let composerBefore = find(ComposerTextView.self, in: window.contentView)
      window.makeFirstResponder(composerBefore)
      overlays.palette = true
      await settle()
      guard let field = find(PaletteTextField.self, in: window.contentView),
        let coordinator = field.delegate as? PaletteSearchField.Coordinator,
        let editor = field.currentEditor() as? NSTextView
      else {
        return results + [Result(check: "the palette opens", pass: false, detail: "no focused search field")]
      }
      let model = coordinator.model
      check(
        "⌘K's palette takes the keyboard", window.firstResponder === editor,
        "first responder \(String(describing: window.firstResponder.map { Swift.type(of: $0) }))")

      let content = window.contentView?.bounds ?? .zero
      let frame = field.convert(field.bounds, to: nil)
      let top = content.height - frame.maxY
      let trailing = frame.maxX - content.midX
      check(
        "the panel is 640 wide, centred, 110 below the window's top (field inside its 8 + 12 insets)",
        abs(trailing - 300) <= 3 && top >= 116 && top <= 136,
        "field \(frame.integral), trailing edge midX + \(trailing), top \(top)")

      // The Git group follows the drawn git button; the sessions and actions are checked here.
      let titles = model.results.filter { $0.entry.section != .git }.map(\.entry.title)
      let expected = [
        "Cookie 会话迁移", "审一遍 refresh 的改动", "补 auth 的测试", "登录接口测试", "移除 localStorage 读写",
        "梳理 auth 中间件的调用链", "Worktree 多会话标签页", "侧栏状态聚合", "新建会话…", "新建 Claude Code 会话", "新建 Codex 会话",
        "新建终端", "打开项目…", "定时任务", "打开看板", "显示或隐藏侧栏", "打开右侧栏", "打开设置",
      ]
      check(
        "the empty query: sessions in sidebar and tab order, then 140H's actions, the first selected",
        titles == expected && model.selected == 0, "\(titles), selected \(model.selected)")
      let shortcuts = model.results.filter { $0.entry.section == .actions }.compactMap(\.entry.shortcut)
      check("140H's shortcuts", shortcuts == ["⌘N", "⌘O", "⇧⌘T", "⇧⌘A", "⌃⌘S", "⇧⌘B", "⌘,"], "\(shortcuts)")

      // A session closed while the palette is open leaves it at once (the palette reads its entries live).
      if let tabs = StatusPreview.window?.tabs, let shown = StatusPreview.window?.selectedTab.wrappedValue {
        _ = tabs.close(["sidebar"], selected: shown)
        await settle()
        let left = model.results.filter { $0.entry.section != .git }.map(\.entry.title)
        check(
          "a session closed while ⌘K is open leaves it", !left.contains("侧栏状态聚合") && left.count == expected.count - 1,
          "\(left.count) entries, 侧栏状态聚合 listed \(left.contains("侧栏状态聚合"))")
      }

      let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
      let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
      press(window, code: 126, up, modifiers: [.numericPad, .function])
      let atTop = model.selected
      press(window, code: 125, down, modifiers: [.numericPad, .function])
      press(window, code: 125, down, modifiers: [.numericPad, .function])
      let afterDown = model.selected
      press(window, code: 126, up, modifiers: [.numericPad, .function])
      check(
        "↑ / ↓ move the selection and stop at the first row", atTop == 0 && afterDown == 2 && model.selected == 1,
        "↑ at the top \(atTop), ↓↓ \(afterDown), ↑ \(model.selected)")
      for _ in 0..<(model.results.count + 3) { press(window, code: 125, down, modifiers: [.numericPad, .function]) }
      check(
        "↓ stops at the last row", model.selected == model.results.count - 1,
        "\(model.selected) of \(model.results.count)")

      press(window, code: 48, "\t")
      let tab = model.selected
      press(window, code: 48, "\u{19}", modifiers: .shift)
      let backTab = model.selected
      press(window, code: 45, "\u{0e}", ignoring: "n", modifiers: .control)
      let ctrlN = model.selected
      press(window, code: 38, "\u{0a}", ignoring: "j", modifiers: .control)
      let ctrlJ = model.selected
      press(window, code: 35, "\u{10}", ignoring: "p", modifiers: .control)
      let ctrlP = model.selected
      press(window, code: 40, "\u{0b}", ignoring: "k", modifiers: .control)
      let ctrlK = model.selected
      let last = model.results.count - 1
      check(
        "Tab / ⌃N / ⌃J next, ⇧Tab / ⌃P / ⌃K previous",
        [tab, backTab, ctrlN, ctrlJ, ctrlP, ctrlK] == [last, last - 1, last, last, last - 1, last - 2] as [Int]
          && field.stringValue.isEmpty,
        "Tab \(tab) ⇧Tab \(backTab) ⌃N \(ctrlN) ⌃J \(ctrlJ) ⌃P \(ctrlP) ⌃K \(ctrlK), field \"\(field.stringValue)\"")

      type(editor, "设置")
      await settle()
      check(
        "typing filters and puts the selection on the first row",
        model.query == "设置" && model.selected == 0 && model.current?.target == .settings,
        "query \"\(model.query)\", selected \(model.selected), first \(model.results.first?.entry.title ?? "none")")

      clear(editor)
      type(editor, "zzzq")
      await settle()
      check("no match lists nothing", model.results.isEmpty, "\(model.results.count) rows")
      clear(editor)

      editor.setMarkedText(
        "shen", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      let marked = editor.hasMarkedText()
      let selectedBefore = model.selected
      press(window, code: 125, down, modifiers: [.numericPad, .function])
      press(window, code: 36, "\r")
      await settle()
      check(
        "↓ and ⏎ while an input method composes stay with it",
        marked && overlays.palette && model.selected == selectedBefore && !overlays.settings && !overlays.newSession,
        "marked \(marked), open \(overlays.palette), selected \(selectedBefore) → \(model.selected)")
      editor.insertText("审一遍", replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      check(
        "the composed text is the query", model.query == "审一遍" && model.current?.target == .session("review"),
        "query \"\(model.query)\", first \(model.results.first?.entry.title ?? "none")")

      press(window, code: 36, "\r")
      await settle()
      let composer = find(ComposerTextView.self, in: window.contentView)
      let marker = "palette-check"
      composer?.insertText(marker, replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      let draft = chats.session("review").draft.text
      check(
        "⏎ on a session closes the palette and shows that session",
        !overlays.palette && composer != nil && composer !== composerBefore && draft.contains(marker),
        "open \(overlays.palette), new composer \(composer !== composerBefore), review's draft \"\(draft)\"")
      composer?.selectAll(nil)
      composer?.deleteBackward(nil)

      // The settings window opens on the request and clears it (SettingsOpener), so the window is what shows it ran.
      func settingsWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(SettingsScene.id) == true }
      }
      results += await run(window, overlays, query: "打开设置") {
        settingsWindow() != nil
      } reset: {
        settingsWindow()?.close()
      }
      results += await run(window, overlays, query: "新建会话") {
        overlays.newSession
      } reset: {
        overlays.newSession = false
      }
      results += await run(window, overlays, query: "打开看板") {
        find(ComposerTextView.self, in: window.contentView) == nil
      } reset: {
      }

      let list = find(NSTableView.self, in: window.contentView)
      window.makeFirstResponder(list)
      overlays.palette = true
      await settle()
      press(window, code: 53, "\u{1b}")
      await settle()
      check(
        "Esc closes and gives the keyboard back", !overlays.palette && list != nil && window.firstResponder === list,
        "open \(overlays.palette), first responder \(String(describing: window.firstResponder.map { Swift.type(of: $0) }))"
      )

      overlays.palette = true
      await settle()
      let shortcut = keyEvent(window, code: 40, "k", modifiers: .command)
      let handled = shortcut.map { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false } ?? false
      await settle()
      check(
        "⌘K closes it (the menu's 命令面板)", handled && !overlays.palette, "handled \(handled), open \(overlays.palette)")

      overlays.palette = true
      await settle()
      if let inside = find(PaletteTextField.self, in: window.contentView) {
        let point = inside.convert(NSPoint(x: inside.bounds.midX, y: inside.bounds.midY), to: nil)
        click(window, at: point)
        await settle()
      }
      // Also a gap in the panel: left of the magnifying glass, 4 pt inside the panel's edge.
      if let inside = find(PaletteTextField.self, in: window.contentView) {
        let field = inside.convert(inside.bounds, to: nil)
        click(window, at: NSPoint(x: content.midX - 316, y: field.midY))
        await settle()
      }
      let openAfterInside = overlays.palette
      click(window, at: NSPoint(x: content.maxX - 40, y: 40))
      await settle()
      check(
        "a click outside closes it, a click inside does not", openAfterInside && !overlays.palette,
        "after a click in the field \(openAfterInside), after one outside \(overlays.palette)")
      return results
    }

    /// Opens the palette, types the query, presses ⏎ on the first row, and checks what it did.
    private static func run(
      _ window: NSWindow, _ overlays: Overlays, query: String, done: () -> Bool, reset: () -> Void
    ) async -> [Result] {
      func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
      overlays.palette = true
      await settle()
      guard let field = find(PaletteTextField.self, in: window.contentView),
        let editor = field.currentEditor() as? NSTextView
      else {
        return [Result(check: "⏎ on \(query)", pass: false, detail: "no search field")]
      }
      type(editor, query)
      let picked = (field.delegate as? PaletteSearchField.Coordinator)?.model.current?.title ?? "none"
      press(window, code: 36, "\r")
      await settle()
      let open = overlays.palette
      let did = done()
      reset()
      await settle()
      return [
        Result(
          check: "⏎ on \(query) closes the palette and runs it", pass: !open && did,
          detail: "picked \(picked), open \(open), ran \(did)")
      ]
    }

    private static func type(_ editor: NSTextView, _ text: String) {
      editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private static func clear(_ editor: NSTextView) {
      editor.selectAll(nil)
      editor.deleteBackward(nil)
    }

    private static func find<View: NSView>(_ type: View.Type, in view: NSView?) -> View? {
      guard let view else { return nil }
      if let match = view as? View { return match }
      return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }

    private static func keyEvent(
      _ window: NSWindow, code: UInt16, _ characters: String, ignoring: String? = nil,
      modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown
    ) -> NSEvent? {
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: ignoring ?? characters, isARepeat: false,
        keyCode: code)
    }

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, ignoring: String? = nil,
      modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = keyEvent(
          window, code: code, characters, ignoring: ignoring, modifiers: modifiers, type: type)
        {
          window.sendEvent(event)
        }
      }
    }

    /// A left click at a point in window coordinates, straight to the window.
    private static func click(_ window: NSWindow, at point: NSPoint) {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        {
          window.sendEvent(event)
        }
      }
    }
  }
#endif
