// Debug builds only: `-WaviTaskBoardCheck <out.json>` with `-WaviProfile <dir>`, `-WaviScreen overview`,
// `-WaviOverviewPage tasks` and `-taskBoard.leader claude` drives the overview's 任务 page (Figma 139P, PRD F9) from
// inside the app — keys sent to the window, the canvas's gestures through the calls they make — and writes what each
// step did, then quits (0 when every check passed). The profile's workspace.json has two projects: `p1` a git
// repository on main, `p2` a plain folder; `claude` on the login shell's PATH is a fake that writes its argv to
// `<cwd>/.fake-argv`. It checks: N opens the box with the keyboard in it; ⏎ pastes the card (first paragraph the title,
// the rest the body) into `<profile>/tasks.json`; the chosen leader starts as a new worktree session bound to the card
// while the board stays, bound to the card before its worktree is made; a leader whose bind fails is not started and
// leaves no worktree; ⏎ on the card opens its session over the board, whose terminal gets the leader message on its
// command line, and Esc closes it; a card in a folder that is not a git repository is not dispatched and says why on
// the card and in 动态; the box's remembered effort reaches the leader's argv, and 派给主理人… uses the same picks;
// ⇥ adds a sub-card; a drag's place is saved; zoom and ! (fit); the filter; ⌘A, ⌫ and ⌘Z.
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
      /// Types into the new-card box's field, which has the keyboard, and pastes with ⏎.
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

      // (1) The board opens on the profile's tasks.json (none yet) with the workspace's projects.
      _ = await wait(seconds: 10) { store.loaded && tasks.loaded && tasks.projects.count == 2 }
      check(
        "the board opens empty with the workspace's two projects",
        tasks.loaded && tasks.tasks.isEmpty && tasks.projects.map(\.id) == ["p1", "p2"],
        "loaded \(tasks.loaded), cards \(tasks.tasks.count), projects \(tasks.projects.map(\.id))")

      // (2) N: the box, with the keyboard in its field. 高 is the effort remembered for Claude (Figma 146F).
      UserDefaults.standard.set(["claude": "high"], forKey: LeaderModels.effortsKey)
      defer { UserDefaults.standard.removeObject(forKey: LeaderModels.effortsKey) }
      await key(45, "n")
      let boxed = await wait(seconds: 3) { tasks.compose != nil && window.firstResponder is ComposerTextView }
      let focused = window.firstResponder is ComposerTextView
      check(
        "N opens the new-card box and its field takes the keyboard", boxed && focused,
        "box \(tasks.compose != nil), field focused \(focused)")

      // (3) ⏎ pastes: the first paragraph is the title, the rest the body; saved, selected, the box gone.
      // What the leader's start looks like just before and just after it is bound to the card.
      var stages: [String] = []
      TaskBoardModel.leaderProbe = { stage, id in
        let path = store.worktree(of: id)?.path ?? ""
        let made = !path.isEmpty && FileManager.default.fileExists(atPath: path)
        let bound = await tasks.list().contains { $0.sessionId == id }
        stages.append("\(stage == .bind ? "bind" : "bound") card \(bound) folder \(made) record \(!path.isEmpty)")
      }
      let pasted = await paste("修复登录掉线\n刷新后保持登录")
      _ = await wait(seconds: 5) { tasks.tasks.count == 1 }
      let first = tasks.tasks.first
      check(
        "⏎ pastes the card into tasks.json, the first paragraph its title and the rest its body",
        pasted != nil && first?.title == "修复登录掉线" && first?.body == "刷新后保持登录" && first?.projectId == "p1"
          && tasks.selected == Set([first?.id ?? "-"]) && tasks.compose == nil && saved().contains("修复登录掉线"),
        "typed \(pasted ?? "nil"), card \(first.map { "\($0.title) / \($0.body) / \($0.projectId)" } ?? "none"), "
          + "selected \(tasks.selected.sorted()), box \(tasks.compose != nil)")

      // (4) The leader (-taskBoard.leader claude): a new worktree session bound to the card; the board stays.
      let bound = await wait(seconds: 30) { card(first?.id)?.sessionId != nil }
      let sessionId = card(first?.id)?.sessionId
      let session = sessionId.flatMap(store.session)
      let worktree = sessionId.flatMap(store.worktree(of:))
      check(
        "the chosen leader starts as a new worktree session bound to the card, and the board stays",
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
        "the effort remembered in the box (高) reaches the leader's command line",
        effortAt.map { $0 + 1 < argv.count && argv[$0 + 1] == "high" } == true, "argv \(argv)")
      // 派给主理人…: the same remembered model and effort (Redispatch.tsx through `optionsOf`).
      let models = UserDefaults.standard.object(forKey: LeaderModels.key)
      UserDefaults.standard.set(["claude": "opus"], forKey: LeaderModels.key)
      let again = LeaderOptions.remembered(.claude, models: ["opus", "sonnet"])
      let stale = LeaderOptions.remembered(.claude, models: ["sonnet"])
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

      // (7) ⇥ on the selected card: the box under it, the card pasted as its child.
      tasks.selected = Set([first?.id ?? "-"])
      await key(48, "\t")
      let childBox = tasks.compose?.parentId == first?.id
      let typed = await paste("写回归测试")
      _ = await wait(seconds: 5) { tasks.tasks.contains { $0.parentId == first?.id } }
      let child = tasks.tasks.first { $0.parentId == first?.id }
      check(
        "⇥ adds a sub-card under the selected card", childBox && child?.title == "写回归测试",
        "box for \(tasks.compose?.parentId ?? "none"), child \(child?.title ?? "none"), problem \(tasks.problem ?? "none"), responder \(responder()), box after \(tasks.compose != nil), typed \(typed ?? "nil"), overlay \(overview.overlay ?? "none")"
      )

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
      return results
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
