// Debug builds only: `-WaviGlassMenuCheck <out.json>` (with `-WaviPreview`) opens the toolbar's glass menu
// (GlassMenu.swift, Figma 150A / 150B) from inside the app with test rows and quits (0 when every check passed):
// where it sits under a leading and the trailing toolbar item, ↑ / ↓ skipping a greyed row and wrapping, ⏎ running
// the highlighted row, a row's own shortcut, Esc, a click outside, the pointer highlighting and a click running a row,
// a click on a greyed row doing nothing. Events go through the app's own queue (no system-wide input).
#if DEBUG
  import AppKit

  @MainActor
  enum GlassMenuCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviGlassMenuCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run()
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run() async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.toolbar != nil && $0.canBecomeMain }),
        let views = window.toolbar?.items.compactMap(\.view).filter({ $0.window != nil && $0.frame.width > 0 }),
        let first = views.min(by: { frame($0).minX < frame($1).minX }),
        let last = views.max(by: { frame($0).maxX < frame($1).maxX })
      else { return [Result(check: "glass menu", pass: false, detail: "no window with a toolbar")] }

      var ran: [String] = []
      func items() -> [[GlassMenuItem]] {
        [
          [
            GlassMenuItem(id: "off", title: "Off", symbol: "xmark", enabled: false, help: "why not") {
              ran.append("off")
            },
            GlassMenuItem(id: "one", title: "One", symbol: "checkmark") { ran.append("one") },
          ],
          [
            GlassMenuItem(id: "two", title: "Two", symbol: "arrow.up", count: "↑2") { ran.append("two") },
            GlassMenuItem(
              id: "keyed", title: "Keyed", symbol: "folder", keys: GlassMenuKeys(key: "j", modifiers: .command)
            ) {
              ran.append("keyed")
            },
          ],
        ]
      }
      let toolbarBottom = window.contentLayoutRect.maxY

      // Under the leftmost item: on its leading edge, the top on the toolbar's bottom edge.
      GlassMenu.show(items(), from: first)
      await settle()
      let leading = GlassMenu.shown?.frame(in: window) ?? .zero
      check(
        "under a leading item: its leading edge on the item's, its top on the toolbar's bottom",
        abs(leading.minX - frame(first).minX) < 1 && abs(leading.maxY - toolbarBottom) < 1,
        "menu \(leading) · item \(frame(first)) · toolbar bottom \(toolbarBottom)")

      // Under the rightmost item: it would leave the window, so its trailing edge goes on the item's.
      GlassMenu.show(items(), from: last)
      await settle()
      let trailing = GlassMenu.shown?.frame(in: window) ?? .zero
      let flips = frame(last).minX + trailing.width > window.frame.width - 8
      check(
        "under the trailing item: inside the window, on the item's trailing edge when the leading one would not fit",
        trailing.maxX <= window.frame.width
          && abs(
            (flips ? trailing.maxX : trailing.minX)
              - (flips ? frame(last).maxX : frame(last).minX)) < 1
          && abs(trailing.maxY - toolbarBottom) < 1,
        "menu \(trailing) · item \(frame(last)) · window width \(window.frame.width)")
      check(
        "only one menu at a time", window.childWindows?.count == 1,
        "child windows \(window.childWindows?.count ?? 0)")

      // Keys: ↓ skips the greyed first row, ↓ ↓ wrap, ↑ goes back, ⏎ runs and closes.
      press(window, 125)
      await settle()
      let firstDown = GlassMenu.shown?.model.highlighted
      press(window, 125)
      press(window, 125)
      await settle()
      let wrapped = GlassMenu.shown?.model.highlighted
      press(window, 126)
      await settle()
      let up = GlassMenu.shown?.model.highlighted
      check(
        "↓ skips the greyed row, the ends wrap, ↑ goes back",
        firstDown == 1 && wrapped == 3 && up == 2,
        "↓ \(String(describing: firstDown)) · ↓↓ \(String(describing: wrapped)) · ↑ \(String(describing: up))")
      press(window, 36)
      await settle()
      check("⏎ runs the highlighted row and closes", ran == ["two"] && GlassMenu.shown == nil, "ran \(ran)")

      // A row's own shortcut.
      GlassMenu.show(items(), from: first)
      await settle()
      press(window, 38, "j", modifiers: .command)
      await settle()
      check("a row's shortcut runs it", ran.last == "keyed" && GlassMenu.shown == nil, "ran \(ran)")

      // Esc closes without running anything.
      GlassMenu.show(items(), from: first)
      await settle()
      let before = ran.count
      press(window, 53)
      await settle()
      check("Esc closes", GlassMenu.shown == nil && ran.count == before, "ran \(ran)")

      // A click outside closes it.
      GlassMenu.show(items(), from: first)
      await settle()
      click(window, at: NSPoint(x: window.frame.width / 2, y: window.frame.height / 2))
      await settle()
      check("a click outside closes", GlassMenu.shown == nil && ran.count == before, "ran \(ran)")

      // The pointer: hovering a row highlights it, a click runs it; a greyed row neither highlights nor runs.
      GlassMenu.show(items(), from: first)
      await settle()
      if let panel = window.childWindows?.first {
        let row = { (index: Int) -> NSPoint in
          // Row centres from the top: the padding, then 24 pt rows, the separator before the second group.
          let top =
            GlassMenu.padding + GlassMenu.rowHeight * (CGFloat(index) + 0.5)
            + (index >= 2 ? GlassMenu.separator : 0)
          return NSPoint(x: panel.frame.width / 2, y: panel.frame.height - top)
        }
        move(panel, to: row(1))
        await settle()
        let hovered = GlassMenu.shown?.model.highlighted
        move(panel, to: row(0))
        await settle()
        let greyHover = GlassMenu.shown?.model.highlighted
        click(panel, at: row(0))
        await settle()
        let greyStillOpen = GlassMenu.shown != nil
        click(panel, at: row(1))
        await settle()
        check(
          "hover highlights, a click runs; a greyed row does neither",
          hovered == 1 && greyHover == nil && greyStillOpen && ran.last == "one" && GlassMenu.shown == nil,
          "hover \(String(describing: hovered)) · grey hover \(String(describing: greyHover)) · ran \(ran)")
      } else {
        check("hover highlights, a click runs; a greyed row does neither", false, "no panel")
      }
      GlassMenu.close()
      return results
    }

    private static func frame(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    /// A key, down, through the app's queue, so the menu's event monitor sees it as a typed one.
    private static func press(
      _ window: NSWindow, _ code: UInt16, _ characters: String = "", modifiers: NSEvent.ModifierFlags = []
    ) {
      let characters = characters.isEmpty ? keyCharacters(code) : characters
      if let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
      {
        NSApp.postEvent(event, atStart: false)
      }
    }

    private static func keyCharacters(_ code: UInt16) -> String {
      switch code {
      case 125: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
      case 126: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
      case 36: "\r"
      case 53: "\u{1b}"
      default: ""
      }
    }

    /// A left click at a point in the window's coordinates, through the app's queue.
    private static func click(_ window: NSWindow, at point: NSPoint) {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        {
          NSApp.postEvent(event, atStart: false)
        }
      }
    }

    /// The pointer moving over the panel, to its view, as its tracking area would deliver it.
    private static func move(_ panel: NSWindow, to point: NSPoint) {
      if let event = NSEvent.mouseEvent(
        with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
      {
        panel.contentView?.mouseMoved(with: event)
      }
    }
  }
#endif
