// Debug builds only: `-WaviMoreBarCheck <out.json>` (with `-WaviPreview`) opens the toolbar's … row (MoreBar.swift,
// Figma 156C) from inside the app with test icons and quits (0 when every check passed): it lies over the trailing
// toolbar item, as tall as it, its trailing edge on the item's; it opens; the pointer highlights an icon; a click runs
// the icon under it and closes the row; a greyed icon does nothing; … closes without running anything; so do Esc and a
// click outside; closing at once during the animated close tears it down; closed before it opened, it never opens.
// Events go through the app's own queue (no system-wide input).
#if DEBUG
  import AppKit

  @MainActor
  enum MoreBarCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviMoreBarCheck") else { return }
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
        let last = window.toolbar?.items.compactMap(\.view).filter({ $0.window != nil && $0.frame.width > 0 })
          .max(by: { frame($0).maxX < frame($1).maxX })
      else { return [Result(check: "… row", pass: false, detail: "no window with a toolbar")] }

      var ran: [String] = []
      let slots = ["a", "b", "off", "c"].map { name in
        MoreBarSlot(title: name, symbol: "circle", enabled: name != "off") { ran.append(name) }
      }
      let count = slots.count

      // Over the trailing item: the capsule's trailing edge on the item's, as tall as it.
      MoreBar.show(slots, from: last)
      await settle(0.7)
      let item = frame(last)
      let capsule = MoreBar.shown?.frame(in: window) ?? .zero
      check(
        "over the trailing item: its trailing edge, top and bottom on the item's",
        abs(capsule.maxX - item.maxX) < 1 && abs(capsule.minY - item.minY) < 1 && abs(capsule.maxY - item.maxY) < 1,
        "capsule \(capsule) · item \(item)")
      check("it opens", MoreBar.shown?.model.open == true, "open \(String(describing: MoreBar.shown?.model.open))")
      check("one panel", window.childWindows?.count == 1, "child windows \(window.childWindows?.count ?? 0)")

      guard let panel = window.childWindows?.first else {
        check("the pointer and clicks", false, "no panel")
        return results
      }
      // Slot `index`'s centre in the panel (… is `count`).
      let slot = { (index: Int) -> NSPoint in
        let fromTrailing = CGFloat(count - index) + 0.5
        return NSPoint(
          x: panel.frame.width - MoreBar.inset - fromTrailing * MoreBar.slot,
          y: panel.frame.height / 2)
      }
      move(panel, to: slot(1))
      await settle(0.15)
      check("the pointer highlights the icon under it", MoreBar.shown?.model.hovered == 1, "hovered \(hovered())")
      move(panel, to: slot(count))
      await settle(0.15)
      check("… highlights as the last slot", MoreBar.shown?.model.hovered == count, "hovered \(hovered())")

      click(panel, at: slot(2))
      await settle(0.15)
      check("a greyed icon does nothing", ran.isEmpty && MoreBar.shown != nil, "ran \(ran)")
      click(panel, at: slot(1))
      await settle(0.5)
      check("a click runs the icon under it and closes", ran == ["b"] && MoreBar.shown == nil, "ran \(ran)")

      MoreBar.show(slots, from: last)
      await settle(0.7)
      click(panelOf(window), at: slot(count))
      await settle(0.5)
      check("… closes without running anything", ran == ["b"] && MoreBar.shown == nil, "ran \(ran)")

      MoreBar.show(slots, from: last)
      await settle(0.7)
      press(window, 53)
      await settle(0.5)
      check("Esc closes", ran == ["b"] && MoreBar.shown == nil, "ran \(ran)")

      MoreBar.show(slots, from: last)
      await settle(0.7)
      click(window, at: NSPoint(x: window.frame.width / 2, y: window.frame.height / 2))
      await settle(0.5)
      check("a click outside closes", ran == ["b"] && MoreBar.shown == nil, "ran \(ran)")

      // Closing at once while the animated close runs (the window resizing or losing the keyboard then).
      MoreBar.show(slots, from: last)
      await settle(0.7)
      MoreBar.close()
      MoreBar.close(now: true)
      check(
        "closing at once during the animated close tears it down",
        MoreBar.shown == nil && window.childWindows?.isEmpty == true,
        "child windows \(window.childWindows?.count ?? 0)")

      // Closed in the same turn it opened: it never springs open.
      MoreBar.show(slots, from: last)
      let bar = MoreBar.shown
      MoreBar.close()
      await settle(0.1)
      check(
        "closed before it opened, it stays shut", bar?.model.open == false,
        "open \(String(describing: bar?.model.open))")
      MoreBar.close(now: true)
      MoreBar.close(now: true)
      return results
    }

    private static func hovered() -> String { String(describing: MoreBar.shown?.model.hovered) }

    private static func panelOf(_ window: NSWindow) -> NSWindow { window.childWindows?.first ?? window }

    private static func frame(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }

    private static func settle(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Esc, down, through the app's queue, so the row's event monitor sees it as a typed one.
    private static func press(_ window: NSWindow, _ code: UInt16) {
      if let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: code)
      {
        NSApp.postEvent(event, atStart: false)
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
