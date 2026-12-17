// Debug builds only: `-WaviMenuCheck <out.json>` (with `-WaviProfile <dir>`: it adds a project to that profile's
// workspace and starts terminals in its daemon) checks the menus and shortcuts (ROADMAP N4 P3), then quits (0 when
// every check passed). Four parts:
// - A tab as the name field (Figma 140F), drawn off screen: it has the keyboard with the name selected, typing replaces
//   the name, ↵ ends it, and so does Esc.
// - Pure: a typed session name as it is saved; ⌘J's queue; ⌘+ / ⌘- / ⌘0's limits; 设置 · 快捷键 lists only keys the app
//   binds, with ⌃⌘S and ⌃⌘W; ⌘K's actions name the project and follow the board and the right panel.
// - The menu bar: every item of Figma 140I–K with its keys, ⌘W only on 关闭会话, no window Close.
// - Along the real path, with a terminal session in a window of its own: a rename is saved and kept from the agent's
//   title; ⌘T's tab is the same agent in the same worktree; ⌘F counts and selects matches; ⌘+ makes only that terminal
//   bigger and ⌘0 brings it back.
// `-WaviMenuShots <dir>`: the find bar over that terminal, a tab as the name field and ⌘K drawn off screen in both
// appearances, for comparing with Figma 140F–H.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum MenuCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private static var shots: String?

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ gitButtons: GitButtons,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviMenuCheck") else { return }
      shots = defaults.string(forKey: "WaviMenuShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = pure()
          shootTabsAndPalette(store, guis, gitButtons)
          results += await renameField(store)
          results += menus()
          results += await live(store, terminals)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // MARK: Pure

    private static func pure() -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      let titles = [
        WorkspaceStore.sessionTitle("  修 \n  登录\t接口  "), WorkspaceStore.sessionTitle(" \n "),
        WorkspaceStore.sessionTitle(String(repeating: "长", count: 250)).map { "\($0.count)" },
      ]
      check(
        "a typed name: white space runs become one space, ends trimmed, blank kept out, 200 characters at most",
        titles == ["修 登录 接口", nil, "200"], "\(titles)")

      func state(_ status: WaviKit.SessionStatus, at: Double) -> SessionState {
        var state = SessionState(kind: .agent(.claude), now: at, options: SessionState.Options(lastActivityAt: at))
        state.status = status
        return state
      }
      let sessions: [(id: String, state: SessionState)] = [
        ("done", state(.doneUnread, at: 50)), ("busy", state(.running, at: 90)), ("ask-old", state(.needsYou, at: 10)),
        ("broken", state(.error, at: 70)), ("ask-new", state(.needsYou, at: 30)),
      ]
      let walk = [nil, "ask-new", "ask-old", "broken", "done", "busy"].map {
        StatusRules.nextAttention(sessions, after: $0) ?? "none"
      }
      check(
        "⌘J walks the sessions that need you, most urgent first (等你处理, 出错, 已完成; newer first), round to the first",
        walk == ["ask-new", "ask-old", "broken", "done", "ask-new", "ask-new"]
          && StatusRules.nextAttention([("busy", state(.running, at: 1))], after: nil) == nil,
        "\(walk)")

      let id = "menu-check-zoom"
      var sizes: [Int] = []
      for _ in 0..<20 { TerminalZoom.step(id, .bigger) }
      sizes.append(TerminalZoom.size(id))
      TerminalZoom.step(id, .reset)
      sizes.append(TerminalZoom.size(id))
      for _ in 0..<10 { TerminalZoom.step(id, .smaller) }
      sizes.append(TerminalZoom.size(id))
      TerminalZoom.step(id, .reset)
      check(
        "⌘+ stops at 28, ⌘0 is back at 13, ⌘- stops at 9", sizes == [28, 13, 9] && TerminalZoom.size(id) == 13,
        "\(sizes)")

      let rows = ShortcutsPane.groups.flatMap(\.rows)
      let keys = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, ShortcutsPane.keys($0)) })
      let leftover = rows.map(\.id).filter(ShortcutsPane.unbound.contains)
      check(
        "设置 · 快捷键 lists only bound keys: ⌃⌘S for the sidebar, ⌃⌘W for a pane, ⇧⌘O for a project's window, ⌘L "
          + "for the browser's address",
        leftover.isEmpty && keys["toggle-sidebar"] == "⌃⌘S" && keys["close-pane"] == "⌃⌘W"
          && keys["open-project-in-window"] == "⇧⌘O" && keys["address"] == "⌘L" && keys["find"] == "⌘F"
          && keys["next-attention"] == "⌘J" && keys["new-tab"] == "⌘T",
        "\(rows.count) rows, sidebar \(keys["toggle-sidebar"] ?? "nil"), pane \(keys["close-pane"] ?? "nil"), window "
          + "\(keys["open-project-in-window"] ?? "nil"), address \(keys["address"] ?? "nil")")

      let context = PaletteContext(project: "acme-web", onBoard: true, inspectorOpen: true, git: nil)
      let actions = ShellState.preview.paletteEntries(without: [], context).filter { $0.section == .actions }
      let drawn = actions.map { $0.detail.isEmpty ? $0.title : "\($0.title) \($0.detail)" }
      check(
        "⌘K's actions (140H): the new-session ones name the project; 关闭看板 / 关闭右侧栏 while they are open",
        drawn == [
          "新建会话… acme-web", "新建 Claude Code 会话 acme-web", "新建 Codex 会话 acme-web", "新建终端 acme-web", "打开项目…",
          "定时任务", "关闭看板", "显示或隐藏侧栏", "关闭右侧栏", "打开设置",
        ], "\(drawn)")
      return results
    }

    // MARK: The menu bar

    private struct Item {
      let title: String
      let key: String
      let modifiers: NSEvent.ModifierFlags
    }

    private static func menus() -> [Result] {
      var items: [Item] = []
      func walk(_ menu: NSMenu) {
        for item in menu.items {
          items.append(
            Item(
              title: item.title, key: item.keyEquivalent,
              modifiers: item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])))
          if let sub = item.submenu { walk(sub) }
        }
      }
      guard let main = NSApp.mainMenu else { return [Result(check: "menus", pass: false, detail: "no main menu")] }
      walk(main)
      let command: NSEvent.ModifierFlags = [.command]
      let expected: [(String, String, NSEvent.ModifierFlags)] = [
        ("额度…", "u", [.command, .shift]), ("定时任务…", "t", [.command, .shift]), ("新建会话", "n", command),
        ("新建标签", "t", command), ("下一个标签", "\t", [.control]), ("上一个标签", "\t", [.control, .shift]),
        ("打开项目…", "o", command), ("在新窗口中打开项目…", "o", [.command, .shift]), ("关闭会话", "w", command),
        ("在终端中查找…", "f", command),
        ("跳转到…", "k", command), ("看板", "a", [.command, .shift]), ("下一个需要你的会话", "j", command),
        ("重命名会话", "", []), ("Git 下一步", "m", [.command, .shift]), ("显示 / 隐藏侧栏", "s", [.command, .control]),
        ("显示 / 隐藏右侧栏", "b", [.command, .shift]), ("向右拆分", "d", command), ("关掉这一格", "w", [.command, .control]),
        ("把这一格移到新窗口", "", []), ("放大", "+", command), ("缩小", "-", command), ("实际大小", "0", command),
        ("退出并结束所有会话…", "q", [.command, .option]),
      ]
      let missing = expected.filter { want in
        !items.contains { $0.title == want.0 && $0.key.lowercased() == want.1 && $0.modifiers == want.2 }
      }.map(\.0)
      // ⇧⌘O right under 打开项目… (the Electron app's File menu).
      let open = items.firstIndex { $0.title == "打开项目…" }
      let inWindow = items.firstIndex { $0.title == "在新窗口中打开项目…" }
      let ordered = open.map { $0 + 1 } == inWindow
      let plainW = items.filter { $0.key.lowercased() == "w" && $0.modifiers == command }.map(\.title)
      let gone = ["命令面板", "关闭", "Close"].filter { title in items.contains { $0.title == title } }
      return [
        Result(
          check: "the menus have 140I–K's items with their keys, ⇧⌘O under 打开项目…; ⌘W is only 关闭会话; no window Close or "
            + "命令面板",
          pass: missing.isEmpty && plainW == ["关闭会话"] && gone.isEmpty && ordered,
          detail: "missing \(missing), ⌘W on \(plainW), left \(gone), ⇧⌘O under 打开项目… \(ordered)")
      ]
    }

    // MARK: Live

    private static func live(_ store: WorkspaceStore, _ terminals: Terminals) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(seconds: 20) {
        if case .ready = terminals.phase { return store.loaded }
        return false
      }
      guard case .ready(let daemon) = terminals.phase else {
        return [Result(check: "live", pass: false, detail: "phase \(terminals.phase), loaded \(store.loaded)")]
      }
      let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-menus-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      guard let project = store.addProject(folder),
        let shell = store.create(NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil))
      else { return [Result(check: "live", pass: false, detail: "could not add a project and its session")] }

      // Rename.
      store.renameSession(shell, "  修 登录\n接口 ")
      store.renameSession(shell, "   ")
      await store.flush()
      let saved = disk()?.sessions.first { $0.id == shell }
      check(
        "重命名会话 saves the name as the user's (the agent's title no longer replaces it); a blank name keeps it",
        store.session(shell)?.title == "修 登录 接口" && saved?.title == "修 登录 接口" && saved?.titleSource == .user,
        "title \(store.session(shell)?.title ?? "nil"), saved \(saved?.title ?? "nil") \(String(describing: saved?.titleSource))"
      )

      // ⌘T.
      let request = store.newTabRequest(like: shell)
      let tab = request.flatMap { store.create($0) }
      check(
        "⌘T opens a tab of the same agent in the same worktree",
        tab != nil && request?.agent == .shell && request?.ui == nil && request?.plan == .current
          && store.session(tab ?? "")?.worktreeId == store.session(shell)?.worktreeId,
        "request \(String(describing: request)), same worktree \(store.session(tab ?? "")?.worktreeId == store.session(shell)?.worktreeId)"
      )

      // ⌘F and ⌘+, on the terminal in a window of its own.
      await store.prepare(shell)
      guard let spawn = store.spawnRequest(shell) else {
        return results + [Result(check: "live", pass: false, detail: "no launch for the terminal")]
      }
      let window = NSWindow(
        contentRect: NSRect(x: -3000, y: -3000, width: 800, height: 500), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: TerminalPane(session: shell, request: spawn, takesFocus: false).environment(terminals))
      window.orderBack(nil)
      _ = await wait(seconds: 10) {
        if case .running = daemon.terminal(shell).state { return true }
        return false
      }
      // The output has the word three times; the typed line has it in no case.
      daemon.terminal(shell).write("printf 'FI%s\\n' ND-ME ND-ME ND-ME\r")
      let printed = await wait(seconds: 5) { terminalMatchCount(shell, "find-me") == 3 }
      let found = findInTerminal(shell, "find-me", backwards: true)
      let selected = terminalSelection(shell)
      let none = terminalMatchCount(shell, "nothing-here-x")
      let missed = findInTerminal(shell, "nothing-here-x", backwards: true)
      clearTerminalFind(shell)
      check(
        "⌘F counts the matches (case ignored) and selects the one above; a word that is not there finds nothing",
        printed && found && selected == "FIND-ME" && none == 0 && !missed,
        "three \(printed), found \(found), selected \(selected ?? "nil"), absent \(none), absent found \(missed)")

      let before = (terminalFontSize(shell), terminalColumns(shell))
      TerminalZoom.step(shell, .bigger)
      TerminalZoom.step(shell, .bigger)
      let bigger = (terminalFontSize(shell), terminalColumns(shell))
      TerminalZoom.step(shell, .reset)
      let reset = (terminalFontSize(shell), terminalColumns(shell))
      check(
        "⌘+ makes that terminal bigger (fewer columns), the other session keeps 13, ⌘0 brings it back",
        before.0 == 13 && bigger.0 == 15 && (bigger.1 ?? 0) < (before.1 ?? 0) && TerminalZoom.size(tab ?? "") == 13
          && reset.0 == 13 && reset.1 == before.1,
        "before \(before), bigger \(bigger), reset \(reset)")

      window.close()
      if shots != nil {
        let find = TerminalFind()
        find.query = "find-me"
        find.open(shell)
        shoot("140G-find", size: NSSize(width: 1128, height: 260)) {
          VStack(spacing: 0) {
            TerminalFindBar(session: shell)
            TerminalPane(session: shell, request: spawn, takesFocus: false)
              .padding(.horizontal, 20)
          }
          .background(Color(nsColor: .sessionColumn))
          .environment(find).environment(terminals)
        }
      }
      store.remove([shell] + [tab].compactMap { $0 })
      await store.flush()
      return results
    }

    // MARK: Rename field

    /// A tab turned into the name field (Figma 140F) has the keyboard with the whole name selected at once, typing
    /// replaces the name, and ↵ ends the editing.
    private static func renameField(_ store: WorkspaceStore) async -> [Result] {
      let shell = ShellState.preview
      let status = StatusStore.preview(shell)
      let tabs = SessionTabs(state: { shell }, status: status)
      tabs.renaming = "cookie"
      let title = shell.worktree(of: "cookie").tabs.first { $0.id == "cookie" }?.title ?? ""
      let window = NSWindow(
        contentRect: NSRect(x: -3000, y: -3000, width: 520, height: 52), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: SessionTabBar(tabs: shell.worktree(of: "cookie").tabs, selection: .constant("cookie")) { _, _ in }
          .padding(8).frame(width: 520, height: 52)
          .environment(Overlays()).environment(tabs).environment(status).environment(store))
      window.orderBack(nil)
      defer { window.close() }
      let editor = { window.firstResponder as? NSTextView }
      let field = { editor()?.delegate as? NSTextField }
      let focused = await wait(seconds: 3) { field() != nil }
      let first = field()
      let text = editor()?.string ?? ""
      let selected = editor()?.selectedRange()
      editor()?.insertText("新名字", replacementRange: NSRange(location: NSNotFound, length: 0))
      let typed = editor()?.string ?? ""
      editor()?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      func hasField(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view is NSTextField || view.subviews.contains { hasField($0) }
      }
      // Gone from the window, not only from the state: set again at once, the same field would stay.
      let ended = await wait(seconds: 2) { tabs.renaming == nil && !hasField(window.contentView) }
      // Esc, on a field opened again: it takes the keyboard, so ↵ left no editor behind for the field that went.
      tabs.renaming = "cookie"
      let refocused = await wait(seconds: 3) { field().map { $0 !== first } ?? false }
      editor()?.insertText("不要", replacementRange: NSRange(location: NSNotFound, length: 0))
      editor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      let cancelled = await wait(seconds: 2) { tabs.renaming == nil }
      return [
        Result(
          check:
            "a tab as the name field has the keyboard with the whole name selected; typing replaces it, ↵ ends it, so does Esc",
          pass: focused && !title.isEmpty && text == title
            && selected == NSRange(location: 0, length: (title as NSString).length) && typed == "新名字" && ended
            && refocused && cancelled,
          detail:
            "focused \(focused), text \(text), selected \(String(describing: selected)), typed \(typed), ended \(ended), "
            + "Esc: focused \(refocused), ended \(cancelled)"
        )
      ]
    }

    // MARK: Shots

    /// 140F's tab bar with Cookie 会话迁移 as the name field, and 140H's palette, from the preview's drawn sessions.
    private static func shootTabsAndPalette(_ store: WorkspaceStore, _ guis: GuiSessions, _ gitButtons: GitButtons) {
      guard shots != nil else { return }
      let shell = ShellState.preview
      let status = StatusStore.preview(shell)
      let tabs = SessionTabs(state: { shell }, status: status)
      tabs.renaming = "cookie"
      let overlays = Overlays()
      shoot("140F-rename", size: NSSize(width: 520, height: 52)) {
        SessionTabBar(tabs: shell.worktree(of: "cookie").tabs, selection: .constant("cookie")) { _, _ in }
          .padding(8)
          .environment(overlays).environment(tabs).environment(status).environment(store)
      }
      let commands = WindowCommands(toggleBoard: {}, toggleSidebar: {}, schedules: {})
      shoot("140H-palette", size: NSSize(width: 760, height: 720)) {
        CommandPalette(
          state: shell, closed: [], selection: .constant(.session("cookie")), selectedTab: .constant("cookie"),
          commands: commands, opener: ProjectOpener(store: store, guis: guis) { _ in }, project: nil,
          context: PaletteContext(project: "acme-web")
        )
        .background(Color(nsColor: .sessionColumn))
        .environment(overlays).environment(gitButtons)
      }
    }

    /// Writes `<shots>/<name>-light.png` and `-dark.png` of a view drawn in a window off screen.
    private static func shoot(_ name: String, size: NSSize, _ view: () -> some View) {
      guard let shots else { return }
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(rootView: view().frame(width: size.width, height: size.height))
        let window = NSWindow(
          contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: (shots as NSString).appendingPathComponent("\(name)-\(suffix).png")))
        window.close()
      }
    }

    private static func disk() -> WorkspaceFile? {
      let path = (AppProfile.dir as NSString).appendingPathComponent(WorkspaceImport.workspaceName)
      return (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(OrderedJSON.parse).flatMap {
        WorkspaceFile.sanitize($0, now: 0)
      }
    }

    private static func wait(seconds: Int, _ done: () -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }
  }

#endif
