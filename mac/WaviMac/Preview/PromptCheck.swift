// Debug builds only: `-WaviPromptCheck <out.json>` drives the prompt bar (Figma 138C / 138D) of the session shown from
// inside the app (keys sent to the window, text through the field's NSTextInputClient, the window need not be in
// front), writes what each step did, then quits (0 when every check passed). The keys are model.ts `cardKey` and
// Cards.tsx: on a permission ⏎ allows (总是允许 when that is all the agent offers) and Esc denies, numbers and arrows do
// nothing; on a question ↑↓ move the highlight round, a number picks, ⏎ answers with the highlighted row and goes to the
// next question, ⏎ submits; in 其他… keys are text, ⏎ submits, ⏎ while an input method composes does not, Esc clears
// it and a second Esc skips; ⌘ / ⌥ with a key do nothing; a card does not take the keyboard from the sidebar. PRD
// v1.326 / v1.327 ③: the card sits above the composer; ⇧⏎ and a held ⏎ or Esc answer nothing; ↑↓ after a pick make
// ⏎ answer the highlighted option; ⏎ in 其他… sends what is written there even after an option was picked; the empty
// composer hands ⏎ to the card, digits only to a question; a card answered by a click gives the composer the
// keyboard back, one answered by ⏎ does not.
#if DEBUG
  import AppKit

  @MainActor
  enum PromptCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ prompts: PromptStore, _ chats: ChatStore, session: String, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviPromptCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(prompts, chats, session: session)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    private static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))

    private static let options = [
      PermissionOption(id: "allow", label: "Yes", kind: .allowOnce),
      PermissionOption(id: "always", label: "Yes, and don't ask again", kind: .allowAlways),
      PermissionOption(id: "reject", label: "No", kind: .rejectOnce),
    ]
    private static let refresh = QuestionItem(
      question: "refresh 失败时怎么处理？",
      options: [.init(label: "回登录页"), .init(label: "静默重试一次"), .init(label: "留在当前页")])
    private static let wait = QuestionItem(
      question: "重试之间等多久？", options: [.init(label: "不等"), .init(label: "1 秒"), .init(label: "指数退避")])

    /// One straight-line script of checks, each reading what the step before it left.
    private static func run(_ prompts: PromptStore, _ chats: ChatStore, session id: String) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
        return [Result(check: "window", pass: false, detail: "no main window")]
      }
      if let waiting = prompts.prompt(id) {
        return [
          Result(
            check: "start", pass: false, detail: "\(id) already waits on \(waiting.id); launch without -WaviPrompt")
        ]
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
      func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], held: Bool = false)
        async
      {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          if let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: held,
            keyCode: code)
          {
            window.sendEvent(event)
          }
        }
        await settle()
      }
      func enter(_ modifiers: NSEvent.ModifierFlags = []) async { await press(36, "\r", modifiers) }
      func escape() async { await press(53, "\u{1b}") }
      func digit(_ n: Int) async { await press([18, 19, 20, 21][n - 1], "\(n)") }
      func card() -> PromptKeyView? { find(PromptKeyView.self, in: window.contentView) }
      func composer() -> ComposerTextView? { find(ComposerTextView.self, in: window.contentView) }
      func last() -> PromptAnswer? { prompts.answered.last.flatMap { $0.session == id ? $0.answer : nil } }
      func waiting() -> String { prompts.prompt(id)?.id ?? "nothing" }
      var serial = 0
      func ask(_ prompt: (String) -> PromptState) async -> String {
        serial += 1
        let promptID = "check-\(serial)"
        prompts.ask(id, prompt(promptID))
        await settle()
        if let card = card(), window.firstResponder !== card { window.makeFirstResponder(card) }
        return promptID
      }

      // Permission (138C).
      let draft = "还没发出去的话"
      chats.session(id).draft.text = draft
      window.makeFirstResponder(nil)
      prompts.ask(id, .permission(id: "check-p", tool: "Bash", detail: "pnpm vitest run server/auth", options: options))
      await settle()
      let above: Bool = {
        guard let card = card(), let field = composer()?.enclosingScrollView else { return false }
        return card.convert(card.bounds, to: nil).minY >= field.convert(field.bounds, to: nil).maxY
      }()
      check(
        "a permission sits above the composer, which stays (138C2)", above && composer()?.string == draft,
        "card \(card() != nil), composer \(composer() != nil), card above \(above), "
          + "field \(composer().map { "\"\($0.string)\"" } ?? "nil")")
      let items = chats.session(id).items
      let running = PromptStore.lastRunningCall(items)
      check(
        "the running call shows as waiting while a permission waits",
        running != nil && prompts.waitingToolID(id, items) == running,
        "running \(running ?? "none"), waiting call \(prompts.waitingToolID(id, items) ?? "none")")
      check(
        "the card takes the keyboard when nothing holds it", card() != nil && window.firstResponder === card(),
        "first responder \(String(describing: window.firstResponder.map { type(of: $0) }))")
      await digit(1)
      await press(125, down, [.numericPad, .function])
      check("1 and ↓ do nothing on a permission", waiting() == "check-p", "waiting \(waiting())")
      await enter([.command])
      await enter([.option])
      check("⌘⏎ and ⌥⏎ do not answer", waiting() == "check-p", "waiting \(waiting())")
      await enter([.shift])
      await press(36, "\r", held: true)
      await press(53, "\u{1b}", held: true)
      check("⇧⏎ and a held ⏎ or Esc do not answer", waiting() == "check-p", "waiting \(waiting())")
      await enter()
      check(
        "⏎ allows", last() == .permission(id: "check-p", optionID: "allow") && waiting() == "nothing",
        "answer \(String(describing: last())), waiting \(waiting())")
      check(
        "no call waits once the permission is answered", prompts.waitingToolID(id, chats.session(id).items) == nil,
        "waiting call \(prompts.waitingToolID(id, chats.session(id).items) ?? "none")")
      let back = composer()
      check(
        "the composer keeps its draft, and ⏎ on the card does not give it the keyboard",
        back?.string == draft && window.firstResponder !== back,
        "composer \(back != nil), field \(back.map { "\"\($0.string)\"" } ?? "nil"), "
          + "first responder \(String(describing: window.firstResponder.map { type(of: $0) }))")
      chats.session(id).draft.text = ""
      await settle()

      // The empty composer hands the card ⏎, but a digit only to a question (it is text here).
      if let field = composer() {
        prompts.ask(id, .permission(id: "check-c", tool: "Bash", detail: "ls", options: options))
        await settle()
        window.makeFirstResponder(field)
        await digit(1)
        let typedDigit = field.string == "1" && waiting() == "check-c"
        field.selectAll(nil)
        field.deleteBackward(nil)
        await settle()
        await enter([.shift])
        let shiftKept = waiting() == "check-c"
        field.selectAll(nil)
        field.deleteBackward(nil)
        await settle()
        await enter()
        check(
          "from the empty composer a digit is text on a permission, ⇧⏎ a new line, ⏎ the card's",
          typedDigit && shiftKept && last() == .permission(id: "check-c", optionID: "allow")
            && window.firstResponder === field,
          "digit typed \(typedDigit), ⇧⏎ kept the card \(shiftKept), answer \(String(describing: last())), "
            + "composer kept the keyboard \(window.firstResponder === field)")
        let asked = await ask { .question(id: $0, questions: [refresh]) }
        window.makeFirstResponder(field)
        await digit(2)
        await enter()
        check(
          "from the empty composer a digit picks on a question and ⏎ answers",
          last() == .question(id: asked, answers: ["refresh 失败时怎么处理？": "静默重试一次"]) && field.string.isEmpty,
          "answer \(String(describing: last())), field \"\(field.string)\"")

        // A click answers and gives the composer the keyboard back.
        let clickedID = await ask { .permission(id: $0, tool: "Bash", detail: "ls", options: options) }
        let cardHeld = window.firstResponder === card()
        prompts.answer(id, .permission(id: clickedID, optionID: "allow"), clicked: true)
        await settle()
        check(
          "a card answered by a click gives the composer the keyboard back",
          cardHeld && window.firstResponder === composer(),
          "card held it \(cardHeld), first responder \(String(describing: window.firstResponder.map { type(of: $0) }))")

        // A card the agent drops (or the phone answers) while it holds the keyboard gives it to the composer; one
        // dropped while the keyboard is elsewhere leaves it there.
        let droppedID = await ask { .permission(id: $0, tool: "Bash", detail: "ls", options: options) }
        let held = window.firstResponder === card()
        prompts.set(id, [])
        await settle()
        let back = window.firstResponder === composer()
        let keptID = await ask { .permission(id: $0, tool: "Bash", detail: "ls", options: options) }
        let list = find(NSTableView.self, in: window.contentView)
        if let list { window.makeFirstResponder(list) }
        prompts.set(id, [])
        await settle()
        let stayed = list != nil && window.firstResponder === list
        check(
          "a card dropped without an answer here gives the composer the keyboard it held, and only then",
          held && back && stayed && waiting() == "nothing",
          "\(droppedID) held \(held), composer then \(back); \(keptID) dropped with the sidebar focused, kept \(stayed)"
        )
        let other = PromptKeyView()
        other.session = "another"
        check(
          "only this session's card counts as holding the keyboard (a split's other card does not)",
          !PromptKeyView.holds(other, session: id) && PromptKeyView.holds(other, session: "another"),
          "other card for \(id) \(PromptKeyView.holds(other, session: id))")
      } else {
        check("the empty composer hands keys to the card", false, "no composer")
      }

      var promptID = await ask { .permission(id: $0, tool: "Bash", detail: "pnpm lint", options: options) }
      await escape()
      check(
        "Esc denies", last() == .permission(id: promptID, optionID: "reject"), "answer \(String(describing: last()))")

      promptID = await ask {
        .permission(id: $0, tool: "Edit", detail: "a.ts", options: [options[1], options[2]])
      }
      await enter()
      check(
        "⏎ answers 总是允许 when it is all the agent offers", last() == .permission(id: promptID, optionID: "always"),
        "answer \(String(describing: last()))")

      promptID = await ask { .permission(id: $0, tool: "Read", detail: "a.ts", options: [options[0]]) }
      await escape()
      check("Esc does nothing without a deny option", waiting() == promptID, "waiting \(waiting())")
      await enter()

      // Question (138D): two questions.
      promptID = await ask { .question(id: $0, questions: [refresh, wait]) }
      let flow = prompts.flow(promptID, [refresh, wait])
      check(
        "a question opens on its first row, 下一题", flow.focused == 0 && flow.step == 0 && !flow.isLast,
        "focused \(flow.focused), step \(flow.step), last \(flow.isLast)")
      await press(125, down, [.numericPad, .function])
      await press(125, down, [.numericPad, .function])
      let afterDown = flow.focused
      await press(126, up, [.numericPad, .function])
      await press(126, up, [.numericPad, .function])
      await press(126, up, [.numericPad, .function])
      check(
        "↓↑ move the highlight round its rows and 其他…", afterDown == 2 && flow.focused == 3,
        "after ↓↓ \(afterDown), after ↑↑↑ \(flow.focused)")
      await press(125, down, [.numericPad, .function])
      await press(125, down, [.numericPad, .function])
      await press(18, "1", [.command])
      check("⌘1 does not pick", flow.choices.isEmpty, "choices \(flow.choices)")
      await enter()
      check(
        "⏎ answers with the highlighted row and goes on",
        flow.step == 1 && flow.choices[0] == .options([1])
          && waiting() == promptID && flow.isLast,
        "step \(flow.step), choice \(String(describing: flow.choices[0])), last \(flow.isLast)")
      await digit(3)
      check(
        "a number picks without answering", flow.choice == .options([2]) && flow.focused == 2 && waiting() == promptID,
        "choice \(String(describing: flow.choice)), focused \(flow.focused), waiting \(waiting())")
      await enter()
      check(
        "⏎ submits every answer",
        last() == .question(id: promptID, answers: ["refresh 失败时怎么处理？": "静默重试一次", "重试之间等多久？": "指数退避"]),
        "answer \(String(describing: last()))")

      // 其他….
      promptID = await ask { .question(id: $0, questions: [refresh]) }
      await digit(4)
      let editor = window.firstResponder as? NSTextView
      let inOther = editor != nil && (editor?.delegate as? NSTextField) is OtherTextField
      check(
        "its number takes the keyboard to 其他…", inOther && prompts.flow(promptID, [refresh]).choice == .other(""),
        "first responder \(String(describing: window.firstResponder.map { type(of: $0) })), "
          + "choice \(String(describing: prompts.flow(promptID, [refresh]).choice))")
      if let editor, inOther {
        let other = prompts.flow(promptID, [refresh])
        editor.insertText("顶部提示", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        await digit(1)
        check(
          "keys typed in 其他… are text", other.choice == .other("顶部提示1") && waiting() == promptID,
          "choice \(String(describing: other.choice))")
        editor.setMarkedText(
          "zhong", selectedRange: NSRange(location: 5, length: 0),
          replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        let marked = editor.hasMarkedText()
        await enter()
        check(
          "⏎ while an input method composes does not submit",
          marked && !editor.hasMarkedText() && waiting() == promptID,
          "marked before \(marked), after \(editor.hasMarkedText()), waiting \(waiting()), field \"\(editor.string)\"")
        await enter()
        check(
          "⏎ in 其他… submits its text",
          last() == .question(id: promptID, answers: ["refresh 失败时怎么处理？": "顶部提示1zhong"]),
          "answer \(String(describing: last()))")
      }

      promptID = await ask { .question(id: $0, questions: [refresh]) }
      await digit(4)
      if let editor = window.firstResponder as? NSTextView {
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        await escape()
        let cleared = prompts.flow(promptID, [refresh]).choice == nil && editor.string.isEmpty
        check(
          "Esc in 其他… clears it", cleared && waiting() == promptID,
          "choice \(String(describing: prompts.flow(promptID, [refresh]).choice)), field \"\(editor.string)\"")
        await escape()
        check(
          "a second Esc skips", last() == .question(id: promptID, answers: [:]), "answer \(String(describing: last()))")
      } else {
        check("Esc in 其他… clears it", false, "其他… did not take the keyboard")
      }

      // One answer: ↑↓ after a pick make ⏎ take the highlighted option (PRD v1.326).
      promptID = await ask { .question(id: $0, questions: [refresh]) }
      await digit(1)
      await press(125, down, [.numericPad, .function])
      await enter()
      check(
        "after a pick, ↓ then ⏎ answers with the highlighted option",
        last() == .question(id: promptID, answers: ["refresh 失败时怎么处理？": "静默重试一次"]),
        "answer \(String(describing: last()))")

      // ⏎ in 其他… sends what is written there, even after an option was picked since (PRD v1.326).
      promptID = await ask { .question(id: $0, questions: [refresh]) }
      await digit(4)
      if let editor = window.firstResponder as? NSTextView {
        editor.insertText("顶部提示", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        let flow = prompts.flow(promptID, [refresh])
        flow.choose(0)
        await settle()
        let kept = editor.string == "顶部提示" && flow.choice == .options([0])
        await enter()
        check(
          "⏎ in 其他… sends what is written there after an option was picked",
          kept && last() == .question(id: promptID, answers: ["refresh 失败时怎么处理？": "顶部提示"]),
          "text kept \(kept), answer \(String(describing: last()))")
      } else {
        check("⏎ in 其他… sends what is written there after an option was picked", false, "其他… did not take the keyboard")
      }

      // Several answers.
      var many = refresh
      many.multiSelect = true
      promptID = await ask { .question(id: $0, questions: [many]) }
      await digit(1)
      await digit(3)
      await digit(1)
      await enter()
      check(
        "a multi-select toggles and ⏎ submits what is picked",
        last() == .question(id: promptID, answers: ["refresh 失败时怎么处理？": "留在当前页"]),
        "answer \(String(describing: last()))")

      // The sidebar keeps the keyboard.
      if let list = find(NSTableView.self, in: window.contentView) {
        window.makeFirstResponder(list)
        prompts.ask(id, .permission(id: "check-side", tool: "Bash", detail: "ls", options: options))
        await settle()
        let kept = window.firstResponder === list
        await press(36, "\r")
        check(
          "a card does not take the keyboard from the sidebar", kept && waiting() == "check-side",
          "sidebar kept it \(kept), waiting \(waiting())")
        if let card = card() { window.makeFirstResponder(card) }
        await escape()
      }

      let storage = prompts.prompt("storage")
      let authTests = prompts.prompt("auth-tests")
      var storagePrompt = ""
      if case .permission(_, _, let detail, _) = storage { storagePrompt = detail }
      var authQuestion = ""
      if case .question(_, let questions) = authTests { authQuestion = questions.first?.question ?? "" }
      check(
        "the preview's waiting sessions wait on their prompts", storagePrompt == "pnpm lint" && !authQuestion.isEmpty,
        "storage \(storagePrompt), auth-tests \(authQuestion)")
      return results
    }

    private static func find<View: NSView>(_ type: View.Type, in view: NSView?) -> View? {
      guard let view else { return nil }
      if let match = view as? View { return match }
      return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
  }
#endif
