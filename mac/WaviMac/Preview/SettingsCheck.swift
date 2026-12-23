// Debug builds only: `-WaviSettingsCheck <out.json>` drives the settings window (Figma 138N) from inside the app — keys
// to the window as AppKit routes them (key equivalents first, then the focused view), no system-wide input, the app
// need not be in front — writes what each step did and quits (0 when all pass): ⌘, opens it on 外观 where 138N puts
// its parts; ↑ / ↓ move through the sections and stop at the ends; Tab leaves the list for the pane's controls; each
// theme applies at once and is stored; 字重 细 / 常规 / 中等 is stored and redraws the chat rows and the composer on
// screen; 对话 · 英文字体 is stored and redraws the messages in it while the composer keeps the system font; the launch appearance is `-WaviAppearance` when given, else the stored theme; Esc and ⌘W close it (⌘W no session), and ⌘,
// opens it again on the section it was closed on. The stored theme, weight, chat font and section are put back at the
// end.
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum SettingsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ overlays: Overlays, launch: LaunchPreview, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviSettingsCheck") else { return }
      // What init applied, before anything changes it.
      let launched = NSApp.appearance?.name
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(overlays, launch: launch, launched: launched)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    private static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))

    private static func run(_ overlays: Overlays, launch: LaunchPreview, launched: NSAppearance.Name?) async
      -> [Result]
    {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func settle(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
      let store = UserDefaults.standard
      let savedTheme = store.object(forKey: AppTheme.key)
      let savedWeight = store.object(forKey: ChatWeight.key)
      let savedChatFont = store.object(forKey: ChatTypeface.latinKey)
      let savedSection = store.object(forKey: SettingsWindow.sectionKey)
      // The first open is on 外观, whatever an earlier run left.
      store.set(SettingsSection.appearance.rawValue, forKey: SettingsWindow.sectionKey)
      defer {
        store.set(savedTheme, forKey: AppTheme.key)
        store.set(savedWeight, forKey: ChatWeight.key)
        store.set(savedChatFont, forKey: ChatTypeface.latinKey)
        store.set(savedSection, forKey: SettingsWindow.sectionKey)
        NSApp.appearance = launched.flatMap(NSAppearance.init(named:))
      }

      let expected = launch.appearance ?? AppTheme.appearance(AppTheme.stored)?.name
      check(
        "the launch appearance is -WaviAppearance when given, else the stored theme", launched == expected,
        "override \(launch.appearance?.rawValue ?? "none"), stored \(AppTheme.stored.rawValue), "
          + "applied \(launched?.rawValue ?? "system")")
      let overrideWins = AppTheme.atLaunch(override: .aqua, stored: .dark)?.name == .aqua
      let storedOtherwise = AppTheme.atLaunch(override: nil, stored: .dark)?.name == .darkAqua
      let systemIsNil = AppTheme.atLaunch(override: nil, stored: .system) == nil
      check(
        "the Debug override wins over a stored theme", overrideWins && storedOtherwise && systemIsNil,
        "light over stored dark \(overrideWins), stored dark alone \(storedOtherwise), system → nil \(systemIsNil)")

      // ⌘, through the main menu, as a typed ⌘, goes (unless -WaviOverlay settings opened it already).
      if settingsWindow == nil, let main = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
        press(main, code: 43, ",", [.command])
        await settle(1000)
      }
      guard let window = settingsWindow else {
        check("⌘, opens the settings window", false, "windows \(NSApp.windows.map { $0.identifier?.rawValue ?? "-" })")
        return results
      }
      check(
        "⌘, opens the settings window, and the request is cleared", window.isVisible && !overlays.settings,
        "visible \(window.isVisible), Overlays.settings \(overlays.settings), size \(window.frame.size)")
      check(
        "it opens on 外观", SettingsProbe.section == .appearance,
        "section \(SettingsProbe.section?.rawValue ?? "nil")")
      // VoiceOver names each pop-up by its row (the button alone reads only its value).
      let popUps = all(NSPopUpButton.self, in: window.contentView).filter {
        $0.identifier?.rawValue.hasPrefix("appearance.") == true
      }
      let unnamed = popUps.filter { ($0.accessibilityLabel() ?? "").isEmpty }.compactMap { $0.identifier?.rawValue }
      let language = popUps.first { $0.identifier?.rawValue == "appearance.language" }?.accessibilityLabel()
      check(
        "外观's pop-ups carry their row's label for VoiceOver",
        popUps.count >= 6 && unnamed.isEmpty
          && language == String(ui: "界面语言"),
        "pop-ups \(popUps.count), unnamed \(unnamed), 界面语言's \(language ?? "nil")")
      let title = SettingsProbe.title ?? .null
      let item = SettingsProbe.firstItem ?? .null
      check(
        "外观's title sits where 138N puts it (256, 18)", near(title.minX, 256) && near(title.minY, 18),
        "title frame \(title)")
      check(
        "the first section row is 138N's pill (26, 56, 184 × 32)",
        near(item.minX, 26) && near(item.minY, 56) && near(item.width, 184) && near(item.height, 32),
        "row frame \(item), list frame \(SettingsProbe.list ?? .null)")

      // The section list is a focusable stack (rows 34 apart, Figma 141A), not a table: the view that holds the
      // keyboard when the window opens is it.
      guard SettingsProbe.listFocused, let list = window.firstResponder else {
        check(
          "section list", false,
          "the list does not hold the keyboard at opening (first responder \(String(describing: window.firstResponder)))"
        )
        return results
      }
      window.makeFirstResponder(list)
      press(window, code: 125, down, [.numericPad, .function])
      await settle()
      let afterDown = SettingsProbe.section
      press(window, code: 126, up, [.numericPad, .function])
      await settle()
      let afterUp = SettingsProbe.section
      press(window, code: 126, up, [.numericPad, .function])
      await settle()
      let atTop = SettingsProbe.section
      check(
        "↓ / ↑ move through the sections and stop at the top",
        afterDown == .agents && afterUp == .appearance && atTop == .appearance,
        "↓ \(afterDown?.rawValue ?? "nil"), ↑ \(afterUp?.rawValue ?? "nil"), ↑ again \(atTop?.rawValue ?? "nil")")
      for _ in 0..<8 {
        press(window, code: 125, down, [.numericPad, .function])
        await settle(150)
      }
      let atBottom = SettingsProbe.section
      for _ in 0..<7 {
        press(window, code: 126, up, [.numericPad, .function])
        await settle(150)
      }
      check(
        "↓ stops at the last section, ↑ walks back to 外观",
        atBottom == .shortcuts && SettingsProbe.section == .appearance,
        "after 8 × ↓ \(atBottom?.rawValue ?? "nil"), after 7 × ↑ \(SettingsProbe.section?.rawValue ?? "nil")")

      window.makeFirstResponder(list)
      press(window, code: 48, "\t")
      await settle()
      let responder = window.firstResponder
      let reached =
        (responder.map { String(describing: type(of: $0)) } ?? "nil") + ", list focused \(SettingsProbe.listFocused)"
      press(window, code: 125, down, [.numericPad, .function])
      await settle()
      let arrowsStill = SettingsProbe.section == .agents
      press(window, code: 126, up, [.numericPad, .function])
      await settle()
      if NSApp.isFullKeyboardAccessEnabled {
        check(
          "Tab leaves the list for the pane's controls", responder is NSControl && responder !== list,
          "keyboard navigation on, first responder \(reached)")
      } else {
        // With macOS keyboard navigation off, Tab reaches only lists and text fields (System Settings · Keyboard):
        // the list is the only stop, so it keeps the focus and the arrows still move the sections.
        check(
          "Tab follows the system's keyboard navigation (off: the list keeps the focus)",
          SettingsProbe.listFocused && arrowsStill,
          "keyboard navigation off, first responder \(reached), ↓ after Tab moves the section \(arrowsStill)")
      }

      let segmented = all(NSSegmentedControl.self, in: window.contentView)
      // Both have three segments; 主题's first is 跟随系统.
      let threes = segmented.filter { $0.segmentCount == 3 }
      let isTheme = { (control: NSSegmentedControl) in control.label(forSegment: 0) == String(ui: "跟随系统") }
      guard let theme = threes.first(where: isTheme), let weight = threes.first(where: { !isTheme($0) }) else {
        check("theme and weight controls", false, "segmented controls \(segmented.map(\.segmentCount))")
        return results
      }
      let systemDark = store.string(forKey: "AppleInterfaceStyle") == "Dark"
      for (segment, value, name) in [
        (2, "dark", NSAppearance.Name.darkAqua), (1, "light", .aqua), (0, "system", systemDark ? .darkAqua : .aqua),
      ] {
        choose(theme, segment)
        await settle()
        let applied = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let fixed = value == "system" ? NSApp.appearance == nil : NSApp.appearance?.name == name
        let windowFollows = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name
        check(
          "主题 \(value) applies at once and is stored",
          store.string(forKey: AppTheme.key) == value && applied == name && fixed && windowFollows,
          "stored \(store.string(forKey: AppTheme.key) ?? "nil"), app \(applied?.rawValue ?? "nil"), "
            + "NSApp.appearance \(NSApp.appearance?.name.rawValue ?? "nil"), window follows \(windowFollows)")
      }

      // The main window's composer and transcript rows, as drawn now.
      let main = NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
      let composer = first(ComposerTextView.self, in: main?.contentView)
      var weights: [String] = []
      var redrawn = true
      var composerFollows = composer != nil
      for (segment, value, nsWeight) in [(2, 500, NSFont.Weight.medium), (0, 300, .light), (1, 400, .regular)] {
        ChatFontProbe.drawn = [:]
        choose(weight, segment)
        await settle()
        let stored = store.integer(forKey: ChatWeight.key)
        let rows = ChatFontProbe.drawn[value] ?? 0
        let font = composer?.font
        weights.append(
          "\(value): stored \(stored), rows redrawn \(rows), composer \(font.map { "\($0.fontName)" } ?? "none")")
        redrawn = redrawn && stored == value && rows > 0
        let drawn = CGFloat(ChatSize.composer(ChatSize.standard))
        composerFollows = composerFollows && font == NSFont.systemFont(ofSize: drawn, weight: nsWeight)
      }
      check(
        "字重 细 / 常规 / 中等 is stored and redraws the chat rows and the composer on screen",
        redrawn && composerFollows, weights.joined(separator: "; "))

      // 对话 · 英文字体: the user's and the agent's messages redraw in it; the composer keeps the system font. The menu
      // lists the installed families once they are read.
      let family = "Georgia"
      let chatLatin = all(NSPopUpButton.self, in: window.contentView).first {
        $0.identifier?.rawValue == "appearance.chatLatinFont"
      }
      var listed = -1
      for _ in 0..<20 where listed < 0 {
        listed = chatLatin?.indexOfItem(withRepresentedObject: family) ?? -1
        if listed < 0 { await settle(250) }
      }
      if let chatLatin, listed >= 0 {
        ChatFontProbe.messages = [:]
        chatLatin.selectItem(at: listed)
        chatLatin.sendAction(chatLatin.action, to: chatLatin.target)
        await settle()
        let cjk = store.string(forKey: ChatTypeface.cjkKey) ?? ChatTypeface.defaultCJK
        let messages = ChatFontProbe.messages["\(family)|\(cjk)"] ?? 0
        let font = composer?.font
        check(
          "对话 · 英文字体 is stored and redraws the messages in it; the composer keeps the system font",
          store.string(forKey: ChatTypeface.latinKey) == family && messages > 0
            && font == NSFont.systemFont(ofSize: CGFloat(ChatSize.composer(ChatSize.standard)), weight: .regular),
          "stored \(store.string(forKey: ChatTypeface.latinKey) ?? "nil"), messages redrawn \(messages), "
            + "composer \(font.map { "\($0.fontName)" } ?? "none")")
      } else {
        check(
          "对话 · 英文字体 is stored and redraws the messages in it; the composer keeps the system font", false,
          "menu \(chatLatin == nil ? "missing" : "has no \(family)")")
      }

      // Closed on 指令: ⌘, brings it back there.
      window.makeFirstResponder(list)
      press(window, code: 125, down, [.numericPad, .function])
      await settle(150)
      press(window, code: 125, down, [.numericPad, .function])
      await settle()
      let closedOn = SettingsProbe.section

      press(window, code: 53, "\u{1b}")
      await settle(600)
      check("Esc closes settings", !window.isVisible, "visible \(window.isVisible)")

      if let main = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
        press(main, code: 43, ",", [.command])
        await settle(1000)
      }
      guard let again = settingsWindow, again.isVisible else {
        check("⌘, opens it again after closing", false, "no settings window")
        return results
      }
      check(
        "⌘, opens it again on the section it was closed on",
        closedOn == .instructions && SettingsProbe.section == .instructions,
        "closed on \(closedOn?.rawValue ?? "nil"), reopened on \(SettingsProbe.section?.rawValue ?? "nil")")
      // ⌘W as AppKit routes it (the window's key equivalents before the menus): the File menu's ⌘W is 关闭会话, so it
      // closes settings only if the window takes it first, and no session may close.
      let sessions = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.count
      press(again, code: 13, "w", [.command])
      await settle(600)
      let close = menuItems(NSApp.mainMenu).first {
        $0.keyEquivalent == "w" && $0.keyEquivalentModifierMask == .command
      }
      check(
        "⌘W closes settings, not a session", !again.isVisible && SettingsProbe.closedSessions == 0,
        "visible \(again.isVisible), sessions closed \(SettingsProbe.closedSessions), main windows \(sessions), "
          + "menu's ⌘W \(close?.title ?? "none")")
      return results
    }

    private static var settingsWindow: NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(SettingsScene.id) == true }
    }

    private static func menuItems(_ menu: NSMenu?) -> [NSMenuItem] {
      (menu?.items ?? []).flatMap { [$0] + menuItems($0.submenu) }
    }

    private static func near(_ value: CGFloat, _ target: CGFloat) -> Bool { abs(value - target) <= 3 }

    /// A segment clicked: selected, then its action sent, as NSSegmentedControl does on a click.
    private static func choose(_ control: NSSegmentedControl, _ segment: Int) {
      control.selectedSegment = segment
      control.sendAction(control.action, to: control.target)
    }

    private static func first<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
      guard let view else { return nil }
      if let match = view as? T { return match }
      return view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }

    private static func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
      guard let view else { return [] }
      return (view as? T).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
    }

    /// One key, down and up, as NSApplication routes it: the window's key equivalents, then the menus, then the
    /// focused view. Sent to the given window, so the app need not be active.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)
        else { continue }
        if type == .keyDown,
          window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        {
          continue
        }
        window.sendEvent(event)
      }
    }
  }
#endif
