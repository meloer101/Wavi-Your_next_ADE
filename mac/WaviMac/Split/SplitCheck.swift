// Debug builds only: `-WaviSplitCheck <out.json>` with `-WaviProfile <dir>` checks the main area's split (PRD F20)
// from inside the app, then quits (0 when every check passed). Run it twice on one fresh profile:
// - First run: four folders under `<profile>/split-projects` become projects through 打开项目's store path, each with a
//   terminal; then ⌘D / ⇧⌘D (the main menu), the picker's rows and filter, picking, a sidebar click filling the picker,
//   the 4-pane cap, ⌥⌘ arrows, a click on a pane, typing into each pane, drops, ⌃⌘W, and that each terminal keeps its
//   one view (its scrollback) while panes are added, moved and closed. The split is left saved.
// - Second run: the saved split comes back with the session that had the keyboard, each pane reattached to its
//   process (its earlier output still on screen); then input latency in a 2×2 split as e2e/split-latency.spec.ts
//   measures it (`-WaviSplitAgent <e2e/cjk-agent.mjs> -WaviSplitNode <node>`): 40 keys into one pane at 120 ms, idle,
//   with the three others streaming 40 lines/s, and with all four streaming. Measured from the key-down to SwiftTerm's
//   display update that shows the answer (the frame it draws next), not to the pixels.
// Keys and clicks go to the window from inside the app (`sendEvent`, the main menu); the window need not be in front.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum SplitCheck {
    /// The main window's panes (set by MainWindow).
    static weak var layout: PaneLayout?
    /// The check is running: the split's menu commands act on the main window without a key window (SplitCommands).
    private(set) static var running = false
    /// The picker's rows as last drawn.
    private(set) static var pickerRows: [String] = []

    static func notePicker(_ rows: [String]) -> Int {
      pickerRows = rows
      return rows.count
    }

    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviSplitCheck") else { return }
      running = true
      let agent = defaults.string(forKey: "WaviSplitAgent")
      let node = defaults.string(forKey: "WaviSplitNode")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results: [Result] = []
          await run(store, terminals, agent: agent, node: node) { name, pass, detail in
            results.append(Result(check: name, pass: pass, detail: detail))
          }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private typealias Check = (String, Bool, String) -> Void

    private static func run(
      _ store: WorkspaceStore, _ terminals: Terminals, agent: String?, node: String?, check: Check
    ) async {
      guard !store.isPreview, UserDefaults.standard.string(forKey: "WaviProfile") != nil else {
        check("split", false, "launch with -WaviProfile <dir> and without -WaviPreview")
        return
      }
      for _ in 0..<50 where !store.loaded { await settle() }
      await settle()
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }), let layout else {
        check("main window", false, "no main window or panes")
        return
      }
      // One size for every run (Figma 139K's window), whatever the screen.
      window.setContentSize(NSSize(width: 1440, height: 900))
      await settle()
      if store.file.split == nil {
        await first(store, terminals, window, layout, check: check)
      } else {
        await second(store, terminals, window, layout, agent: agent, node: node, check: check)
      }
    }

    // MARK: First run

    private static func first(
      _ store: WorkspaceStore, _ terminals: Terminals, _ window: NSWindow, _ layout: PaneLayout, check: Check
    ) async {
      let base = (AppProfile.dir as NSString).appendingPathComponent("split-projects")
      let names = ["alpha", "bravo", "charlie", "delta", "echo"]
      var sessions: [String] = []
      for name in names {
        let folder = (base as NSString).appendingPathComponent(name)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard let project = store.addProject(folder) else { continue }
        let again = store.addProject(folder)
        if again != project { check("a folder is one project", false, "\(project) then \(again ?? "nil")") }
        if let id = store.create(
          NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil))
        {
          sessions.append(id)
        }
      }
      check(
        "five folders become five projects with a terminal each",
        sessions.count == 5 && store.file.projects.map(\.name) == names,
        "projects \(store.file.projects.map(\.name)), sessions \(sessions)")
      guard sessions.count == 5 else { return }
      let (s1, s2, s3, s4, s5) = (sessions[0], sessions[1], sessions[2], sessions[3], sessions[4])
      let panes = Array(sessions.prefix(4))
      layout.setActive(s1)
      await settle(4)
      let view1 = terminalView(s1)
      check(
        "one session fills the area, as before",
        layout.split == nil && layout.panes(s1).map(\.id) == [s1] && view1?.window === window,
        "split \(String(describing: layout.split)), panes \(layout.panes(s1).map(\.id)), view \(view1 != nil)")

      let (mine, clashes) = shortcuts()
      check(
        "the 显示 menu has the split's items, ⌘D ⇧⌘D ⌃⌘W and ⌥⌘ arrows taken by no other item",
        mine == [
          "向右拆分 ⌘D", "向下拆分 ⇧⌘D", "关掉这一格 ⌃⌘W", "移到左边的格 ⌥⌘←", "移到右边的格 ⌥⌘→", "移到上面的格 ⌥⌘↑",
          "移到下面的格 ⌥⌘↓",
        ] && clashes.isEmpty,
        "items \(mine), clashes \(clashes)")

      // ⌘D: a picker beside the focused pane.
      menu("向右拆分")
      await settle()
      check(
        "⌘D opens a pane that picks its session, beside the focused one",
        layout.split
          == .split(dir: .row, children: [.pane(id: s1), .pane(id: SplitNode.pickerPane)], sizes: [0.5, 0.5]),
        "\(describe(layout.split))")
      check(
        "the picker lists the sidebar's other sessions, in its order",
        pickerRows == [s2, s3, s4, s5], "rows \(pickerRows), picking \(layout.picking)")
      layout.pickerFilter = "charlie"
      await settle()
      check("typing filters the picker", pickerRows == [s3], "rows \(pickerRows)")
      // ⏎ in the picker: what PanePicker.pick does.
      layout.setActive(layout.pick(s3) ?? s3)
      await settle(3)
      check(
        "picking shows the session in the new pane and gives it the keyboard",
        layout.split?.paneIds == [s1, s3] && layout.active() == s3 && !layout.picking,
        "\(describe(layout.split)), active \(layout.active() ?? "nil")")
      check(
        "the first terminal is still the same view, on screen",
        terminalView(s1) === view1 && view1?.window === window, "same \(terminalView(s1) === view1)")
      check(
        "the pane with the keyboard has its terminal as first responder",
        window.firstResponder === terminalView(s3), "first responder \(String(describing: window.firstResponder))")

      // ⇧⌘D on charlie, then a sidebar click on bravo fills the picker.
      menu("向下拆分")
      await settle()
      let picker = layout.split?.paneIds ?? []
      layout.setActive(s2)
      await settle(3)
      check(
        "⇧⌘D splits down; a session picked in the sidebar takes the picker's pane",
        picker == [s1, s3, SplitNode.pickerPane] && layout.split?.paneIds == [s1, s3, s2] && layout.active() == s2,
        "after ⇧⌘D \(picker), after the click \(describe(layout.split))")

      // A fourth pane under alpha, then the cap.
      layout.setActive(s1)
      await settle()
      menu("向下拆分")
      await settle()
      layout.setActive(layout.pick(s4) ?? s4)
      await settle(3)
      let four = layout.split
      menu("向右拆分")
      await settle()
      check(
        "four panes at most: ⌘D does nothing then",
        four?.paneIds == [s1, s4, s3, s2] && layout.split == four && !layout.picking,
        "\(describe(four)) then \(describe(layout.split))")

      // ⌥⌘ arrows from delta (bottom left): up to alpha, right to charlie.
      menu("移到上面的格")
      await settle()
      let up = layout.active()
      menu("移到右边的格")
      await settle()
      check(
        "⌥⌘ arrows move the keyboard to the neighbouring pane",
        up == s1 && layout.active() == s3 && window.firstResponder === terminalView(s3),
        "up \(up ?? "nil"), right \(layout.active() ?? "nil")")

      // A click in bravo's pane (bottom right).
      if let pane = layout.panes(layout.active()).first(where: { $0.id == s2 }) {
        click(window, layout, at: CGPoint(x: pane.rect.x + pane.rect.width / 2, y: pane.rect.y + pane.rect.height / 2))
      }
      await settle()
      check(
        "a click in a pane gives it the keyboard", layout.active() == s2 && window.firstResponder === terminalView(s2),
        "active \(layout.active() ?? "nil")")

      // Typing goes to the pane with the keyboard only.
      for (index, id) in panes.enumerated() {
        layout.setActive(id)
        await settle()
        type(window, "echo PANE\(index + 1)-$((40+2))\r")
        await settle()
      }
      await settle(3)
      let screens = panes.map { terminalScreen($0) ?? "" }
      let own = panes.indices.allSatisfy { i in
        screens[i].contains("PANE\(i + 1)-42")
          && panes.indices.allSatisfy { j in j == i || !screens[i].contains("PANE\(j + 1)-42") }
      }
      check(
        "keys typed go to the focused pane's own process", own,
        screens.enumerated().map { "\($0.offset + 1): \($0.element.suffix(80))" }.joined(separator: " | "))

      // Drops (the drag's drop step; the pointer path is the same code).
      let views = panes.map(terminalView)
      let before = layout.split
      if let target = layout.panes(layout.active()).first(where: { $0.id == s1 }) {
        let frame = layout.frame
        let middle = CGPoint(
          x: frame.minX + target.rect.x + target.rect.width / 2, y: frame.minY + target.rect.y + target.rect.height / 2)
        layout.dragMoved(s2, to: middle)
        let label = layout.drag?.drop
        layout.dragEnded(s2, at: middle)
        await settle()
        check(
          "a pane dropped on another's middle swaps them and takes the keyboard",
          label?.zone == .center && label?.refused == nil && layout.split?.paneIds == [s2, s4, s3, s1]
            && layout.active() == s2,
          "drop \(String(describing: label)), \(describe(before)) → \(describe(layout.split))")
        let edge = CGPoint(x: frame.minX + target.rect.x + 6, y: frame.minY + target.rect.y + target.rect.height / 2)
        layout.dragMoved(s5, to: edge)
        let refused = layout.drag?.drop
        layout.dragEnded(s5, at: edge)
        await settle()
        check(
          "a fifth pane is refused at an edge (最多 4 格)",
          refused?.refused == .max && layout.split?.paneIds == [s2, s4, s3, s1],
          "drop \(String(describing: refused)), \(describe(layout.split))")
      }
      check(
        "every terminal kept its view through the moves", zip(views, panes.map(terminalView)).allSatisfy { $0 === $1 },
        "\(views.map { $0 != nil })")

      // 关掉这一格 closes the focused pane; its session runs on, its view is kept.
      layout.setActive(s4)
      await settle()
      menu("关掉这一格")
      await settle(2)
      let running = isRunning(terminals, s4)
      check(
        "关掉这一格 closes the pane, the session keeps running",
        layout.split?.paneIds == [s2, s3, s1] && store.session(s4) != nil && running && terminalView(s4) === views[3],
        "\(describe(layout.split)), running \(running), active \(layout.active() ?? "nil")")

      await store.flush()
      let saved = disk()
      check(
        "the split and the session with the keyboard are saved",
        saved?.split?.paneIds == layout.split?.paneIds && saved?.activeSessionId == layout.active(),
        "file \(describe(saved?.split)), active \(saved?.activeSessionId ?? "nil")")
    }

    // MARK: Second run

    private static func second(
      _ store: WorkspaceStore, _ terminals: Terminals, _ window: NSWindow, _ layout: PaneLayout, agent: String?,
      node: String?, check: Check
    ) async {
      let saved = store.file.split
      await settle(5)
      let ids = layout.split?.sessions ?? []
      check(
        "the saved split comes back with the session that had the keyboard",
        layout.split == saved && layout.active() == store.file.activeSessionId && ids.count == 3,
        "\(describe(layout.split)), active \(layout.active() ?? "nil")")
      let names = Dictionary(
        uniqueKeysWithValues: store.file.sessions.enumerated().map { ($0.element.id, $0.offset + 1) })
      let reattached = ids.allSatisfy { id in
        terminalView(id) != nil && (terminalScreen(id) ?? "").contains("PANE\(names[id] ?? 0)-42")
      }
      check(
        "every pane reattached to its process (its output still on screen)", reattached,
        ids.map { "\($0): \((terminalScreen($0) ?? "nil").suffix(60))" }.joined(separator: " | "))

      guard let agent, let node else {
        check("input latency", false, "launch with -WaviSplitAgent <cjk-agent.mjs> -WaviSplitNode <node>")
        return
      }
      // A 2×2 split of the four sessions, the first one focused.
      let all = Array(store.file.sessions.map(\.id).prefix(4))
      guard all.count == 4 else { return }
      layout.load(
        PaneView(
          split: .split(
            dir: .row,
            children: [
              .split(dir: .column, children: [.pane(id: all[0]), .pane(id: all[2])], sizes: [0.5, 0.5]),
              .split(dir: .column, children: [.pane(id: all[1]), .pane(id: all[3])], sizes: [0.5, 0.5]),
            ], sizes: [0.5, 0.5]),
          activeSessionId: all[0]))
      await settle(5)
      guard case .ready(let daemon) = terminals.phase else {
        check("input latency", false, "no daemon")
        return
      }
      for (index, id) in all.enumerated() {
        daemon.terminal(id).write("clear; exec '\(node)' '\(agent)' \(index + 1) 40 agent\r")
      }
      var ready = false
      for _ in 0..<60 where !ready {
        await settle()
        ready = all.enumerated().allSatisfy {
          (terminalScreen($0.element) ?? "").contains("@@ready \($0.offset + 1)@@")
        }
      }
      check(
        "four panes run the fake agent", ready,
        all.map { (terminalScreen($0) ?? "nil").suffix(40) }.joined(separator: " | "))
      guard ready else { return }
      let focused = all[0]
      focusTerminalView(focused)
      TerminalChanges.watch(focused)
      var typed = 0
      let idle = await latency(window, focused, typed: &typed)
      for id in all.dropFirst() { daemon.terminal(id).write("r") }
      try? await Task.sleep(for: .seconds(5))
      let load = await latency(window, focused, typed: &typed)
      daemon.terminal(focused).write("r")
      try? await Task.sleep(for: .seconds(3))
      let busy = await latency(window, focused, typed: &typed)
      for id in all { daemon.terminal(id).write("s") }
      try? await Task.sleep(for: .milliseconds(500))
      for id in all { daemon.terminal(id).write("q") }
      TerminalChanges.changed = nil
      check(
        "every key is answered with four panes, three or four streaming",
        [idle, load, busy].allSatisfy { $0.missing == 0 },
        "key-down → display update, ms: idle p50 \(idle.p50) / p95 \(idle.p95) / max \(idle.max); "
          + "three streaming p50 \(load.p50) / p95 \(load.p95) / max \(load.max); "
          + "all four p50 \(busy.p50) / p95 \(busy.p95) / max \(busy.max); unanswered \(idle.missing + load.missing + busy.missing); "
          + "longest main-thread stall \(idle.stall) / \(load.stall) / \(busy.stall)"
      )
    }

    struct Latency {
      var p50 = 0
      var p95 = 0
      var max = 0
      var missing = 0
      /// The longest the main thread went without running a 5 ms timer, in ms.
      var stall = 0
    }

    /// 40 `k`s at 120 ms into the pane; the agent answers each with `@@key n@@`. Key-down → the display update that
    /// shows the answer; answers up to 500 ms after the last key count (e2e/split-latency.spec.ts). The acceptance
    /// check (P14) measures its 2×2 split with it.
    static func latency(_ window: NSWindow, _ id: String, typed: inout Int) async -> Latency {
      let base = typed
      typed += 40
      var down: [Double] = []
      var seen: [Int: Double] = [:]
      var last = base
      TerminalChanges.changed = { changed in
        guard changed == id, let screen = terminalScreen(id) else { return }
        let now = CACurrentMediaTime()
        var top = last
        for match in screen.matches(of: /@@key (\d+)@@/) {
          if let n = Int(match.1), n > top { top = n }
        }
        while last < top {
          last += 1
          seen[last] = now
        }
      }
      var stall = 0.0
      var tick = CACurrentMediaTime()
      let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
        let now = CACurrentMediaTime()
        MainActor.assumeIsolated {
          stall = Swift.max(stall, now - tick)
          tick = now
        }
      }
      RunLoop.main.add(timer, forMode: .common)
      defer { timer.invalidate() }
      for _ in 0..<40 {
        down.append(CACurrentMediaTime())
        press(window, code: 40, "k")
        try? await Task.sleep(for: .milliseconds(120))
      }
      for _ in 0..<5 where last < base + 40 { try? await Task.sleep(for: .milliseconds(100)) }
      TerminalChanges.changed = nil
      let samples = down.enumerated().compactMap { index, t in seen[base + index + 1].map { ($0 - t) * 1000 } }.sorted()
      let stalled = Int((stall * 1000).rounded())
      guard !samples.isEmpty else { return Latency(missing: 40, stall: stalled) }
      func at(_ q: Double) -> Int { Int(samples[min(samples.count - 1, Int(q * Double(samples.count)))].rounded()) }
      return Latency(
        p50: at(0.5), p95: at(0.95), max: Int(samples.last!.rounded()), missing: 40 - samples.count, stall: stalled)
    }

    // MARK: Helpers

    private static func isRunning(_ terminals: Terminals, _ id: String) -> Bool {
      guard case .ready(let daemon) = terminals.phase else { return false }
      if case .running = daemon.terminal(id).state { return true }
      return false
    }

    private static func describe(_ node: SplitNode?) -> String {
      guard let node else { return "nil" }
      return node.json.stringify()
    }

    private static func settle(_ times: Int = 1) async {
      for _ in 0..<times { try? await Task.sleep(for: .milliseconds(300)) }
    }

    private static func disk() -> WorkspaceFile? {
      let path = (AppProfile.dir as NSString).appendingPathComponent(WorkspaceImport.workspaceName)
      return (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(OrderedJSON.parse).flatMap {
        WorkspaceFile.sanitize($0, now: 0)
      }
    }

    private static func event(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags,
      type: NSEvent.EventType
    ) -> NSEvent? {
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }

    /// Every item of the main menu, submenus included.
    private static func items(_ menu: NSMenu? = NSApp.mainMenu) -> [NSMenuItem] {
      (menu?.items ?? []).flatMap { [$0] + items($0.submenu) }
    }

    /// A menu item chosen, as a click on it does.
    private static func menu(_ title: String) {
      let title = String(ui: LocalizedStringResource(String.LocalizationValue(title)))
      guard let item = items().first(where: { $0.title == title }), let menu = item.menu else { return }
      menu.performActionForItem(at: menu.index(of: item))
    }

    /// The split's items with their shortcuts, and any other item with the same shortcut.
    private static func shortcuts() -> (mine: [String], clashes: [String]) {
      let titles = ["向右拆分", "向下拆分", "关掉这一格", "移到左边的格", "移到右边的格", "移到上面的格", "移到下面的格"]
        .map { String(ui: LocalizedStringResource(String.LocalizationValue($0))) }
      func key(_ item: NSMenuItem) -> String {
        let mask = item.keyEquivalentModifierMask
        let arrows: [String: String] = ["\u{F702}": "←", "\u{F703}": "→", "\u{F700}": "↑", "\u{F701}": "↓"]
        return (mask.contains(.control) ? "⌃" : "") + (mask.contains(.option) ? "⌥" : "")
          + (mask.contains(.shift) ? "⇧" : "")
          + (mask.contains(.command) ? "⌘" : "") + (arrows[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
      }
      let all = items().filter { !$0.keyEquivalent.isEmpty }
      let mine = all.filter { titles.contains($0.title) }
      let keys: Set = ["⌘D", "⇧⌘D", "⌃⌘W", "⌥⌘←", "⌥⌘→", "⌥⌘↑", "⌥⌘↓"]
      return (
        mine.map { "\($0.title) \(key($0))" },
        all.filter { !titles.contains($0.title) && keys.contains(key($0)) }.map { "\($0.title) \(key($0))" }
      )
    }

    private static func press(_ window: NSWindow, code: UInt16, _ characters: String) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = event(window, code: code, characters, [], type: type) { window.sendEvent(event) }
      }
    }

    private static func type(_ window: NSWindow, _ text: String) {
      for character in text {
        press(window, code: character == "\r" ? 36 : 0, String(character))
      }
    }

    /// A click at a point of the panes' area, through the app (so its local monitors see it).
    private static func click(_ window: NSWindow, _ layout: PaneLayout, at point: CGPoint) {
      guard let content = window.contentView else { return }
      let global = CGPoint(x: layout.frame.minX + point.x, y: layout.frame.minY + point.y)
      let local = NSPoint(x: global.x, y: content.isFlipped ? global.y : content.bounds.height - global.y)
      let location = content.convert(local, to: nil)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let event = NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        {
          NSApp.sendEvent(event)
        }
      }
    }
  }
#endif
