// Debug builds only: `-WaviTaskListCheck <out.json>` with `-WaviProfile <dir>`, `-WaviScreen overview` and
// `-WaviOverviewPage tasks` drives 任务 · 列表's 交给 agent… and keys and the menu bar panel (PRD v1.371, Figma 167B /
// 167D) from inside the app and writes what each step did, then quits (0 when every check passed). The profile is
// TaskBoardCheck's: `p1` a git repository on main, `p2` a plain folder, a fake `claude` on the login shell's PATH that
// writes its argv to `<cwd>/.fake-argv`. Claude's models are given (opus, sonnet), not asked of the fake.
// It checks: the status item is in the menu bar; ↑ / ↓ move along the list's rows and hold at the ends, ⏎ opens the
// selected card; ⌘⏎ opens the selected 待办's agent picker and ⏎ there starts one worker session bound to the card
// before its worktree is made, whose command line has the card as its first message (not the leader text) and the
// model and effort remembered for Claude; the panel opens under the status item as the key window while another app
// stays the active one (NSRunningApplication; AppKit's own isActive turns true for a key non-activating panel), with
// the text taking the keyboard; ⏎ there saves a 待办 and starts nothing; ⌘⏎ saves it and
// opens the picker, and ⏎ starts one worker bound to it. With `-WaviTaskListShots <dir>` it then writes the panel
// (idle, and with text typed) and the list with a hovered row, light and dark, as PNGs.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum TaskListCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func run(_ store: WorkspaceStore, _ defaults: UserDefaults, out path: String) {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await steps(store, profile: defaults.string(forKey: "WaviProfile"))
          if let dir = defaults.string(forKey: "WaviTaskListShots") { await shots(store, dir: dir) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    // One straight-line script, each step reading what the one before it left.
    private static func steps(_ store: WorkspaceStore, profile: String?) async -> [Result] {
      guard profile != nil, !store.isPreview,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let overview = OverviewModel.shown, overview.page == .tasks
      else {
        return [
          Result(
            check: "task list", pass: false,
            detail: "launch with -WaviProfile, -WaviScreen overview and -WaviOverviewPage tasks")
        ]
      }
      let tasks = overview.tasks
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func card(_ id: String?) -> TaskCard? { tasks.tasks.first { $0.id == id } }
      func argv(_ sessionId: String?) async -> [String] {
        let file = "\(sessionId.flatMap(store.worktree(of:))?.path ?? "/nonexistent")/.fake-argv"
        _ = await wait(seconds: 30) { FileManager.default.fileExists(atPath: file) }
        return (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap {
          try? JSONDecoder().decode([String].self, from: $0)
        } ?? []
      }
      func flag(_ argv: [String], _ name: String) -> String? {
        argv.firstIndex(of: name).flatMap { $0 + 1 < argv.count ? argv[$0 + 1] : nil }
      }
      /// The terminal starts when its session is shown: over the board, then closed again.
      func show(_ sessionId: String?) async -> [String] {
        overview.overlay = sessionId
        let out = await argv(sessionId)
        overview.overlay = nil
        await settle()
        return out
      }

      // Claude's remembered picks (opus is listed, high is one of its levels), restored at the end.
      let saved = [LeaderModels.key, LeaderModels.effortsKey, LeaderModels.agentKey].map {
        ($0, UserDefaults.standard.object(forKey: $0))
      }
      defer { for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) } }
      UserDefaults.standard.set(["claude": "opus"], forKey: LeaderModels.key)
      UserDefaults.standard.set(["claude": "high"], forKey: LeaderModels.effortsKey)
      UserDefaults.standard.set("claude", forKey: LeaderModels.agentKey)
      TaskBoardModel.modelsOverride = { agent in
        agent == .claude
          ? [GuiConfigValue(value: "opus", label: "Opus"), GuiConfigValue(value: "sonnet", label: "Sonnet")] : []
      }
      defer { TaskBoardModel.modelsOverride = nil }

      // (1) The status item.
      _ = await wait(seconds: 10) {
        store.loaded && tasks.loaded && tasks.projects.count == 2 && TaskMenuBar.shared != nil
      }
      let item = TaskMenuBar.shared?.item
      check(
        "the menu bar has Wavi's 任务 status item (checklist)",
        item?.isVisible == true && item?.button?.image != nil && item?.button?.action != nil,
        "item \(item == nil ? "none" : "visible \(item?.isVisible == true), image \(item?.button?.image != nil)")")

      // (2) Three 待办 in p1: high first, then the older.
      let a = await tasks.create(TaskDraft(projectId: "p1", title: "修复登录掉线", body: "刷新后保持登录", priority: .high))
      let b = await tasks.create(TaskDraft(projectId: "p1", title: "暗色模式下表格边框看不见"))
      let c = await tasks.create(TaskDraft(projectId: "p1", title: "写发布说明"))
      let ids = [a?.id, b?.id, c?.id].compactMap { $0 }
      let listed = await wait(seconds: 5) { tasks.listOrder == ids }
      check("the list draws the three 待办 in the order they are taken", listed, "order \(tasks.listOrder), made \(ids)")

      // (3) ↑ / ↓ move along the rows and hold at the ends; ⏎ opens the selected card (its detail: no session).
      // The board takes the keyboard as a row's click gives it: the panel's row opens the card (here its detail).
      tasks.openRequest = ids[0]
      _ = await wait(seconds: 3) { tasks.detail == ids[0] }
      tasks.detail = nil
      await settle()
      tasks.selected = [ids[0]]
      var walked: [String] = []
      for code: UInt16 in [125, 125, 125, 126] {
        press(window, code: code, arrow(code), [.numericPad, .function])
        await settle()
        walked.append(tasks.selected.first.map { id in ids.firstIndex(of: id).map { "\($0)" } ?? id } ?? "none")
      }
      check("↓ ↓ ↓ ↑ in the list: rows 1, 2, 2 (held), 1", walked == ["1", "2", "2", "1"], "\(walked)")
      press(window, code: 36, "\r")
      let opened = await wait(seconds: 3) { tasks.detail == ids[1] }
      check("⏎ opens the selected card", opened, "detail \(tasks.detail ?? "none")")
      tasks.detail = nil
      await settle()

      // (4) The panel, opened while another app is in front: key without activating Wavi, the text has the keyboard.
      guard let bar = TaskMenuBar.shared else { return results }
      let panel = bar.panel
      // NSApp.isActive turns true while a non-activating panel is key; the app in front is what the system says.
      func front() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "none" }
      let me = NSRunningApplication.current
      NSApp.deactivate()
      _ = await wait(seconds: 3) { !me.isActive }
      let hid = me.isActive
      if me.isActive {
        // Wavi in front: hidden, the app behind it comes forward, and its windows come back without activating it.
        NSApp.hide(nil)
        _ = await wait(seconds: 3) { !me.isActive }
        NSApp.unhideWithoutActivation()
      }
      try? await Task.sleep(for: .seconds(1))
      let frontBefore = front()
      bar.open()
      let keyed = await wait(seconds: 3) {
        panel.isKeyWindow && (panel.firstResponder as? NSTextView)?.identifier?.rawValue == TaskPanelView.fieldId
      }
      let anchor = bar.item.button?.window?.frame
      let stillBehind = !me.isActive && NSWorkspace.shared.frontmostApplication != me
      let underItem = anchor.map { panel.frame.maxY < $0.minY && panel.frame.maxY > $0.minY - 12 } == true
      check(
        "the panel opens under the status item as the key window, its text taking the keyboard, while another app "
          + "stays in front",
        keyed && stillBehind && underItem && panel.frame.width == TaskMenuBar.width,
        "key \(panel.isKeyWindow), responder \(panel.firstResponder.map { "\(type(of: $0))" } ?? "none"), front "
          + "\(frontBefore) → \(front()) (Wavi active \(me.isActive)), panel \(panel.frame), item "
          + "\(anchor.map { "\($0)" } ?? "none")")

      // (5) ⏎ saves a 待办 in the remembered project and starts nothing.
      let state = bar.state
      let sessionsMid = store.file.sessions.count
      let typedSaved = await typeText(panel, "导出配置时带上定时任务")
      let keyAtReturn = "\(NSApp.keyWindow.map { "\(type(of: $0))" } ?? "none") visible \(panel.isVisible) hid \(hid)"
      post(panel, code: 36, "\r")
      let saved1 = await wait(seconds: 5) { tasks.tasks.contains { $0.title == "导出配置时带上定时任务" } }
      try? await Task.sleep(for: .seconds(2))
      let made = tasks.tasks.first { $0.title == "导出配置时带上定时任务" }
      check(
        "⏎ in the panel saves the text as a 待办 card in the project picked and starts nothing",
        typedSaved && saved1 && made?.projectId == state.draft.project && made?.sessionId == nil
          && store.file.sessions.count == sessionsMid && state.draft.text.isEmpty && state.handing == nil
          && panel.isVisible,
        "key \(keyAtReturn), typed \(typedSaved), card \(made.map { "\($0.title) \($0.projectId) \($0.sessionId ?? "-")" } ?? "none"), "
          + "sessions \(sessionsMid) → \(store.file.sessions.count), text \(state.draft.text.debugDescription)")
      let rows = state.panel(state.cards)
      check(
        "the panel lists the project's 待办 in the list's order",
        rows.active.isEmpty && rows.todo.map(\.id) == ids + [made?.id ?? "-"],
        "active \(rows.active.map(\.id)), todo \(rows.todo.map(\.id))")

      // (6) ⌘⏎ saves it and opens the picker; ⏎ starts one worker bound to it.
      let typedHand = await typeText(panel, "设置页加导出按钮")
      post(panel, code: 36, "\r", [.command])
      let handing = await wait(seconds: 5) { state.handing != nil }
      let handed = state.handing
      try? await Task.sleep(for: .seconds(1))
      let sessionsHand = store.file.sessions.count
      post(panel, code: 36, "\r")
      let started = await wait(seconds: 30) { card(handed)?.sessionId != nil }
      let second = card(handed)
      try? await Task.sleep(for: .seconds(1))
      check(
        "⌘⏎ in the panel saves the card and opens the picker; ⏎ starts one worker bound to it",
        typedHand && handing && second?.title == "设置页加导出按钮" && started && state.handing == nil
          && store.file.sessions.count == sessionsHand + 1,
        "typed \(typedHand), picker \(handing) card \(second?.title ?? "none") session \(second?.sessionId ?? "none"), "
          + "sessions \(sessionsHand) → \(store.file.sessions.count)")
      let argv2 = await show(second?.sessionId)
      check(
        "the panel's worker gets the card as its first message, with the remembered model and effort",
        second.map {
          argv2.contains(
            TaskCardText.workerMessage(seq: $0.seq, title: $0.title, body: $0.body, attachments: $0.attachments))
        } == true && flag(argv2, "--model") == "opus" && flag(argv2, "--effort") == "high", "argv \(argv2)")

      // (7) Esc closes the panel.
      if !panel.isKeyWindow { bar.open() }
      bar.focusText()
      post(panel, code: 53, "\u{1b}")
      let closed = await wait(seconds: 3) { !panel.isVisible }
      check("Esc in the panel closes it", closed, "visible \(panel.isVisible)")
      // (8) ⌘⏎ on the first 待办: its picker; ⏎ there starts its worker, bound before its worktree is made.
      var stages: [String] = []
      TaskBoardModel.leaderProbe = { stage, id in
        let path = store.worktree(of: id)?.path ?? ""
        let made = !path.isEmpty && FileManager.default.fileExists(atPath: path)
        let bound = await tasks.list().contains { $0.sessionId == id }
        stages.append("\(stage == .bind ? "bind" : "bound") card \(bound) folder \(made)")
      }
      defer { TaskBoardModel.leaderProbe = nil }
      let sessionsBefore = store.file.sessions.count
      // Wavi in front, as when the list is used: the picker's window takes the keyboard when it opens.
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
      _ = await wait(seconds: 3) { NSRunningApplication.current.isActive }
      tasks.selected = [ids[0]]
      press(window, code: 36, "\r", [.command])
      let picking = await wait(seconds: 3) { tasks.handOff == ids[0] }
      // The picker asks Claude's models when it opens; ⏎ once it lists them.
      try? await Task.sleep(for: .seconds(1))
      let popover = NSApp.windows.first { $0.isVisible && "\(type(of: $0))".contains("Popover") }
      // ⏎: the popover's default button when it has the keyboard, else the board's (it holds no control that takes it).
      let popoverKey = popover?.isKeyWindow == true
      if let popover, popoverKey { post(popover, code: 36, "\r") } else { press(window, code: 36, "\r") }
      let bound = await wait(seconds: 30) { card(ids[0])?.sessionId != nil }
      let worker = card(ids[0])?.sessionId
      let session = worker.flatMap(store.session)
      let worktree = worker.flatMap(store.worktree(of:))
      try? await Task.sleep(for: .seconds(1))
      let oneClaude = session?.kind == .agent(.claude) && worktree?.isMain == false
      let oneMore = store.file.sessions.count == sessionsBefore + 1
      check(
        "⌘⏎ on a 待办 opens 交给 agent…'s picker, and ⏎ there starts one worktree session of Claude bound to the card",
        picking && popover != nil && bound && oneClaude && oneMore && tasks.handOff == nil,
        "picker \(picking) window \(popover.map { "\(type(of: $0))" } ?? "none") key \(popoverKey), session \(worker ?? "none") "
          + "\(session?.kind.rawValue ?? ""), worktree \(worktree?.path ?? "none"), sessions \(sessionsBefore) → "
          + "\(store.file.sessions.count)")
      check(
        "the worker is bound to the card before its worktree is made (as 派给主理人…)",
        stages == ["bind card false folder false", "bound card true folder false"], "\(stages)")
      let first = await show(worker)
      let message = a.map {
        TaskCardText.workerMessage(seq: $0.seq, title: $0.title, body: $0.body, attachments: $0.attachments)
      }
      check(
        "its first message is the card (title, body, card #N), not the leader text",
        message.map(first.contains) == true && !first.contains { $0.contains("[Wavi task board]") },
        "argv \(first)")
      check(
        "the model and effort remembered for Claude (opus, high) reach its command line",
        flag(first, "--model") == "opus" && flag(first, "--effort") == "high", "argv \(first)")

      return results
    }

    // MARK: - Shots

    /// The panel idle and typed, and the list with a hovered row; light, then dark.
    private static func shots(_ store: WorkspaceStore, dir: String) async {
      guard let bar = TaskMenuBar.shared, let overview = OverviewModel.shown,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
      else { return }
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      let tasks = overview.tasks
      let state = bar.state
      let todo = state.panel(state.cards).todo.first?.id
      for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        AppTheme.apply(NSAppearance(named: look))
        state.draft.text = ""
        state.draft.kind = .feature
        state.draft.priority = nil
        state.handing = nil
        state.hovered = nil
        bar.open()
        try? await Task.sleep(for: .seconds(1.5))
        write(WindowSnapshot.image(of: bar.panel), "\(dir)/panel-idle-\(name).png")
        state.draft.text = "Safari 下点复制按钮没反应\n只在 17.2 上出现，Chrome 正常"
        state.draft.kind = .bug
        state.draft.priority = .high
        state.hovered = todo
        try? await Task.sleep(for: .seconds(1))
        write(WindowSnapshot.image(of: bar.panel), "\(dir)/panel-typed-\(name).png")
        bar.close()
        state.draft.text = ""
        tasks.selected = []
        tasks.hovered = tasks.listOrder.first { id in
          tasks.tasks.first { $0.id == id }.map { $0.sessionId == nil } == true
        }
        try? await Task.sleep(for: .seconds(1.5))
        write(WindowSnapshot.image(of: window), "\(dir)/list-hover-\(name).png")
        tasks.hovered = nil
      }
    }

    private static func write(_ image: CGImage?, _ path: String) {
      guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { return }
      try? data.write(to: URL(fileURLWithPath: path))
    }

    // MARK: - Input

    /// Types into the panel's text through its text input, as an input method delivers text.
    private static func typeText(_ panel: NSWindow, _ text: String) async -> Bool {
      guard let field = panel.firstResponder as? NSTextView else { return false }
      field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
      await settle()
      return field.string == text
    }

    private static func arrow(_ code: UInt16) -> String {
      String(Character(UnicodeScalar(code == 125 ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!))
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(300)) }

    private static func wait(seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for event in events(window, code: code, characters, modifiers) { window.sendEvent(event) }
    }

    /// One key through the application's event queue, as the keyboard delivers it: the key window gets it and it is
    /// the application's current event while it is handled (the panel's field tells ⌘⏎ from ⏎ by it).
    private static func post(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for event in events(window, code: code, characters, modifiers) { NSApp.postEvent(event, atStart: false) }
    }

    private static func events(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags
    ) -> [NSEvent] {
      [NSEvent.EventType.keyDown, .keyUp].compactMap {
        NSEvent.keyEvent(
          with: $0, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
      }
    }
  }
#endif
