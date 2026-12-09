// Debug builds only: `-WaviKeyCheck <out.json>` drives the GUI composer of the session shown with keys sent from inside
// the app (no system-wide input, the window need not be in front) and writes what each key did (and that typed text
// lays out at the field's width): ⇧⏎ is a new line, ⏎
// sends, ⏎ while an input method composes does not send, ↑ at the start of an empty field recalls your last message,
// Esc stops the running turn. Then it quits.
#if DEBUG
  import AppKit

  @MainActor
  enum KeyCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ store: ChatStore, session: String, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviKeyCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(store, session: session)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: ChatStore, session id: String) async -> [Result] {
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let editor = find(in: window.contentView)
      else { return [Result(check: "composer", pass: false, detail: "no composer in the window")] }
      window.makeFirstResponder(editor)
      var results: [Result] = []
      func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
      func count() -> Int { store.session(id).items.count }

      editor.insertText("第一行", replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      let container = editor.textContainer?.containerSize.width ?? 0
      results.append(
        Result(
          check: "typed text lays out at the field's width",
          pass: container > 0 && container == editor.frame.width && editor.frame.height >= 19,
          detail: "container \(container), field \(editor.frame.size)"))
      var before = count()
      press(window, code: 36, "\r", [.shift])
      await settle()
      results.append(
        Result(
          check: "⇧⏎ makes a new line", pass: editor.string == "第一行\n" && count() == before,
          detail: "field \(debug(editor.string)), items \(before) → \(count())"))

      editor.insertText("第二行", replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      before = count()
      press(window, code: 36, "\r")
      await settle()
      let sent = lastUser(store, id)
      results.append(
        Result(
          check: "⏎ sends", pass: count() == before + 1 && sent == "第一行\n第二行" && editor.string.isEmpty,
          detail: "items \(before) → \(count()), last message \(debug(sent ?? "nil")), field \(debug(editor.string))"))

      before = count()
      press(window, code: 36, "\r")
      await settle()
      results.append(
        Result(
          check: "⏎ in an empty field sends nothing", pass: count() == before, detail: "items \(before) → \(count())"))

      editor.setMarkedText(
        "zhong", selectedRange: NSRange(location: 5, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      let marked = editor.hasMarkedText()
      before = count()
      press(window, code: 36, "\r")
      await settle()
      results.append(
        Result(
          check: "⏎ while an input method composes does not send",
          pass: marked && count() == before && !editor.hasMarkedText() && editor.string == "zhong",
          detail:
            "marked before \(marked), items \(before) → \(count()), marked after \(editor.hasMarkedText()), field \(debug(editor.string))"
        ))

      editor.selectAll(nil)
      editor.deleteBackward(nil)
      await settle()
      press(window, code: 126, String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), [.numericPad, .function])
      await settle()
      results.append(
        Result(
          check: "↑ at the start of an empty field recalls the last message", pass: editor.string == "第一行\n第二行",
          detail: "field \(debug(editor.string))"))

      editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
      let recalled = editor.string
      press(window, code: 126, String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), [.numericPad, .function])
      await settle()
      results.append(
        Result(
          check: "↑ elsewhere moves the caret, no recall",
          pass: editor.string == recalled && editor.selectedRange().location > 0,
          detail: "caret \(editor.selectedRange().location), field unchanged \(editor.string == recalled)"))

      let busy = store.session(id).busy
      press(window, code: 53, "\u{1b}")
      await settle()
      results.append(
        Result(
          check: "Esc stops the running turn", pass: busy && !store.session(id).busy,
          detail: "busy \(busy) → \(store.session(id).busy)"))
      return results
    }

    private static func find(in view: NSView?) -> ComposerTextView? {
      guard let view else { return nil }
      if let editor = view as? ComposerTextView { return editor }
      for child in view.subviews { if let editor = find(in: child) { return editor } }
      return nil
    }

    private static func lastUser(_ store: ChatStore, _ id: String) -> String? {
      for case .user(_, let text, _) in store.session(id).items.reversed() { return text }
      return nil
    }

    private static func debug(_ text: String) -> String { "\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"" }

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) {
          window.sendEvent(event)
        }
      }
    }
  }
#endif
