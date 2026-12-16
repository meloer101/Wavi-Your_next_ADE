// Debug builds only: `-WaviOverviewCheck <out.json>` (with `-WaviScreen overview`, which it needs: the board has to be
// what the window opens on) drives the overview of Figma 138G from inside the app — keys sent to the window, no
// system-wide input, the window need not be in front — and writes what each step did, then quits: the board opens on
// GROUP_ORDER's columns, 运行中 before 已完成 (已退出 once a session has exited), with nothing drawn as selected, and
// +N −M only on 已完成 cards; ↑ / ↓ move between the cards across columns and stop at both ends, the sidebar keeps its
// row; Space keeps the board; / goes to the filter
// field, where p: / s: (a full-width colon too) and plain words filter the cards, ↓ moves into the board and Esc clears
// it and gives the keys back to the board; ⏎ in the filter, ⏎ on the board
// and Esc on the board change what the main window shows (the composer that comes up is the session's own); coming
// back keeps the filter and the card.
#if DEBUG
  import AppKit

  @MainActor
  enum OverviewCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ chats: ChatStore, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviOverviewCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(chats)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    private static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
    private static let tiles = ShellState.preview.board

    // One straight-line script, each step reading what the one before it left.
    private static func run(_ chats: ChatStore) async -> [Result] {
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let model = OverviewModel.shown
      else {
        return [Result(check: "overview", pass: false, detail: "no board on screen: launch with -WaviScreen overview")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
      func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) async {
        press(window, code: code, characters, modifiers)
        await settle()
      }
      func arrow(_ direction: Int, times: Int = 1) async {
        for _ in 0..<times {
          if direction < 0 {
            await key(126, up, [.numericPad, .function])
          } else {
            await key(125, down, [.numericPad, .function])
          }
        }
      }
      func order() -> [String] { model.columns(tiles).flatMap { $0.tiles.map(\.id) } }
      func onBoard() -> Bool { OverviewModel.shown === model }
      func field() -> NSTextView? {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
          (editor.delegate as AnyObject?) is NSSearchField
        else { return nil }
        return editor
      }
      /// The search field comes up a moment after the key that asks for it.
      func filterField() async -> NSTextView? {
        for _ in 0..<20 {
          if let editor = field() { return editor }
          try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
      }
      func type(_ text: String) async {
        guard let editor = await filterField() else { return }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
      }
      /// The session shown: a character typed in its composer lands in its draft, or its prompt card is on screen.
      func composerSession(_ id: String) async -> Bool {
        // A session waiting on you shows its prompt card in the composer's place (138C / 138D).
        func marked(_ view: NSView?) -> Bool {
          guard let view else { return false }
          return view.identifier?.rawValue == PromptCard.markerPrefix + id || view.subviews.contains { marked($0) }
        }
        guard let editor = composer(in: window.contentView) else { return marked(window.contentView) }
        window.makeFirstResponder(editor)
        editor.insertText("◆", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        let mine = chats.session(id).draft.text.contains("◆")
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        await settle()
        return mine
      }
      /// Back to the overview the way a user does from the keyboard: ↑ in the sidebar up to 总览.
      func backToBoard() async {
        if let list = table(in: window.contentView) { window.makeFirstResponder(list) }
        await arrow(-1, times: 6)
        await settle()
      }

      await settle()
      let counts = model.columns(tiles).map(\.tiles.count)
      let statuses = model.columns(tiles).map(\.status)
      check(
        "the board opens on GROUP_ORDER's columns, 等你处理 · 出错 · 运行中 · 已完成 · 空闲 (an empty 出错, no 已退出), "
          + "the first card picked but not drawn as selected",
        statuses == [.waiting, .error, .running, .done, .idle] && counts == [2, 0, 3, 2, 1]
          && model.selected == "storage" && !model.showsSelection,
        "columns \(statuses), cards per column \(counts), selected \(model.selected ?? "nil"), "
          + "drawn \(model.showsSelection)")
      check(
        "the column titles say 已完成, not 待审阅", SessionStatus.done.word == String(ui: "已完成"),
        "done \(SessionStatus.done.word)")
      let done = tiles.first { $0.id == "login-tests" }
      let running = BoardTileState(
        id: "x", title: "x", agent: .claude, status: .running, action: "", meta: "", stat: "+3 −1")
      check(
        "+N −M shows on a 已完成 card only (PRD v1.327 ②)",
        done?.shownStat == "+184 −40" && running.shownStat.isEmpty
          && BoardTileState.stat(added: 0, removed: 0).isEmpty && BoardTileState.stat(added: 2, removed: 0) == "+2 −0",
        "done \(done?.shownStat ?? "nil"), running \(quoted(running.shownStat))")
      let ended = BoardTileState(
        id: "ended", title: "ended", agent: .shell, status: .exited, action: "", meta: "")
      let withExited = model.columns(tiles + [ended]).map(\.status)
      check(
        "已退出 is the last column once a session has exited (the Electron board's GROUP_ORDER)",
        withExited == [.waiting, .error, .running, .done, .idle, .exited], "columns \(withExited)")

      await arrow(1)
      check(
        "↓ moves to the next card and draws the selection", model.selected == "auth-tests" && model.showsSelection,
        "selected \(model.selected ?? "nil"), drawn \(model.showsSelection)")
      await arrow(1)
      check(
        "↓ from a column's last card goes on to the next column", model.selected == "cookie",
        "selected \(model.selected ?? "nil")")
      await arrow(-1, times: 3)
      check("↑ stops at the first card", model.selected == "storage", "selected \(model.selected ?? "nil")")
      await arrow(1, times: 10)
      check(
        "↓ stops at the last card, and the arrows stay on the board",
        model.selected == "sidebar" && onBoard(), "selected \(model.selected ?? "nil"), board shown \(onBoard())")

      await key(49, " ")
      check(
        "Space keeps the board and the card (the session overlay is not built)",
        onBoard() && model.selected == "sidebar", "board shown \(onBoard()), selected \(model.selected ?? "nil")")

      await batchSend(window, model, check)

      await key(44, "/")
      let focused = await filterField() != nil
      check(
        "/ goes to the filter field", focused,
        "first responder \(String(describing: window.firstResponder.map { Swift.type(of: $0) }))")
      await type("p:terminal")
      check(
        "p: keeps a project's cards, and the selection on its card while that is still shown",
        order() == ["tabs", "sidebar"] && model.selected == "sidebar",
        "filter \(quoted(model.filter)), cards \(order()), selected \(model.selected ?? "nil")")
      await type("s：等你")
      check(
        "s: with a full-width colon keeps a status's cards; a selection filtered out goes to the first",
        order() == ["storage", "auth-tests"] && model.selected == "storage",
        "filter \(quoted(model.filter)), cards \(order()), selected \(model.selected ?? "nil")")
      await type("msw")
      check("a plain word matches the action", order() == ["auth-tests"], "cards \(order())")
      await type("zzz")
      check(
        "a word nothing matches empties the board", order().isEmpty && model.selected == nil,
        "cards \(order()), selected \(model.selected ?? "nil")")
      await key(53, "\u{1b}")
      let cleared = model.filter.isEmpty && order().count == 8
      let leftField = field() == nil
      await arrow(1)
      check(
        "Esc in the filter clears it and gives the keys back to the board",
        cleared && leftField && model.selected == "auth-tests" && onBoard(),
        "filter \(quoted(model.filter)), cards \(order().count), field left \(leftField), "
          + "↓ then selected \(model.selected ?? "nil")")

      await key(44, "/")
      await type("p:acme")
      let kept = model.selected
      // Through the application, as a typed key goes: the search field's ↓ is taken by the board's key monitor.
      press(window, code: 125, down, [.numericPad, .function], throughApp: true)
      await settle()
      let inBoard = field() == nil && model.selected == "cookie"
      await arrow(1)
      check(
        "↓ in the filter moves into the board, one card on, and the arrows go on there",
        kept == "auth-tests" && inBoard && model.selected == "middleware" && model.filter == "p:acme" && onBoard(),
        "kept \(kept ?? "nil"), left the field on cookie \(inBoard), then \(model.selected ?? "nil"), "
          + "filter \(quoted(model.filter))")

      await key(44, "/")
      await type("localStorage")
      await key(36, "\r")
      let entered = !onBoard()
      check(
        "⏎ in the filter enters the card it left selected", entered ? await composerSession("storage") : false,
        "board left \(entered), selected \(model.selected ?? "nil")")

      await backToBoard()
      check(
        "coming back keeps the filter and the card",
        onBoard() && model.filter == "localStorage" && model.selected == "storage",
        "board shown \(onBoard()), filter \(quoted(model.filter)), selected \(model.selected ?? "nil")")

      await key(53, "\u{1b}")
      let left = !onBoard()
      check(
        "Esc on the board goes back to the session it was opened from (cookie, the row ↑ passed last before 总览)",
        left ? await composerSession("cookie") : false, "board left \(left)")

      await backToBoard()
      await key(44, "/")
      _ = await filterField()
      await key(53, "\u{1b}")
      await arrow(1)
      let picked = model.selected
      await key(36, "\r")
      let enteredByKey = !onBoard()
      check(
        "⏎ on the board enters the selected card's session",
        picked == "auth-tests" && enteredByKey ? await composerSession("auth-tests") : false,
        "selected \(picked ?? "nil"), board left \(enteredByKey)")
      return results
    }

    /// 进度's batch 发送消息… (BatchBar.tsx): three agents and a terminal picked; 发送消息… opens the box, which takes the
    /// keyboard; 发送给 3 个… asks first, quoting the text and naming who gets it and who is skipped; once confirmed each
    /// agent gets the text (a delivery the check takes; one fails) and the bar keeps the result. Dropping the picks clears
    /// it. SwiftUI draws its buttons' titles itself, so the bar's two buttons are pressed through the state they set
    /// (`composing`, `asking`); the box and the confirmation are AppKit's and are read and pressed as they are.
    private static func batchSend(
      _ window: NSWindow, _ model: OverviewModel, _ check: (String, Bool, String) -> Void
    ) async {
      func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
      var delivered: [(String, String)] = []
      OverviewBatchSend.deliverForCheck = { id, text in
        delivered.append((id, text))
        if id == "tabs" { throw SendRefused(reason: "终端里有确认框") }
      }
      defer { OverviewBatchSend.deliverForCheck = nil }
      model.picked = ["storage", "cookie", "tabs", "sidebar"]
      await settle()
      model.batch.composing = true
      await settle()
      // The box takes the keyboard: what is typed lands in it.
      let editor = window.firstResponder as? NSTextView
      let boxFocused = editor.map { !$0.isFieldEditor } == true
      editor?.insertText("  run the\n tests  ", replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      check(
        "发送消息… opens the box under the bar with the keyboard in it",
        model.batch.composing && boxFocused && model.batch.text == "  run the\n tests  ",
        "composing \(model.batch.composing), focused \(boxFocused), text \(quoted(model.batch.text))")
      model.batch.asking = true
      var sheet: NSWindow?
      for _ in 0..<20 where sheet == nil {
        await settle()
        sheet = window.attachedSheet ?? NSApp.windows.first { $0.isVisible && $0.isSheet }
      }
      let sheetTexts = sheet.map { all(NSTextField.self, in: $0.contentView).map(\.stringValue) } ?? []
      let detail =
        "“run the tests”\n\n发给：移除 localStorage 读写、Cookie 会话迁移、Worktree 多会话标签页\n每个会话各算一轮，用你自己的额度。\n"
        + "跳过 1 个：终端不是 agent（侧栏状态聚合）"
      let confirm = sheet.flatMap { all(NSButton.self, in: $0.contentView).first { $0.title == "发送给 3 个" } }
      check(
        "发送给 3 个… asks first, quoting the text and naming who gets it and who is skipped; nothing is sent yet",
        confirm != nil && sheetTexts.contains("把这段话发给 3 个会话并按回车？") && sheetTexts.contains(detail)
          && delivered.isEmpty,
        "sheet \(sheet != nil), texts \(sheetTexts), buttons "
          + "\(sheet.map { all(NSButton.self, in: $0.contentView).map(\.title) } ?? []), delivered \(delivered.count)")
      confirm?.performClick(nil)
      for _ in 0..<20 where model.batch.result == nil { await settle() }
      let result = model.batch.result ?? ""
      check(
        "once confirmed each agent gets the text (the terminal does not); the bar says who did not get it, the box stays",
        delivered.map(\.0) == ["storage", "cookie", "tabs"] && delivered.allSatisfy { $0.1 == "  run the\n tests  " }
          && result == "已发送给 2 个，1 个没发出去：Worktree 多会话标签页（终端里有确认框）" && model.batch.composing,
        "delivered \(delivered.map(\.0)), result \(quoted(result)), box open \(model.batch.composing)")
      model.picked = []
      await settle()
      check(
        "dropping the picks closes the box and clears the result",
        !model.batch.composing && model.batch.text.isEmpty && model.batch.result == nil,
        "composing \(model.batch.composing), text \(quoted(model.batch.text))")
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
      guard let view else { return [] }
      return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private static func composer(in view: NSView?) -> ComposerTextView? {
      guard let view else { return nil }
      if let editor = view as? ComposerTextView { return editor }
      return view.subviews.lazy.compactMap { composer(in: $0) }.first
    }

    private static func table(in view: NSView?) -> NSTableView? {
      guard let view else { return nil }
      if let table = view as? NSTableView { return table }
      return view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    private static func quoted(_ text: String) -> String { "\"\(text)\"" }

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does; through the
    /// application when the key monitors have to see it.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [],
      throughApp: Bool = false
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) {
          if throughApp { NSApp.sendEvent(event) } else { window.sendEvent(event) }
        }
      }
    }
  }
#endif
