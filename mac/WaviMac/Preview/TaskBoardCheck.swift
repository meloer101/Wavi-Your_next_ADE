// Debug builds only: `-WaviTaskBoardCheck <out.json>` with `-WaviProfile <dir>`, `-WaviScreen overview` and
// `-WaviOverviewPage tasks` drives the overview's 任务 page (Figma 167B 列表 and 139P 画布, PRD F9 / v1.371) from inside
// the app — keys sent to the window, the canvas's gestures through the calls they make — and writes what each step
// did, then quits (0 when every check passed). The profile's workspace.json has two projects: `p1` a git repository
// on main, `p2` a plain folder; `claude` on the login shell's PATH is a fake that writes its argv to `<cwd>/.fake-argv`,
// and `amp` (a CLI whose first message is typed into its TUI) is a fake TUI that writes its argv to `<cwd>/.fake-argv`
// and the line it receives on Enter to `<cwd>/.fake-message`.
// It checks: the page opens on 列表; the list's new-task row takes the keyboard and ⏎ writes a 待办 card (first line
// the title, the rest the body, with the type and priority picked) into `<profile>/tasks.json`, starting no session;
// the card is on 画布, which offers no way to make one (N and ⇥ make nothing; 贴一张 and 在这里贴一张 are gone from the
// string catalog); 派给主理人… starts the card's leader as
// a new worktree session bound to the card while the board stays, bound before its worktree is made, with the
// remembered effort on its argv; a leader whose bind fails is not started and leaves no worktree; ⏎ on the card opens its session over the board, whose terminal gets the
// leader message on its command line, and Esc closes it; a card in a folder that is not a git repository is not
// dispatched and says why on the card and in 动态; a drag's place is saved; zoom and ! (fit); the filter; ⌘A, ⌫ and ⌘Z;
// 交给 agent… offers a CLI whose prompt is typed (Amp) and handing a card to it starts a session bound to the card
// whose terminal receives the card's worker message; with `$HOME/.fake-amp-dead` present the fake `amp` exits at once,
// and the card handed to it says it did not get it.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum TaskBoardCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ store: WorkspaceStore, _ defaults: UserDefaults = .standard) {
      // 任务 · 列表's 交给 agent…, keys and the menu bar panel (PRD v1.371) on the same profile.
      if let path = defaults.string(forKey: "WaviTaskListCheck") {
        TaskListCheck.run(store, defaults, out: path)
        return
      }
      // 笔记 (PRD v1.371 ③) on the same profile.
      if let path = defaults.string(forKey: "WaviNotebookCheck") {
        NotebookCheck.run(store, defaults, out: path)
        return
      }
      guard let path = defaults.string(forKey: "WaviTaskBoardCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = motion() + (await run(store, profile: defaults.string(forKey: "WaviProfile")))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    /// Every card motion stays finite from its first frame to its last, reduced or not: a NaN scale or angle aborts
    /// the app in -[NSView setFrameTransform:] (crash reports 2026-12-13 19:22, 19:23; a zero-length keyframe).
    private static func motion() -> [Result] {
      let kinds: [TaskNoteCue.Kind?] = [nil, .land, .slide(0), .slide(3), .pin, .done, .cancel]
      var bad: [String] = []
      var samples = 0
      for kind in kinds {
        for reduce in [false, true] {
          let timeline = TaskNoteMotion.timeline(kind.map { TaskNoteCue(kind: $0, count: 1) }, reduce: reduce)
          for frame in 0...Int((timeline.duration * 240).rounded(.up)) {
            let pose = timeline.value(time: Double(frame) / 240)
            samples += 1
            if [pose.scale, pose.angle, pose.y, pose.opacity].allSatisfy(\.isFinite) { continue }
            bad.append("\(kind.map { "\($0)" } ?? "none")\(reduce ? " reduced" : "") at \(frame) / 240 s")
            break
          }
        }
      }
      return [
        Result(
          check: "every card motion (none, land, slide, pin, done, cancel; reduced or not) is finite at every frame",
          pass: bad.isEmpty && samples > kinds.count * 2,
          detail: bad.isEmpty ? "\(samples) poses" : bad.joined(separator: ", "))
      ]
    }

    // One straight-line script, each step reading what the one before it left.
    private static func run(_ store: WorkspaceStore, profile: String?) async -> [Result] {
      guard let profile, !store.isPreview,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let overview = OverviewModel.shown, overview.page == .tasks
      else {
        return [
          Result(
            check: "task board", pass: false,
            detail: "launch with -WaviProfile, -WaviScreen overview and -WaviOverviewPage tasks")
        ]
      }
      let tasks = overview.tasks
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], shortcut: Bool = false)
        async
      {
        press(window, code: code, characters, modifiers, shortcut: shortcut)
        await settle()
      }
      func card(_ id: String?) -> TaskCard? { tasks.tasks.first { $0.id == id } }
      func responder() -> String { window.firstResponder.map { "\(Swift.type(of: $0))" } ?? "none" }
      func onBoard() -> Bool { OverviewModel.shown === overview && overview.page == .tasks }
      func saved() -> String { (try? String(contentsOfFile: "\(profile)/tasks.json", encoding: .utf8)) ?? "" }
      /// Types into the text view that has the keyboard and sends ⏎.
      @discardableResult
      func paste(_ text: String) async -> String? {
        guard await wait(seconds: 3, { window.firstResponder is ComposerTextView }),
          let editor = window.firstResponder as? ComposerTextView
        else { return nil }
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        let typed = "\(editor.identifier?.rawValue ?? "?") \(editor.string)"
        await key(36, "\r")
        return typed
      }

      // (1) The board opens on 列表 with the profile's tasks.json (none yet) and the workspace's projects.
      _ = await wait(seconds: 10) { store.loaded && tasks.loaded && tasks.projects.count == 2 }
      check(
        "the board opens on 列表, empty, with the workspace's two projects",
        overview.taskMode == .list && tasks.loaded && tasks.tasks.isEmpty && tasks.projects.map(\.id) == ["p1", "p2"],
        "mode \(overview.taskMode), loaded \(tasks.loaded), cards \(tasks.tasks.count), projects "
          + "\(tasks.projects.map(\.id))")

      // (2) The new-task row: its field takes the keyboard; ⏎ writes a 待办 card with the type and priority picked.
      let sessionsBefore = store.file.sessions.count
      let field = await wait(seconds: 3) { textView(in: window, id: "taskList.new") != nil }
      if let view = textView(in: window, id: "taskList.new") { window.makeFirstResponder(view) }
      tasks.newTask.kind = .bug
      tasks.newTask.priority = .high
      let typed = await paste("修复登录掉线\n刷新后保持登录")
      _ = await wait(seconds: 5) { tasks.tasks.count == 1 }
      let first = tasks.tasks.first
      let json = OrderedJSON.parse(saved())?["tasks"]?.array?.first
      check(
        "the list's new-task row: ⏎ writes a 待办 card, the first line its title and the rest its body, with its type "
          + "and priority, into tasks.json",
        field && typed?.hasPrefix("taskList.new ") == true && first?.title == "修复登录掉线" && first?.body == "刷新后保持登录"
          && first?.projectId == "p1" && first?.manual == .todo && json?["kind"] == .string("bug")
          && json?["priority"] == .number(2) && tasks.newTask.text.isEmpty,
        "typed \(typed ?? "nil"), card \(first.map { "\($0.title) / \($0.body) / \($0.projectId) / \($0.manual)" } ?? "none"), "
          + "file kind \(json?["kind"]?.string ?? "none") priority \(json?["priority"]?.number.map { "\($0)" } ?? "none"), "
          + "field after \(tasks.newTask.text.debugDescription)")
      try? await Task.sleep(for: .seconds(2))
      check(
        "saving from the list starts no session",
        card(first?.id)?.sessionId == nil
          && store.file.sessions.count == sessionsBefore,
        "session \(card(first?.id)?.sessionId ?? "none"), sessions \(sessionsBefore) → \(store.file.sessions.count)")
      let board = TaskList.board(
        tasks.tasks, projects: tasks.projects.map(\.id), state: { _ in .idle }, hasSession: { _ in false })
      check(
        "the list shows it under its project as 待办 number 1",
        board.groups.first?.projectId == "p1" && board.groups.first?.rows.first?.id == first?.id
          && board.groups.first?.rows.first?.order == 1,
        "\(board.groups.map { "\($0.projectId) \($0.rows.map(\.order))" })")

      // (3) 画布: the card is there, and nothing on it makes a card.
      overview.taskMode = .canvas
      await settle()
      window.makeFirstResponder(nil)
      let onCanvas = await wait(seconds: 3) { tasks.layout(.note).cards.contains { $0.id == first?.id } }
      check("the card written in the list is on 画布", onCanvas, "cards \(tasks.layout(.note).cards.map(\.id))")
      // SwiftUI builds no accessibility tree inside the app without an assistive client, so the menus' and the
      // toolbar's words are checked in the string catalog: a word no view uses any more is gone from it.
      // 加子任务 is 列表's row menu again since P2 (a new-task row under the card); the canvas still has none.
      let catalog = ["贴一张", "在这里贴一张"].filter {
        Bundle.main.localizedString(forKey: $0, value: "∅", table: nil) != "∅"
      }
      let kept = Bundle.main.localizedString(forKey: "适应窗口", value: "∅", table: nil) != "∅"
      check(
        "画布 has no 贴一张, and its menus no 在这里贴一张 (gone from the app)",
        overview.taskMode == .canvas && catalog.isEmpty && kept,
        "still in the catalog \(catalog), catalog read \(kept)")
      let countBefore = tasks.tasks.count
      await key(45, "n")
      tasks.selected = Set([first?.id ?? "-"])
      await key(48, "\t")
      try? await Task.sleep(for: .seconds(1))
      check(
        "N and ⇥ on 画布 make no card and open no field",
        tasks.tasks.count == countBefore
          && !(window.firstResponder is NSTextView),
        "cards \(countBefore) → \(tasks.tasks.count), responder \(responder())")

      // (4) 派给主理人… (the board's own path, dispatchLeader with the picks remembered for Claude): a new worktree
      // session bound to the card; the board stays. 高 is the effort remembered for Claude (Figma 146F).
      UserDefaults.standard.set(["claude": "high"], forKey: LeaderModels.effortsKey)
      defer { UserDefaults.standard.removeObject(forKey: LeaderModels.effortsKey) }
      // What the leader's start looks like just before and just after it is bound to the card.
      var stages: [String] = []
      TaskBoardModel.leaderProbe = { stage, id in
        let path = store.worktree(of: id)?.path ?? ""
        let made = !path.isEmpty && FileManager.default.fileExists(atPath: path)
        let bound = await tasks.list().contains { $0.sessionId == id }
        stages.append("\(stage == .bind ? "bind" : "bound") card \(bound) folder \(made) record \(!path.isEmpty)")
      }
      let remembered = TaskAgentPick()
      remembered.start([.claude])
      if let first { await tasks.dispatchLeader(first, agent: .claude, options: remembered.options, store: store) }
      let bound = await wait(seconds: 30) { card(first?.id)?.sessionId != nil }
      let sessionId = card(first?.id)?.sessionId
      let session = sessionId.flatMap(store.session)
      let worktree = sessionId.flatMap(store.worktree(of:))
      check(
        "派给主理人… starts the leader as a new worktree session bound to the card, and the board stays",
        bound && session?.kind == .agent(.claude) && worktree?.isMain == false
          && worktree?.path.contains("/.tr/worktrees/") == true && card(first?.id)?.note == nil && onBoard(),
        "session \(sessionId ?? "none") \(session?.kind.rawValue ?? ""), worktree \(worktree?.path ?? "none"), "
          + "note \(card(first?.id)?.note ?? "none"), board \(onBoard()), problem \(tasks.problem ?? "none")")
      check(
        "the leader's session is bound to the card before its worktree is made (task-deliver.ts handCardToLeader)",
        stages == ["bind card false folder false record true", "bound card true folder false record true"],
        "\(stages)")

      // (5) ⏎ on the card opens its session over the board; its terminal gets the leader message; Esc closes it.
      tasks.selected = Set([first?.id ?? "-"])
      await key(36, "\r")
      let overlaid = overview.overlay == sessionId && sessionId != nil
      let argvFile = "\(worktree?.path ?? "/nonexistent")/.fake-argv"
      let started = await wait(seconds: 30) { FileManager.default.fileExists(atPath: argvFile) }
      let argv =
        (try? Data(contentsOf: URL(fileURLWithPath: argvFile))).flatMap {
          try? JSONDecoder().decode([String].self, from: $0)
        } ?? []
      let message = first.map {
        TaskCardText.leaderMessage(seq: $0.seq, title: $0.title, body: $0.body, attachments: $0.attachments)
      }
      check(
        "⏎ on the card opens its session over the board, and the leader gets the card on its command line",
        overlaid && started && message.map { argv.contains($0) } == true,
        "overlay \(overview.overlay ?? "none"), started \(started), argv \(argv)")
      let effortAt = argv.firstIndex(of: "--effort")
      check(
        "the effort remembered for the agent (高) reaches the leader's command line",
        effortAt.map { $0 + 1 < argv.count && argv[$0 + 1] == "high" } == true, "argv \(argv)")
      // 派给主理人…: a model its menu no longer lists is 默认 (Redispatch.tsx through `optionsOf`).
      let models = UserDefaults.standard.object(forKey: LeaderModels.key)
      UserDefaults.standard.set(["claude": "opus"], forKey: LeaderModels.key)
      func picked(_ listed: [String]) async -> LeaderOptions {
        let pick = TaskAgentPick()
        pick.start([.claude])
        await pick.load(.claude) { _ in listed.map { GuiConfigValue(value: $0, label: $0) } }
        return pick.options
      }
      let again = await picked(["opus", "sonnet"])
      let stale = await picked(["sonnet"])
      UserDefaults.standard.set(models, forKey: LeaderModels.key)
      check(
        "派给主理人… starts the agent with its remembered model and effort; a model its menu no longer lists is 默认",
        again == LeaderOptions(model: "opus", effort: "high") && stale == LeaderOptions(model: nil, effort: "high"),
        "listed \(String(describing: again)), not listed \(String(describing: stale))")
      await key(53, "\u{1b}")
      check(
        "Esc closes the session over the board and keeps the board",
        overview.overlay == nil && onBoard(), "overlay \(overview.overlay ?? "none"), board \(onBoard())")

      // (6) A card in a folder that is not a git repository: not dispatched, the reason on the card and in 动态.
      let plain = await tasks.create(TaskDraft(projectId: "p2", title: "写发布说明"))
      if let plain { await tasks.dispatchLeader(plain, agent: .claude, store: store) }
      let refused = card(plain?.id)
      let event = tasks.events.first
      check(
        "a card in a folder that is not a git repository is not dispatched and says why",
        refused?.sessionId == nil && refused?.note == LeaderFailure.notGit.note(.zh)
          && event?.kind == .notDispatched && event?.reason == .notGit,
        "card \(refused.map { "\($0.title) session \($0.sessionId ?? "none") note \($0.note ?? "none")" } ?? "none"), "
          + "event \(event.map { "\($0.kind) \($0.reason?.rawValue ?? "")" } ?? "none")")

      // (7) A sub-card as an agent adds one (`wavi task add`), for the delete below.
      let child = await tasks.add(TaskDraft(projectId: "p1", title: "写回归测试", parentId: first?.id, createdBy: sessionId))

      // (8) A drag: the card follows the pointer (overrides), and its place is saved when it is let go.
      if let plain {
        let from = tasks.places([plain.id])[plain.id] ?? TaskPos(x: 0, y: 0)
        let to = TaskPos(x: from.x + 120, y: from.y + 80)
        tasks.overrides = [plain.id: to]
        await tasks.endDrag(save: true)
        check(
          "a dragged card keeps the place it was let go at", card(plain.id)?.pos == to && tasks.overrides.isEmpty,
          "pos \(card(plain.id)?.pos.map { "\($0.x),\($0.y)" } ?? "none"), wanted \(to.x),\(to.y)")
      }

      // (9) Zoom by a step, then ! fits every card into the canvas.
      let before = tasks.view.zoom
      tasks.zoom(step: 1)
      let stepped = abs(tasks.view.zoom - TaskLayout.clampZoom(before * TaskBoardModel.zoomStep)) < 0.001
      tasks.selected = []
      await key(18, "!", [.shift])
      let canvas = CGRect(origin: .zero, size: tasks.size)
      let cards = tasks.layout(TaskLayout.mode(tasks.view.zoom)).cards
      let inside = !cards.isEmpty && cards.allSatisfy { canvas.insetBy(dx: -1, dy: -1).contains(tasks.screenRect($0)) }
      check(
        "zoom steps by 1.25 and ! fits every card into the canvas", stepped && inside,
        "zoom \(before) → stepped \(stepped), fitted \(tasks.view.zoom), canvas \(tasks.size), cards \(cards.count)")

      // (10) The filter keeps the matching cards.
      overview.filter = "发布"
      let filtered = await wait(seconds: 3) { tasks.matching == Set([plain?.id ?? "-"]) }
      overview.filter = ""
      let unfiltered = await wait(seconds: 3) { tasks.matching == nil }
      check(
        "the filter keeps the cards whose words match, and clearing it shows them all", filtered && unfiltered,
        "matching \(tasks.matching?.sorted() ?? [])")

      // (11) ⌘A selects every card; ⌫ removes the selection with an undo; ⌘Z brings it back.
      await key(0, "a", [.command], shortcut: true)
      let all = tasks.selected == Set(tasks.tasks.map(\.id))
      tasks.selected = Set([plain?.id, child?.id].compactMap { $0 })
      let count = tasks.tasks.count
      await key(51, "\u{7f}")
      let removed = await wait(seconds: 5) { tasks.tasks.count == count - 2 }
      let left = tasks.tasks.count
      let undoShown = tasks.undoText != nil
      await key(6, "z", [.command], shortcut: true)
      let restored = await wait(seconds: 5) { tasks.tasks.count == count }
      check(
        "⌘A selects every card, ⌫ removes the selected ones with an undo, ⌘Z brings them back",
        all && removed && undoShown && restored && saved().contains("写发布说明"),
        "all \(all), removed \(removed) (\(count) → \(left)), undo \(undoShown), restored \(restored), cards "
          + "\(tasks.tasks.count), responder \(responder())")
      // (12) A bind that fails (the card was deleted while its leader was being added): the session is never launched,
      // its record goes, and no worktree folder is left behind.
      var lost: (id: String, path: String)?
      let doomed = await tasks.create(TaskDraft(projectId: "p1", title: "会被删掉的卡"))
      TaskBoardModel.leaderProbe = { stage, id in
        guard stage == .bind, let doomed else { return }
        lost = (id, store.worktree(of: id)?.path ?? "")
        await tasks.remove([doomed.id])
      }
      if let doomed { await tasks.dispatchLeader(doomed, agent: .claude, store: store) }
      TaskBoardModel.leaderProbe = nil
      try? await Task.sleep(for: .seconds(2))
      let unbound = tasks.events.first { $0.kind == .notDispatched && $0.seq == doomed?.seq }
      let leftover = lost.map { lost in
        store.session(lost.id) != nil || store.file.worktrees.contains { $0.path == lost.path }
          || FileManager.default.fileExists(atPath: lost.path)
      }
      check(
        "a leader that cannot be bound is not started and leaves no worktree behind",
        lost.map { !$0.path.isEmpty } == true && leftover == false && unbound?.kind == .notDispatched
          && unbound?.reason == .unbound,
        "session \(lost?.id ?? "none") path \(lost?.path ?? "none") leftover \(leftover.map { "\($0)" } ?? "none"), "
          + "event \(unbound.map { "\($0.kind) \($0.reason?.rawValue ?? "")" } ?? "none")")
      // (13) 交给 agent… with an agent whose prompt must be typed into its TUI (Amp): offered, and the card's worker
      // message reaches its terminal, not its command line.
      _ = await wait(seconds: 10) { store.agentsKnown }
      let offered = TaskBoardModel.agents(store)
      check(
        "交给 agent… offers an installed CLI whose first message is typed into its TUI, not only ones taking it on argv",
        offered.contains(.amp) && !AgentLaunch.promptOnCommandLine(.amp),
        "offered \(offered.map(\.rawValue)), promptOnCommandLine \(AgentLaunch.promptOnCommandLine(.amp))")
      let typedCard = await tasks.create(
        TaskDraft(projectId: "p1", title: "打字型 agent 的卡", body: "把这条消息打进它的终端"))
      let typedSessionsBefore = store.file.sessions.count
      if let typedCard { await tasks.handOff(typedCard, agent: .amp, store: store) }
      let typedBound = await wait(seconds: 30) { card(typedCard?.id)?.sessionId != nil }
      let typedSessionId = card(typedCard?.id)?.sessionId
      let typedSession = typedSessionId.flatMap(store.session)
      let typedWorktree = typedSessionId.flatMap(store.worktree(of:))
      let typedMessage =
        typedCard.map {
          Dispatch.withFirstMessageHint(
            TaskCardText.workerMessage(seq: $0.seq, title: $0.title, body: $0.body, attachments: $0.attachments),
            agent: .amp)
        } ?? ""
      let typedArgvFile = "\(typedWorktree?.path ?? "/nonexistent")/.fake-argv"
      _ = await wait(seconds: 20) { FileManager.default.fileExists(atPath: typedArgvFile) }
      let typedArgv =
        (try? Data(contentsOf: URL(fileURLWithPath: typedArgvFile))).flatMap {
          try? JSONDecoder().decode([String].self, from: $0)
        } ?? []
      let messageFile = "\(typedWorktree?.path ?? "/nonexistent")/.fake-message"
      let delivered = await wait(seconds: 45) { FileManager.default.fileExists(atPath: messageFile) }
      let received = (try? String(contentsOfFile: messageFile, encoding: .utf8)) ?? ""
      check(
        "交给 agent… with a typed-prompt agent (Amp) starts a session bound to the card and types its worker message "
          + "into the terminal, not the command line",
        typedBound && typedSession?.kind == .agent(.amp) && typedWorktree?.isMain == false
          && store.file.sessions.count == typedSessionsBefore + 1 && delivered && !typedMessage.isEmpty
          && received == typedMessage && !typedArgv.contains(typedMessage),
        "session \(typedSessionId ?? "none") \(typedSession?.kind.rawValue ?? ""), worktree "
          + "\(typedWorktree?.path ?? "none"), sessions \(typedSessionsBefore) → \(store.file.sessions.count), "
          + "delivered \(delivered), got \(received.prefix(80).debugDescription), want "
          + "\(typedMessage.prefix(80).debugDescription), argv \(typedArgv)")
      // (14) The same hand-off to an agent that quits before its TUI is up: the card says it never got it.
      let dead = (AppEnvironment.current()["HOME"] ?? "/nonexistent") + "/.fake-amp-dead"
      FileManager.default.createFile(atPath: dead, contents: Data())
      let lostCard = await tasks.create(TaskDraft(projectId: "p1", title: "收不到的卡", body: ""))
      if let lostCard { await tasks.handOff(lostCard, agent: .amp, store: store) }
      let noted = await wait(seconds: 90) { card(lostCard?.id)?.note == LeaderFailure.notDelivered.note(AppLang.lang) }
      try? FileManager.default.removeItem(atPath: dead)
      check(
        "a card whose typed message never goes in says so on the card and in 动态",
        noted && tasks.events.contains { $0.reason == .notDelivered && $0.seq == lostCard?.seq },
        "note \(card(lostCard?.id)?.note ?? "none"), bound \(card(lostCard?.id)?.sessionId ?? "none")")
      return results
    }

    /// The text view with this identifier in the window.
    private static func textView(in window: NSWindow, id: String) -> NSTextView? {
      func find(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.identifier?.rawValue == id { return text }
        for sub in view.subviews { if let found = find(sub) { return found } }
        return nil
      }
      return window.contentView.flatMap(find)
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

    /// One key, down and up, straight to the window, so it reaches the focused view as a typed key does. A shortcut
    /// goes the way the application sends one to its key window (the window need not be key): the window's view
    /// hierarchy first, then the main menu.
    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [],
      shortcut: Bool = false
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)
        else { continue }
        if !shortcut {
          window.sendEvent(event)
        } else if type == .keyDown, !window.performKeyEquivalent(with: event) {
          _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
        }
      }
    }
  }
#endif
