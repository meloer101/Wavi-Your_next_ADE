// Debug builds only: `-WaviKeyCheck <out.json>` drives the GUI composer of the session shown from inside the app (keys
// sent to the window, no system-wide input, the window need not be in front; pastes and drops through private
// pasteboards, so your clipboard is never touched) and writes what each step did, then quits: typing does not redraw
// the transcript, stands the caret in the middle of the text and lays out at the field's width; ⇧⏎ / ⌘⇧⏎ make a new line, ⏎ and ⌘⏎ send, ⌃⏎ does nothing, ⏎ while an input method composes does
// not send; Esc stops a running turn and does nothing
// otherwise; a paste of text and a picture together is text, a picture alone enables Paste and becomes a pasted file
// (TIFF as PNG, JPEG as it is) that goes when taken
// out; a file dragged in is accepted and attached, a picture dragged as data is saved, a file of macOS's drag folder is
// copied first; switching sessions gives each its own editor, draft and undo.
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
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    private static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))

    /// One straight-line script of checks, each reading what the step before it left.
    private static func run(_ store: ChatStore, session id: String) async -> [Result] {
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let editor = composer(in: window.contentView)
      else { return [Result(check: "composer", pass: false, detail: "no composer in the window")] }
      let session = store.session(id)
      window.makeFirstResponder(editor)
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
      func count() -> Int { session.items.count }
      func type(_ text: String) {
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
      }
      func enter(_ modifiers: NSEvent.ModifierFlags = []) { press(window, code: 36, "\r", modifiers) }

      func rgba(_ color: NSColor, in appearance: NSAppearance) -> [Int] {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
        return [resolved.redComponent, resolved.greenComponent, resolved.blueComponent, resolved.alphaComponent]
          .map { Int(($0 * 255).rounded()) }
      }
      let field = editor.effectiveAppearance
      let plain = NSAppearance(named: field.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? .darkAqua : .aqua)!
      let textColor = rgba(ComposerTextView.textColor, in: field)
      check(
        "the field's text is the label colour outside the glass",
        textColor == rgba(.labelColor, in: plain) && field.name != plain.name,
        "appearance \(field.name.rawValue), text \(textColor), label there \(rgba(.labelColor, in: field)), "
          + "label outside \(rgba(.labelColor, in: plain))")
      let drawn = TranscriptView.drawn
      for character in "第一行" {
        type(String(character))
        await settle()
      }
      check(
        "typing does not redraw the transcript", TranscriptView.drawn == drawn,
        "transcript drawn \(TranscriptView.drawn - drawn) times over 3 keys")
      let caret = caretAndInk(editor)
      check(
        "the caret stands in the middle of the text it follows",
        caret.map { abs($0.caret.midY - $0.ink.midY) <= 1 && $0.caret.minY <= $0.ink.minY } ?? false,
        caret.map { "caret \($0.caret.minY)–\($0.caret.maxY), text \($0.ink.minY)–\($0.ink.maxY)" } ?? "not measured")
      let container = editor.textContainer?.containerSize.width ?? 0
      check(
        "typed text lays out at the field's width",
        container > 0 && container == editor.frame.width && editor.frame.height >= 19,
        "container \(container), field \(editor.frame.size)")

      var before = count()
      enter([.shift])
      await settle()
      check(
        "⇧⏎ makes a new line", editor.string == "第一行\n" && count() == before,
        "field \(quoted(editor.string)), items \(before) → \(count())")

      type("第二行")
      await settle()
      before = count()
      let drawnBeforeSend = TranscriptView.drawn
      enter()
      await settle()
      check(
        "sending redraws the transcript (the counter counts)", TranscriptView.drawn > drawnBeforeSend,
        "transcript drawn \(TranscriptView.drawn - drawnBeforeSend) times")
      let sent = lastUser(session)
      check(
        "⏎ sends", count() == before + 1 && sent == "第一行\n第二行" && editor.string.isEmpty,
        "items \(before) → \(count()), last message \(quoted(sent ?? "nil")), field \(quoted(editor.string))")

      before = count()
      enter()
      await settle()
      check("⏎ in an empty field sends nothing", count() == before, "items \(before) → \(count())")

      type("甲")
      enter([.command, .shift])
      await settle()
      check(
        "⌘⇧⏎ makes a new line", editor.string == "甲\n" && count() == before,
        "field \(quoted(editor.string)), items \(before) → \(count())")

      enter([.control])
      await settle()
      check(
        "⌃⏎ does nothing", editor.string == "甲\n" && count() == before,
        "field \(quoted(editor.string)), items \(before) → \(count())")

      type("乙")
      enter([.command])
      await settle()
      check(
        "⌘⏎ sends", count() == before + 1 && lastUser(session) == "甲\n乙" && editor.string.isEmpty,
        "items \(before) → \(count()), last message \(quoted(lastUser(session) ?? "nil"))")

      editor.setMarkedText(
        "zhong", selectedRange: NSRange(location: 5, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      let marked = editor.hasMarkedText()
      before = count()
      enter()
      await settle()
      check(
        "⏎ while an input method composes does not send",
        marked && count() == before && !editor.hasMarkedText() && editor.string == "zhong",
        "marked before \(marked), items \(before) → \(count()), marked after \(editor.hasMarkedText()), "
          + "field \(quoted(editor.string))")

      let busy = session.busy
      press(window, code: 53, "\u{1b}")
      await settle()
      check("Esc stops the running turn", busy && !session.busy, "busy \(busy) → \(session.busy)")

      let text = editor.string
      press(window, code: 53, "\u{1b}")
      await settle()
      check(
        "Esc with no turn running does nothing", !session.busy && editor.string == text,
        "busy \(session.busy), field unchanged \(editor.string == text)")

      results += pastes(session)
      results += await drop(editor, session)
      results += await switching(window, editor, store, id)
      return results
    }

    /// Pastes through a private pasteboard (`attachments(from:)` is what ⌘V reads the general one with).
    private static func pastes(_ session: ChatSession) -> [Result] {
      var results: [Result] = []
      let board = NSPasteboard(name: NSPasteboard.Name("app.wavi.keycheck.paste"))
      let png =
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
        .representation(using: .png, properties: [:]) ?? Data()
      let filesBefore = pastedFiles()

      board.clearContents()
      board.declareTypes([.string, .png], owner: nil)
      board.setString("copied words", forType: .string)
      board.setData(png, forType: .png)
      let mixed = ComposerTextView.attachments(from: board)
      results.append(
        Result(
          check: "a paste of text and a picture together is text", pass: mixed.isEmpty && pastedFiles() == filesBefore,
          detail: "attachments \(mixed.count), files written \(pastedFiles() - filesBefore)"))

      board.clearContents()
      board.setData(png, forType: .png)
      let image = ComposerTextView.attachments(from: board)
      let file = image.first
      let written = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
      results.append(
        Result(
          check: "a picture alone becomes a pasted file",
          pass: image.count == 1 && file?.pasted == true && file?.image == true && written
            && file?.path.hasPrefix(PastedImages.folder.path) == true,
          detail: "attachments \(image.count), \(file?.path ?? "no file"), exists \(written)"))
      if let file {
        session.attach([file])
        session.detach(file)
        let gone = !FileManager.default.fileExists(atPath: file.path)
        results.append(
          Result(
            check: "a pasted picture taken out is deleted", pass: gone && !session.draft.attachments.contains(file),
            detail: "file deleted \(gone)"))
      }

      // A screenshot copied with ⌃⇧⌘4 holds only pictures: Paste must be enabled for it, which a plain text view is not.
      board.clearContents()
      board.setData(png, forType: .png)
      let picturesOnly = ComposerTextView.carriesAttachments(board)
      board.clearContents()
      board.setString("copied words", forType: .string)
      let textOnly = ComposerTextView.carriesAttachments(board)
      results.append(
        Result(
          check: "Paste is enabled for a picture alone", pass: picturesOnly && !textOnly,
          detail: "picture \(picturesOnly), text \(textOnly)"))

      let tiff = NSImage(data: png)?.tiffRepresentation ?? Data()
      let jpeg = NSBitmapImageRep(data: png)?.representation(using: .jpeg, properties: [:]) ?? Data()
      var kinds: [String] = []
      let pictures: [(NSPasteboard.PasteboardType, Data)] = [
        (.tiff, tiff), (NSPasteboard.PasteboardType("public.jpeg"), jpeg),
      ]
      for (type, data) in pictures {
        board.clearContents()
        board.setData(data, forType: type)
        for pasted in ComposerTextView.attachments(from: board) {
          kinds.append((pasted.path as NSString).pathExtension)
          PastedImages.remove(pasted.path)
        }
      }
      results.append(
        Result(
          check: "a TIFF picture is pasted as PNG, a JPEG as it is", pass: kinds == ["png", "jpg"],
          detail: "extensions \(kinds)"))

      board.clearContents()
      board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL, "a name" as NSString])
      let files = ComposerTextView.attachments(from: board)
      results.append(
        Result(
          check: "a paste of files is its files, even with text",
          pass: files.map(\.path) == ["/etc/hosts"] && files.first?.pasted == false,
          detail: "attachments \(files.map(\.path))"))
      board.releaseGlobally()
      return results
    }

    /// Files and pictures dragged over the field and dropped, with a dragging info of our own: a file, a picture as
    /// data with its address as text (out of a browser), a file of macOS's drag folder (the screenshot thumbnail).
    private static func drop(_ editor: ComposerTextView, _ session: ChatSession) async -> [Result] {
      var results: [Result] = []
      let board = NSPasteboard(name: NSPasteboard.Name("app.wavi.keycheck.drop"))
      let manager = FileManager.default
      func dropped(_ write: () -> Void) async -> (accepted: Bool, added: [AttachmentState]) {
        session.draft.attachments.removeAll()
        board.clearContents()
        write()
        let info = FileDrag(pasteboard: board, window: editor.window)
        let accepted =
          editor.draggingEntered(info) == .copy && editor.draggingUpdated(info) == .copy
          && editor.performDragOperation(info)
        for _ in 0..<40 where session.draft.attachments.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        return (accepted, session.draft.attachments)
      }

      let file = await dropped { board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL]) }
      results.append(
        Result(
          check: "a dragged file is accepted and attached",
          pass: file.accepted && file.added.map(\.path) == ["/etc/hosts"],
          detail: "accepted \(file.accepted), attached \(file.added.map(\.path))"))

      let registered = ComposerTextView.pictureTypes.allSatisfy(editor.registeredDraggedTypes.contains)
      let png =
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
        .representation(using: .png, properties: [:]) ?? Data()
      let picture = await dropped {
        board.declareTypes([.string, .png], owner: nil)
        board.setString("https://example.com/cat.png", forType: .string)
        board.setData(png, forType: .png)
      }
      let saved = picture.added.first
      results.append(
        Result(
          check: "a picture dragged as data with its address is attached as a saved picture",
          pass: registered && picture.accepted && picture.added.count == 1 && saved?.pasted == true
            && saved?.image == true && saved.map { manager.fileExists(atPath: $0.path) } == true,
          detail: "registered \(registered), accepted \(picture.accepted), attached \(picture.added.map(\.path))"))
      if let saved { PastedImages.remove(saved.path) }

      let dragDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("TemporaryItems/NSIRD_waviKeyCheck_\(UUID().uuidString.prefix(6))").path
      try? manager.createDirectory(atPath: dragDir, withIntermediateDirectories: true)
      try? png.write(to: URL(fileURLWithPath: dragDir + "/Screenshot.png"))
      let thumbnail = await dropped {
        board.writeObjects([URL(fileURLWithPath: dragDir + "/Screenshot.png") as NSURL])
      }
      try? manager.removeItem(atPath: dragDir)
      let copy = thumbnail.added.first?.path ?? ""
      results.append(
        Result(
          check: "a file of macOS's drag folder is copied before it is attached",
          pass: thumbnail.accepted && thumbnail.added.count == 1
            && copy.hasPrefix(PastedImages.folder.path + "/drop-") && manager.fileExists(atPath: copy),
          detail: "accepted \(thumbnail.accepted), attached \(copy)"))
      if !copy.isEmpty { try? manager.removeItem(atPath: (copy as NSString).deletingLastPathComponent) }
      board.releaseGlobally()
      session.draft.attachments.removeAll()
      return results
    }

    /// Switches to the next session in the sidebar and back, with a draft and a composition left in the first.
    private static func switching(_ window: NSWindow, _ first: ComposerTextView, _ store: ChatStore, _ id: String) async
      -> [Result]
    {
      var results: [Result] = []
      func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
      let ownUndo = first.undoManager != nil && first.undoManager !== window.undoManager
      results.append(
        Result(check: "the composer keeps its own undo history", pass: ownUndo, detail: "own undo manager \(ownUndo)"))

      first.selectAll(nil)
      first.deleteBackward(nil)
      first.insertText("草稿A", replacementRange: NSRange(location: NSNotFound, length: 0))
      first.setMarkedText(
        "pin", selectedRange: NSRange(location: 3, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      guard let list = sidebar(in: window.contentView) else {
        results.append(Result(check: "switching sessions", pass: false, detail: "no sidebar list"))
        return results
      }
      window.makeFirstResponder(list)
      press(window, code: 125, down, [.numericPad, .function])
      await settle()
      let second = composer(in: window.contentView)
      let fresh = second != nil && second !== first
      results.append(
        Result(
          check: "another session gets its own composer, empty and not composing",
          pass: fresh && second?.string == "" && second?.hasMarkedText() == false,
          detail:
            "new editor \(fresh), field \(quoted(second?.string ?? "nil")), marked \(second?.hasMarkedText() ?? false)")
      )
      if let second {
        second.undoManager?.undo()
        await settle()
        results.append(
          Result(
            check: "undo there does not bring the other session's text", pass: second.string.isEmpty,
            detail: "field after undo \(quoted(second.string))"))
      }
      window.makeFirstResponder(list)
      press(window, code: 126, up, [.numericPad, .function])
      await settle()
      let back = composer(in: window.contentView)
      let draft = store.session(id).draft.text
      results.append(
        Result(
          check: "switching back finds the session's draft", pass: back?.string == draft && draft.hasPrefix("草稿A"),
          detail: "field \(quoted(back?.string ?? "nil")), draft \(quoted(draft))"))
      return results
    }

    private static func pastedFiles() -> Int {
      (try? FileManager.default.contentsOfDirectory(atPath: PastedImages.folder.path).count) ?? 0
    }

    /// The caret at the end of the text and the text's drawn rows, in the view's points (top down). The caret is the
    /// rect the text view gives input methods for the insertion point, so the window need not be key.
    private static func caretAndInk(_ view: NSTextView) -> (caret: NSRect, ink: NSRect)? {
      guard let window = view.window, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        return nil
      }
      let end = NSRange(location: (view.string as NSString).length, length: 0)
      let onScreen = view.firstRect(forCharacterRange: end, actualRange: nil)
      let caret = view.convert(window.convertFromScreen(onScreen), from: nil)
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
      // Only the text left of the caret: a caret drawn into the picture is not text.
      let columns = 0..<max(0, Int((caret.minX - 1) * scale))
      let rows = (0..<bitmap.pixelsHigh).filter { y in
        columns.contains { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.3 }
      }
      guard let top = rows.first, let bottom = rows.last else { return nil }
      return (caret, NSRect(x: 0, y: CGFloat(top) / scale, width: 1, height: CGFloat(bottom + 1 - top) / scale))
    }

    private static func composer(in view: NSView?) -> ComposerTextView? {
      guard let view else { return nil }
      if let editor = view as? ComposerTextView { return editor }
      return view.subviews.lazy.compactMap { composer(in: $0) }.first
    }

    private static func sidebar(in view: NSView?) -> NSTableView? {
      guard let view else { return nil }
      if let table = view as? NSTableView { return table }
      return view.subviews.lazy.compactMap { sidebar(in: $0) }.first
    }

    private static func lastUser(_ session: ChatSession) -> String? {
      for case .user(let user) in session.items.reversed() { return user.text }
      return nil
    }

    private static func quoted(_ text: String) -> String {
      "\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\""
    }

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

  /// A drag of files over a view, as AppKit describes one to the destination.
  @MainActor
  private final class FileDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?

    init(pasteboard: NSPasteboard, window: NSWindow?) {
      draggingPasteboard = pasteboard
      draggingDestinationWindow = window
    }

    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { NSPoint(x: 20, y: 10) }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation {
      get { .default }
      set {}
    }
    var animatesToDestination: Bool {
      get { false }
      set {}
    }
    var numberOfValidItemsForDrop: Int {
      get { 1 }
      set {}
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
      options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
      searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
      using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
  }
#endif
