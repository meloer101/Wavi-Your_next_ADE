// Debug builds only: `-WaviModelCheck <out.json>` (with `-WaviProfile <dir>`, which it needs: it writes to that
// profile's workspace.json and starts a terminal in that profile's daemon) checks the window against the workspace from
// inside the app, then quits (0 when every check passed). Run it twice on one profile whose workspace.json has a
// project and no sessions:
// - First run: the sidebar draws the profile's projects; a terminal and a Claude Code session made through the store
//   in the first project's main checkout are saved, are tabs of one worktree row, start in its folder (Claude Code
//   through AgentLaunch inside the login shell) and leave the file when closed; then ⌘N opens 新建会话 with 界面 and
//   任务, and ⌘⏎ on 当前目录 and 终端 adds a session the window shows, whose pane spawns it in the daemon. That
//   session is left running.
// - Second run (the file has that session): it is shown again and its pane attaches to the daemon's process instead of
//   starting another; then it is ended and closed, and leaves the file.
// Keys go to the window (`sendEvent`, the main menu), nothing system-wide; the window need not be in front.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum ModelCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// The sidebar as last drawn: each project's name and its rows' session ids, each row as its worktree shows it now
    /// (read when asked, so drawing the list does not read the shown tabs).
    static var sidebar: [(name: String, rows: [String])] {
      drawn.map { group in (group.name, group.rows.map { shown($0).id }) }
    }
    private static var drawn: [ProjectGroupState] = []
    private static var shown: @MainActor (SessionRowState) -> SessionRowState = { $0 }

    static func noteSidebar(
      _ groups: [ProjectGroupState], shown: @escaping @MainActor (SessionRowState) -> SessionRowState
    )
      -> Int
    {
      drawn = groups
      self.shown = shown
      return groups.count
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviModelCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(store, terminals, profiled: defaults.string(forKey: "WaviProfile") != nil)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ terminals: Terminals, profiled: Bool) async -> [Result] {
      guard profiled, !store.isPreview else {
        return [Result(check: "model", pass: false, detail: "launch with -WaviProfile <dir> and without -WaviPreview")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      for _ in 0..<50 where !store.loaded { await settle() }
      await settle()
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
        return [Result(check: "main window", pass: false, detail: "no main window")]
      }
      let saved = disk()?.projects.map(\.name) ?? []
      let groups = store.shell.groups.map(\.name)
      let drawn = sidebar.map(\.name)
      check(
        "the sidebar draws the projects of the profile's workspace.json",
        store.loaded && !saved.isEmpty && groups == saved && drawn == saved,
        "file \(saved), store \(groups), sidebar \(drawn)")
      guard let project = store.file.projects.first else { return results }
      if let session = store.file.sessions.first {
        await relaunch(store, terminals, project: project, session: session.id, check: check)
      } else {
        await first(store, terminals, window, project: project, check: check)
      }
      return results
    }

    // MARK: First run

    private static func first(
      _ store: WorkspaceStore, _ terminals: Terminals, _ window: NSWindow, project: Project,
      check: (String, Bool, String) -> Void
    ) async {
      let main = store.file.worktrees.first { $0.projectId == project.id && $0.isMain }
      let shell = store.create(
        NewSessionRequest(project: project.id, plan: .current, agent: .shell, ui: nil, task: nil))
      let claude = store.create(
        NewSessionRequest(project: project.id, plan: .current, agent: .agent(.claude), ui: .cli, task: nil))
      await settle()
      await store.flush()
      let file = disk()
      let ids = [shell, claude].compactMap { $0 }
      let worktree = file?.worktrees.first { $0.projectId == project.id && $0.isMain }
      let savedSessions = file?.sessions.filter { ids.contains($0.id) } ?? []
      // Which one is active is the main window's (its panes are saved as `activeSessionId`, P6): `create` alone does not
      // show a session, its callers do (⌘N below checks the shown one).
      check(
        "new sessions are saved in the project's main checkout",
        ids.count == 2 && savedSessions.map(\.id) == ids && savedSessions.allSatisfy { $0.worktreeId == worktree?.id }
          && worktree?.path == project.rootPath && (main == nil || worktree?.id == main?.id)
          && savedSessions.map(\.kind) == [.shell, .agent(.claude)],
        "ids \(ids), saved \(savedSessions.map { "\($0.id) \($0.kind.rawValue) in \($0.worktreeId)" }), "
          + "worktree \(worktree?.path ?? "none"), active \(file?.activeSessionId ?? "none")")
      let row = sidebar.first { $0.name == project.name }?.rows ?? []
      let tabs = store.shell.worktree(of: claude).tabs.map(\.id)
      check(
        "they are one worktree row with two tabs, the row on the newest",
        row == [claude].compactMap { $0 } && tabs == ids, "sidebar row \(row), tabs \(tabs)")

      for id in ids { await store.prepare(id) }
      let shellRequest = shell.flatMap(store.spawnRequest)
      let claudeRequest = claude.flatMap(store.spawnRequest)
      let script = claudeRequest?.args?.last ?? ""
      check(
        "they start in the worktree's folder inside the login shell, Claude Code through AgentLaunch with its hooks",
        shellRequest?.command == loginShell && shellRequest?.args == ["-l"] && shellRequest?.cwd == project.rootPath
          && claudeRequest?.command == loginShell && claudeRequest?.args?.first == "-l"
          && script.contains("command -v claude") && script.contains("'claude'") && claudeRequest?.agent == "claude"
          && claudeRequest?.cwd == project.rootPath && claudeRequest?.env?["TR_SESSION_ID"] == claude
          && script.contains("--settings") && shellRequest?.env?["TR_SESSION_ID"] == shell,
        "terminal \(shellRequest.map { "\($0.command ?? "") \($0.args ?? []) in \($0.cwd)" } ?? "none"), "
          + "claude \(claudeRequest.map { "\($0.command ?? "") in \($0.cwd), hooks \($0.env?["TR_SESSION_ID"] ?? "none")" } ?? "none")"
      )

      store.remove(ids)
      await settle()
      await store.flush()
      let left = disk()?.sessions.map(\.id) ?? ["unreadable"]
      let rowsAfter = sidebar.first { $0.name == project.name }?.rows ?? ["missing"]
      check(
        "closed sessions leave the file and the sidebar", left.allSatisfy { !ids.contains($0) } && rowsAfter.isEmpty,
        "file sessions \(left), sidebar rows \(rowsAfter)")

      // 新建会话 from the menu, as ⌘N.
      NewSessionCheck.form = nil
      if let event = key(window, code: 45, "n", [.command], type: .keyDown) {
        _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
      }
      try? await Task.sleep(for: .milliseconds(900))
      guard let sheet = window.attachedSheet, let form = NewSessionCheck.form else {
        check("⌘N opens 新建会话", false, "sheet \(window.attachedSheet != nil)")
        return
      }
      // 界面 since GUI sessions run (GuiSessions); 任务 for an agent (PRD v1.327 ①).
      let task = find(sheet.contentView, "newSession.task")
      let ui = find(sheet.contentView, "newSession.ui")
      // 新 worktree is WorktreeCheck's: this run stays in the main checkout.
      form.workdirChoice = .current
      await settle()
      check(
        "新建会话 offers 界面 and 任务; 当前目录 is a choice",
        ui && task && find(sheet.contentView, "newSession.workdir") && form.plan == .current
          && find(sheet.contentView, "newSession.agent"),
        "界面 \(ui), 任务 \(task), plan \(String(describing: form.plan))")
      pick(sheet, "newSession.agent", AgentKind.shell.rawValue)
      await settle()
      press(sheet, code: 36, "\r", [.command])
      for _ in 0..<10 where window.attachedSheet != nil { await settle() }
      // Saved for the second run, which finds it there.
      await store.flush()
      let made = disk()?.sessions.last
      let shown = store.activeSession
      check(
        "⌘⏎ adds the terminal to the workspace and shows it",
        window.attachedSheet == nil && made?.kind == .shell && made?.id == shown && store.isCLI(shown ?? "")
          && sidebar.first { $0.name == project.name }?.rows == [shown].compactMap { $0 },
        "sheet open \(window.attachedSheet != nil), saved \(made.map { "\($0.id) \($0.kind.rawValue)" } ?? "none"), "
          + "shown \(shown ?? "none")")
      guard let id = shown else { return }
      let state = await terminalState(terminals, id) { if case .running = $0 { true } else { false } }
      check(
        "its pane spawns it in the daemon", state.map { if case .running = $0 { true } else { false } } ?? false,
        "state \(state.map { "\($0)" } ?? "no daemon")")
    }

    // MARK: Second run

    private static func relaunch(
      _ store: WorkspaceStore, _ terminals: Terminals, project: Project, session id: String,
      check: (String, Bool, String) -> Void
    ) async {
      let state = await terminalState(terminals, id) { if case .running = $0 { true } else { false } }
      let running: Bool = state.map { if case .running = $0 { true } else { false } } ?? false
      check(
        "a relaunch shows the saved session and attaches to its process",
        store.activeSession == id && terminals.isHeld(id) && running,
        "active \(store.activeSession ?? "none"), held \(terminals.isHeld(id)), state \(state.map { "\($0)" } ?? "none")"
      )
      guard case .ready(let daemon) = terminals.phase else { return }
      daemon.terminal(id).kill()
      let ended = await terminalState(terminals, id) { if case .exited = $0 { true } else { false } }
      store.remove([id])
      await settle()
      await store.flush()
      check(
        "ended and closed, it leaves the file and the sidebar",
        ended.map { if case .exited = $0 { true } else { false } } ?? false
          && disk()?.sessions.isEmpty == true && sidebar.first { $0.name == project.name }?.rows.isEmpty == true,
        "state \(ended.map { "\($0)" } ?? "none"), file sessions \(disk()?.sessions.map(\.id) ?? ["unreadable"])")
    }

    // MARK: Helpers

    private static var loginShell: String {
      AppEnvironment.current()["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(300)) }

    private static func disk() -> WorkspaceFile? {
      let path = (AppProfile.dir as NSString).appendingPathComponent(WorkspaceImport.workspaceName)
      return (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(OrderedJSON.parse).flatMap {
        WorkspaceFile.sanitize($0, now: 0)
      }
    }

    /// The session's terminal state once `done` says so, or its last state after 10 s; nil without a daemon. The
    /// terminal is taken once: the daemon's router lets go of it when its process ends.
    private static func terminalState(
      _ terminals: Terminals, _ id: String, until done: (DaemonTerminal.State) -> Bool
    ) async -> DaemonTerminal.State? {
      var terminal: DaemonTerminal?
      for _ in 0..<34 {
        if terminal == nil, case .ready(let daemon) = terminals.phase { terminal = daemon.terminal(id) }
        if let state = terminal?.state, done(state) { return state }
        await settle()
      }
      return terminal?.state
    }

    private static func find(_ view: NSView?, _ id: String) -> Bool {
      guard let view else { return false }
      if view.identifier?.rawValue == id { return true }
      return view.subviews.contains { find($0, id) }
    }

    private static func popUp(_ view: NSView?, _ id: String) -> NSPopUpButton? {
      guard let view else { return nil }
      if let button = view as? NSPopUpButton, button.identifier?.rawValue == id { return button }
      return view.subviews.lazy.compactMap { popUp($0, id) }.first
    }

    /// A menu pick, as the pop-up does it: select the item, send the action.
    private static func pick(_ sheet: NSWindow, _ id: String, _ item: String) {
      guard let button = popUp(sheet.contentView, id) else { return }
      let index = button.indexOfItem(withRepresentedObject: item)
      guard index >= 0 else { return }
      button.selectItem(at: index)
      button.sendAction(button.action, to: button.target)
    }

    private static func key(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [],
      type: NSEvent.EventType
    ) -> NSEvent? {
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }

    private static func press(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []
    ) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = key(window, code: code, characters, modifiers, type: type) { window.sendEvent(event) }
      }
    }
  }
#endif
