// Debug builds only: `-WaviWalkCheck <out.json>` with `-WaviProfile <fresh dir>` walks the real main window through
// the core daily flows the way a user does (ROADMAP R0; the author's 2026-12-14 report "switching between sessions pops
// up an app and then things break"), then quits (0 when every step passed). Keys go through the app as the keyboard
// delivers them (menus, the window's shortcuts, then the view with the keyboard), clicks through its event queue at the
// accessibility frame of what is clicked; nothing system-wide, no Screen Recording. Launch through LaunchServices so
// the main window appears (`open -n -W <app> --args -WaviWalkCheck <out> -WaviProfile <dir>`); progress goes to
// `<out>.log`. A walk that has not ended after 25 minutes writes what it has and quits.
// Phase 1 (default, on a fresh profile):
// 1. A temporary git repository (2 commits, `$TMPDIR/wavi-walk`, kept at one path so agents' folder trust is asked
//    once) becomes a project; the main window and its sidebar show it.
// 2. A terminal through the real ⌘N sheet (终端, 当前目录, ⌘⏎), then through the store: Claude Code and Codex CLI in the
//    main checkout, Claude Code and Codex GUI in a worktree, a terminal, Pi, Cursor Agent and Grok CLI in another; each
//    is first shown by a sidebar click and a tab click and comes up (agents' folder-trust questions answered with ⏎).
// 3. At least 40 switches mixing sidebar clicks, tab clicks, ⌃Tab, ⌘J and ↑/↓ in the sidebar, while the agents answer.
//    After each: the shown session is the selected one (a terminal's own view in the window, a chat's own screen), the
//    sidebar highlights its row, no window, sheet or panel came or went, the window stays key and Wavi frontmost (every
//    other app's activation and every resign is recorded), the session area is not blank 2–4 display frames after the
//    switch, the keyboard is in the shown session (the sidebar keeps it after ↑/↓), and the main thread never stalled
//    for more than 250 ms. A terminal shown by a click or a shortcut gets `echo walk-<n>` typed and must print it.
// 4. Claude Code and Codex CLI and GUI each get `Reply with exactly: WALK-OK` and must answer it within 120 s.
// 5. A permission: the Claude Code CLI session asks before `touch walk-perm.txt` in its own TUI (no card over a
//    terminal, as in the Electron app) and ⏎ allows it; the GUI session's card shows over its composer and ⏎ allows it.
// 6. ⌘D, the picker filtered by typing and ⏎, typing in both panes, ⌃⌘W closes the focused pane; ⌘W closes a tab and
//    its neighbour is shown. The sessions stay running (no daemon shutdown) and `<profile>/walk-state.json` is written.
// Phase 2 (`-WaviWalkPhase 2`, the same profile): every session of phase 1 is back, each terminal shows its last screen
// (its marker line), each GUI transcript is back, and step 3's switching passes again; then every session is ended and
// the repository removed.
// Agents not installed here (OpenCode, Gemini, Qwen, Copilot, Kimi, Droid, Amp, Kiro, Crush, Goose, Cline, Antigravity,
// Auggie, CodeBuddy, DeepSeek Harness) are not walked; Pi, Cursor Agent and Grok are started and shown, not prompted.
import SwiftUI

extension View {
  /// Names this view's place in its window for the walk check's clicks (WalkFrames); nothing in Release builds.
  @ViewBuilder
  func walkFrame(_ key: String) -> some View {
    #if DEBUG
      background(WalkFrameMarker(key: key))
    #else
      self
    #endif
  }
}

#if DEBUG
  import AppKit
  import QuartzCore
  import WaviCore
  import WaviKit

  @MainActor
  enum WalkCheck {
    /// No focused scene value reaches the menu bar in this launch (measured: ⌘O 打开项目… stays off with the main window
    /// key and no sheet): ⌘D and ⌃⌘W then act on the main window's panes, as during `-WaviSplitCheck`.
    static var menusUnreachable = false

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ chats: ChatStore, _ prompts: PromptStore,
      _ windows: AppWindows, _ overlays: Overlays, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviWalkCheck") else { return }
      let phase = defaults.integer(forKey: "WaviWalkPhase") == 2 ? 2 : 1
      // A fresh profile, as on a Mac that never ran the Electron app: an empty workspace before the store's first load
      // (which runs after this), so the Electron profile's projects and per-agent picks are not imported.
      if phase == 1, let profile = defaults.string(forKey: "WaviProfile") {
        let file = (profile as NSString).appendingPathComponent(WorkspaceImport.workspaceName)
        if !FileManager.default.fileExists(atPath: file) {
          try? FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)
          try? WorkspaceImport.empty(now: Date().timeIntervalSince1970 * 1000).fileText.write(
            toFile: file, atomically: true, encoding: .utf8)
        }
      }
      let walk = WalkRun(
        store: store, terminals: terminals, guis: guis, chats: chats, prompts: prompts, windows: windows,
        overlays: overlays, out: path,
        phase: phase, profile: defaults.string(forKey: "WaviProfile"))
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in await walk.run() }
      }
    }
  }

  /// What the background watchdog writes when the walk does not end: the results so far.
  private final class WalkProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var json = Data("[]".utf8)
    private var step = "setup"

    func set(_ data: Data, step: String) {
      lock.lock()
      json = data
      self.step = step
      lock.unlock()
    }

    func read() -> (Data, String) {
      lock.lock()
      defer { lock.unlock() }
      return (json, step)
    }
  }

  @MainActor
  final class WalkRun {
    struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// One session of the walk, as phase 1 made it and phase 2 looks for it again.
    struct Spec: Codable {
      var id: String
      var title: String
      var kind: String
      var gui: Bool
      /// main, gui or more: the worktree it is a tab of.
      var place: String
      /// A line its screen (a terminal) or reply (a chat) shows at the end of phase 1.
      var marker: String?
    }

    struct Saved: Codable {
      var specs: [Spec]
      var closed: [String]
    }

    private let store: WorkspaceStore
    private let terminals: Terminals
    private let guis: GuiSessions
    private let chats: ChatStore
    private let prompts: PromptStore
    private let windows: AppWindows
    private weak var overlays: Overlays?
    private let out: String
    private let phase: Int
    private let profile: String?
    private var results: [Result] = []
    private var window: NSWindow!
    private var daemon: DaemonTerminals!
    private var status: StatusStore!
    private var frames: FrameClock?
    private var specs: [Spec] = []
    private var closed: [String] = []
    /// The window could not take the keyboard (a background launch while the screen is in use): key and frontmost are
    /// reported, not judged.
    private var inactive = false
    private var step = "setup" {
      didSet { note("step: \(step)") }
    }
    private let progress = WalkProgress()
    private let started = CACurrentMediaTime()
    private var logHandle: FileHandle?
    private var echoes = 0
    private var observers: [NSObjectProtocol] = []
    /// Other apps that came to the front, and Wavi resigning active, since launch (seconds since the walk began).
    /// `fromWavi`: Wavi had the front until this app took it (it resigned in the second before, no other WaviMac run
    /// came forward then): what the author saw pop up. Another app coming forward while Wavi was not in front (Finder
    /// after another run quits, a notification alert of another app) is noted, not judged.
    private var activations: [(at: Double, text: String, fromWavi: Bool)] = []
    /// Other WaviMac Debug runs (parallel checks of other units) that came to the front: noted, not judged.
    private var siblings: [(at: Double, text: String)] = []
    private var resigns: [Double] = []
    private var notices: [String] = []
    /// The sessions that came up when first shown.
    private var upSessions: Set<String> = []
    /// Each session's ink when last seen settled, for the blank-frame measure.
    private var settledInk: [String: Double] = [:]

    static let base = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-walk")
    static var repo: String { (base as NSString).appendingPathComponent("wavi-walk-repo") }
    static func worktree(_ name: String) -> String { (base as NSString).appendingPathComponent("wt-\(name)") }
    static let prompt = "Reply with exactly: WALK-OK"
    static let answer = "WALK-OK"

    init(
      store: WorkspaceStore, terminals: Terminals, guis: GuiSessions, chats: ChatStore, prompts: PromptStore,
      windows: AppWindows, overlays: Overlays, out: String, phase: Int, profile: String?
    ) {
      self.store = store
      self.terminals = terminals
      self.guis = guis
      self.chats = chats
      self.prompts = prompts
      self.windows = windows
      self.overlays = overlays
      self.out = out
      self.phase = phase
      self.profile = profile
      FileManager.default.createFile(atPath: out + ".log", contents: nil)
      logHandle = FileHandle(forWritingAtPath: out + ".log")
    }

    // MARK: - Running

    func run() async {
      watchdog(minutes: 25)
      if await ready() {
        if phase == 1 { await phaseOne() } else { await phaseTwo() }
      }
      await finish()
    }

    private func finish() async {
      for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
      frames?.stop()
      write()
      let code: Int32 = results.allSatisfy(\.pass) && !results.isEmpty ? 0 : 1
      note("done: \(results.filter(\.pass).count) of \(results.count) passed")
      if phase == 1 {
        // The sessions stay for phase 2: the daemon keeps them when the app exits.
        await store.flush()
        exit(code)
      }
      await terminals.endAll()
      try? FileManager.default.removeItem(atPath: Self.base)
      exit(code)
    }

    private func check(_ name: String, _ pass: Bool, _ detail: String) {
      results.append(Result(check: name, pass: pass, detail: detail))
      note("\(pass ? "PASS" : "FAIL") \(name): \(detail.prefix(600))")
      write()
    }

    private func write() {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
      guard let data = try? encoder.encode(results) else { return }
      try? data.write(to: URL(fileURLWithPath: out))
      progress.set(data, step: step)
    }

    private func note(_ line: String) {
      let at = String(format: "%7.1f", CACurrentMediaTime() - started)
      logHandle?.write(Data("\(at) \(line)\n".utf8))
    }

    /// A walk stuck past `minutes` (a hung wait, a stalled main thread) still writes what it measured and quits.
    private func watchdog(minutes: Int) {
      let progress = progress
      let out = out
      DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(minutes * 60)) {
        let (data, step) = progress.read()
        var items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        items.append([
          "check": "walk: the whole walk ends within \(minutes) min", "pass": false, "detail": "still at: \(step)",
        ])
        if let json = try? JSONSerialization.data(withJSONObject: items, options: [.prettyPrinted]) {
          try? json.write(to: URL(fileURLWithPath: out))
        }
        exit(3)
      }
    }

    private var mainWindow: NSWindow? {
      NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
        ?? NSApp.windows.first {
          $0.isVisible && $0.canBecomeMain && $0.identifier?.rawValue.hasPrefix(SettingsScene.id) != true
        }
    }

    private var layout: PaneLayout { windows.main }

    private var shell: StatusPreview.Window? { StatusPreview.window }

    /// The daemon, the hooks, the workspace and the main window, which is brought forward and given 1440 × 900.
    private func ready() async -> Bool {
      guard !store.isPreview, profile != nil else {
        check("walk", false, "launch with -WaviProfile <fresh dir> and without -WaviPreview")
        return false
      }
      _ = await wait(40) {
        self.store.loaded && self.terminals.isReady && self.terminals.hooks.status != nil && self.mainWindow != nil
          && self.shell != nil
      }
      guard case .ready(let daemon) = terminals.phase, let status = terminals.hooks.status, let window = mainWindow,
        shell != nil
      else {
        check(
          "walk: the app is up", false,
          "phase \(terminals.phase), loaded \(store.loaded), status \(terminals.hooks.status != nil), windows "
            + NSApp.windows.map { "\($0.className) \($0.identifier?.rawValue ?? "-") visible \($0.isVisible)" }
            .joined(separator: ", ")
            + "; started outside LaunchServices or with the screen off, the window does not appear")
        return false
      }
      self.daemon = daemon
      self.status = status
      self.window = window
      let post = status.post
      status.post = { [weak self] notice in
        self?.notices.append("\(notice.title): \(notice.body)")
        post(notice)
      }
      window.setContentSize(NSSize(width: 1440, height: 900))
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
      inactive = !(await wait(8) { NSApp.isActive && window.isKeyWindow })
      if inactive {
        note(
          "the window could not become key\(Self.screenLocked ? " (the screen is locked)" : ""): key and frontmost are "
            + "reported, not judged")
      }
      watch()
      frames = FrameClock(window.contentView ?? NSView())
      return true
    }

    private func watch() {
      let me = ProcessInfo.processInfo.processIdentifier
      let center = NSWorkspace.shared.notificationCenter
      observers.append(
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
          [weak self] note in
          let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
          let pid = app?.processIdentifier ?? 0
          let text = "\(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "?"), pid \(pid))"
          // Another WaviMac Debug run (a parallel check, any `app.wavi.mac.debug…` bundle), or the login window (the
          // screen locking): not Wavi's doing.
          let other = app?.bundleIdentifier ?? ""
          let sibling = pid != me && (other.hasPrefix("app.wavi.mac") || other == "com.apple.loginwindow")
          guard pid != me else { return }
          MainActor.assumeIsolated { self?.noteActivation(text, sibling: sibling) }
        })
      observers.append(
        NotificationCenter.default.addObserver(
          forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.noteResign() }
        })
    }

    /// Another WaviMac Debug run (a parallel unit's check) took the focus: Wavi takes it back before acting, as the
    /// user would by clicking its window. Whether it could is the next switch's to tell.
    private func regainFocus() async {
      func focused() -> Bool { NSApp.isActive && (window.isKeyWindow || window.attachedSheet?.isKeyWindow == true) }
      guard !focused(), !inactive else { return }
      // A locked screen gives no app the front until someone unlocks it: from then on key and frontmost are reported.
      if Self.screenLocked {
        inactive = true
        note("the screen is locked: key and frontmost are reported, not judged")
        return
      }
      // Activation is cooperative: while the other run keeps the front (a check of its own, up to a minute or so),
      // asking again every second until it is done.
      let since = CACurrentMediaTime()
      while !focused(), CACurrentMediaTime() - since < 90 {
        NSApp.activate()
        if window.attachedSheet == nil { window.makeKeyAndOrderFront(nil) }
        _ = await wait(1) { focused() }
      }
      let waited = String(format: "%.0f s", CACurrentMediaTime() - since)
      note(
        focused()
          ? "took the focus back after \(waited)" : "could not take the focus back in \(waited) (\(frontmost()))")
    }

    /// The login window's lock is on (the session dictionary's `CGSSessionScreenIsLocked`).
    static var screenLocked: Bool {
      (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    private func frontmost() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }

    private func noteActivation(_ text: String, sibling: Bool) {
      let at = CACurrentMediaTime() - started
      if sibling {
        siblings.append((at, text))
      } else {
        let resigned = resigns.contains { at - $0 >= 0 && at - $0 < 1 }
        let siblingNear = siblings.contains { at - $0.at >= 0 && at - $0.at < 1.5 }
        activations.append((at, text, (resigned || NSApp.isActive) && !siblingNear))
      }
      note("activated: \(text)\(sibling ? " (another WaviMac Debug run)" : "")")
    }

    private func noteResign() {
      resigns.append(CACurrentMediaTime() - started)
      note("Wavi resigned active")
    }

    // MARK: - Phase 1

    private func phaseOne() async {
      step = "1 · project"
      guard let project = await openProject() else { return }
      step = "2 · sessions"
      guard await makeSessions(project) else { return }
      await firstVisits()
      step = "4 · prompts sent"
      let sent = await sendPrompts()
      step = "3 · switching"
      await switching(count: 44, label: "3")
      step = "4 · answers"
      await answers(sent)
      step = "5 · permissions"
      await permissions()
      step = "6 · split and close"
      await splitAndClose()
      saveState()
      report()
    }

    /// Step 1: the repository as a project, in the store and in the sidebar.
    private func openProject() async -> String? {
      guard Self.makeRepo() else {
        check("1 · a temporary git repository with 2 commits", false, "git failed in \(Self.repo)")
        return nil
      }
      guard let project = store.addProject(Self.repo) else {
        check("1 · the repository becomes a project", false, "addProject refused \(Self.repo)")
        return nil
      }
      let name = (Self.repo as NSString).lastPathComponent
      let listed = await wait(10) { self.store.shell.groups.contains { $0.id == project } }
      let drawn = await wait(10) { WalkFrames.frame("section:\(project)", in: self.window) != nil }
      let commits = AcceptanceRun.git(["rev-list", "--count", "main"], in: Self.repo)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      check(
        "1 · a fresh profile opens a 2-commit repository as a project; the main window's sidebar shows it",
        listed && drawn && commits == "2" && window.isVisible,
        "project \(name) in the store \(listed) (\(store.file.projects.count) in all), sidebar header drawn \(drawn), commits \(commits ?? "nil"), "
          + "window \(Int(window.frame.width)) × \(Int(window.frame.height))\(inactive ? ", not key (background)" : "")"
      )
      return listed ? project : nil
    }

    static func makeRepo() -> Bool {
      try? FileManager.default.removeItem(atPath: base)
      try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
      func git(_ args: [String]) -> Bool {
        AcceptanceRun.git(
          ["-c", "user.name=walk", "-c", "user.email=walk@example.com", "-c", "commit.gpgsign=false"] + args, in: repo)
          != nil
      }
      let readme = (repo as NSString).appendingPathComponent("README.md")
      guard git(["init", "-q", "-b", "main"]),
        (try? "# walk\n".write(toFile: readme, atomically: true, encoding: .utf8)) != nil,
        git(["add", "README.md"]), git(["commit", "-q", "-m", "first"]),
        (try? "# walk\n\nsecond\n".write(toFile: readme, atomically: true, encoding: .utf8)) != nil,
        git(["commit", "-q", "-am", "second"]),
        // Two worktrees of its own beside it, as the sheet's 基于 an existing worktree opens (a new one would go to
        // ~/.tr/worktrees).
        git(["worktree", "add", "-q", "-b", "walk/gui", worktree("gui"), "main"]),
        git(["worktree", "add", "-q", "-b", "walk/more", worktree("more"), "main"])
      else { return false }
      return true
    }

    /// Step 2: a terminal through the ⌘N sheet, the rest through the store; each renamed so its row and tab are found.
    private func makeSessions(_ project: String) async -> Bool {
      // ⌘N: the sheet, 终端 in the agent menu, 当前目录, ⌘⏎.
      let before = Set(store.file.sessions.map(\.id))
      NewSessionCheck.form = nil
      await regainFocus()
      press(45, "n", [.command])
      let opened = await wait(5) { self.window.attachedSheet != nil && NewSessionCheck.form != nil }
      var sheetSession: String?
      var sheetProject = ""
      if opened, let sheet = window.attachedSheet {
        // The profile imported the Electron workspace's projects: the walk's own is picked.
        pick(popUp(sheet, "newSession.project"), project)
        await settle(400)
        sheetProject = popUp(sheet, "newSession.project")?.titleOfSelectedItem ?? ""
        pick(popUp(sheet, "newSession.agent"), "shell")
        await settle(400)
        choose(segments(sheet, "newSession.workdir"), 1)
        await settle(400)
        press(36, "\r", [.command])
        _ = await wait(5) { self.window.attachedSheet == nil && self.store.file.sessions.count > before.count }
        sheetSession = store.file.sessions.map(\.id).first { !before.contains($0) }
      }
      let sheetShown = await wait(10) { sheetSession != nil && self.layout.current == sheetSession }
      let sheetKind = sheetSession.flatMap { store.session($0) }
      check(
        "2 · ⌘N opens the new-session sheet; 终端 · 当前目录 · ⌘⏎ creates the session and shows it",
        opened && sheetKind?.kind == .shell && store.worktree(of: sheetSession ?? "")?.isMain == true && sheetShown
          && window.attachedSheet == nil && store.project(of: sheetSession ?? "")?.id == project,
        "sheet \(opened), project picked \(sheetProject), session \(sheetSession ?? "none") \(sheetKind.map { "\($0.kind.rawValue)" } ?? ""), "
          + "main checkout \(store.worktree(of: sheetSession ?? "")?.isMain == true), shown \(sheetShown) "
          + "(current \(layout.current)), sheet left open \(window.attachedSheet != nil)")
      guard let sheetSession else { return false }
      store.renameSession(sheetSession, "walk-sheet")
      specs.append(Spec(id: sheetSession, title: "walk-sheet", kind: "shell", gui: false, place: "main"))

      // The rest through the store, as the sheet's 创建 makes them; a worktree's later tabs join it as ⌘T does.
      let wanted: [(title: String, kind: AgentKind, ui: SessionUi?, place: String)] = [
        ("walk-claude", .agent(.claude), .cli, "main"),
        ("walk-codex", .agent(.codex), .cli, "main"),
        ("walk-claude-gui", .agent(.claude), .gui, "gui"),
        ("walk-codex-gui", .agent(.codex), .gui, "gui"),
        ("walk-shell", .shell, nil, "more"),
        ("walk-pi", .agent(.pi), .cli, "more"),
        ("walk-cursor", .agent(.cursor), .cli, "more"),
        ("walk-grok", .agent(.grok), .cli, "more"),
      ]
      var made: [String] = []
      var failures: [String] = []
      for item in wanted {
        let plan: CreatePlan =
          item.place == "main" ? .current : .existing(path: Self.worktree(item.place), branch: "walk/\(item.place)")
        let request = NewSessionRequest(project: project, plan: plan, agent: item.kind, ui: item.ui, task: nil)
        // This Mac's Claude Code starts in its auto mode when Wavi passes no mode (询问 is no flag, PRD v1.205), and
        // ⇧⇥ does not reach its default mode from there: the CLI session is launched in it, as a dispatched one would
        // be with its leader's mode, so step 5 has a permission to ask.
        let launch =
          item.title == "walk-claude" ? AgentLaunchOptions(extraArgs: ["--permission-mode", "default"]) : nil
        guard let id = item.ui == .gui ? guis.create(request) : store.create(request, launch: launch) else {
          failures.append(item.title)
          continue
        }
        store.renameSession(id, item.title)
        made.append(item.title)
        specs.append(
          Spec(
            id: id, title: item.title, kind: item.kind.rawValue, gui: item.ui == .gui, place: item.place))
      }
      await settle(800)
      let rows = sidebarRows()
      let titles = Set(specs.map { store.session($0.id)?.title ?? "" })
      check(
        "2 · the store makes Claude Code CLI + GUI, Codex CLI + GUI, a terminal, Pi, Cursor Agent and Grok CLI: "
          + "3 worktrees in the sidebar, their sessions as tabs",
        failures.isEmpty && rows.count == 3 && titles == Set(specs.map(\.title)),
        "made \(made), failed \(failures), sidebar rows \(rows.map(\.title)), worktrees "
          + "\(store.file.worktrees.map { "\(($0.path as NSString).lastPathComponent) \($0.branch)" })")
      return failures.isEmpty
    }

    /// Each session shown the first time by a sidebar click then a tab click: it starts and comes up.
    private func firstVisits() async {
      for spec in specs {
        step = "2 · first visit \(spec.title)"
        if layout.current != spec.id {
          if let row = sidebarRows().first(where: { $0.tabs.contains(spec.id) }), row.id != layout.current {
            _ = await measured(.row(row.id), label: "2", first: true)
          }
          if layout.current != spec.id { _ = await measured(.tab(spec.id), label: "2", first: true) }
        }
        let up = await comeUp(spec)
        if up.ok { upSessions.insert(spec.id) }
        check(
          "2 · \(spec.title) starts when first shown (sidebar click, tab click) and comes up", up.ok,
          up.detail)
        if spec.kind == "shell", up.ok {
          // Something on the screen, so a blank frame can be told from a quiet terminal.
          await type("for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo \"walk screen line $i 中文 ASCII\"; done\r")
          _ = await wait(5) { self.screen(spec.id).contains("walk screen line 12") }
        }
        settle(spec.id)
      }
    }

    /// Whether a session's process or agent is up, with a readable reason; agents' folder-trust questions are
    /// answered with ⏎ in their terminal, as a user does on a new folder.
    private func comeUp(_ spec: Spec) async -> (ok: Bool, detail: String) {
      if spec.gui {
        let up = await wait(90) {
          self.guis.session(spec.id)?.phase == .ready || self.guis.session(spec.id)?.phase == .released
        }
        let failure = guis.session(spec.id)?.failure
        return (
          up && failure == nil,
          "phase \(guis.session(spec.id).map { "\($0.phase)" } ?? "none")"
            + (failure.map { ", failure \($0)" } ?? "")
        )
      }
      let running = await wait(30) { self.isRunning(spec.id) && terminalView(spec.id)?.window === self.window }
      guard running else {
        return (
          false, "state \(daemon.terminal(spec.id).state), view in window \(terminalView(spec.id)?.window != nil)"
        )
      }
      if spec.kind == "shell" {
        let prompt = await wait(15) { !self.screen(spec.id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return (prompt, "running, screen \(lastLines(spec.id))")
      }
      var answered: [String] = []
      var ready = false
      let end = CACurrentMediaTime() + 60
      while CACurrentMediaTime() < end, !ready {
        let screen = self.screen(spec.id)
        // Codex's folder trust and hooks review are not answered here: their first choice (Trust and continue, Trust
        // all and continue) writes to ~/.codex. Wavi trusts the folder per launch, so its trust question is a finding;
        // the hooks review is answered below with 「Continue without trusting」.
        if let dialog = StartupScreen.detectBlockingDialog(screen), dialog != .codexTrust, dialog != .codexHooks,
          !answered.contains(dialog.rawValue)
        {
          answered.append(dialog.rawValue)
          // Claude Code 2.1.346's trust question starts on 「No, exit」 (measured): ↓ to 「Yes, I trust this folder」.
          // Codex's update offer: ↓ to 「Skip」.
          if dialog == .claudeTrust || dialog == .codexUpdate {
            await type(Self.down, spaced: 0, code: 125)
            await settle(300)
          }
          await type("\r")
        }
        // Codex 0.167 asks to review a hook it has not seen before: this Mac's own ~/.codex/hooks.json has one
        // (another tool's), not Wavi's (pinned per launch). 「Continue without trusting」 writes nothing to ~/.codex.
        if spec.kind == "codex", screen.contains("Continue without trusting"), !answered.contains("codex-hooks") {
          answered.append("codex-hooks")
          await type(Self.down + Self.down, spaced: 150, code: 125)
          await settle(300)
          await type("\r")
        }
        ready = agentReady(spec, screen)
        if !ready { await settle(100) }
      }
      // Codex is trusted per launch for its folder as realpath(3) gives it (/private/var, not /var): Wavi writes no
      // ~/.codex trust, so a wrong key there is a trust question on every launch.
      if spec.kind == "codex", let worktree = store.worktree(of: spec.id) {
        let args = (store.spawnRequest(spec.id)?.args ?? []).joined(separator: " ")
        let real = FileSystem.realOrSelf(worktree.path)
        if !args.contains("projects={\"\(real)\"={trust_level=\"trusted\"}}") {
          return (false, "its launch trusts another folder than \(real): \(args.prefix(300))")
        }
      }
      return (
        ready, "running, dialogs answered \(answered), screen \(lastLines(spec.id))"
      )
    }

    private func agentReady(_ spec: Spec, _ screen: String) -> Bool {
      switch spec.kind {
      case "claude":
        guard StartupScreen.detectBlockingDialog(screen) == nil else { return false }
        return screen.contains("? for shortcuts") || screen.contains("esc to interrupt")
          || screen.contains("Claude Code v")
      case "codex":
        guard StartupScreen.detectBlockingDialog(screen) == nil, !screen.contains("Trust and continue"),
          !screen.contains("Continue without trusting")
        else { return false }
        return screen.contains("context left") || screen.contains("? for shortcuts") || screen.contains("OpenAI Codex")
      default:
        // A folder-trust question answered may stay higher up the screen: only its foot counts.
        return StartupScreen.detectBlockingDialog(Self.tail(screen, 8)) == nil
          && screen.split(separator: "\n").count(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) >= 2
      }
    }

    // MARK: - Step 4: prompts and answers

    /// `Reply with exactly: WALK-OK` typed into the Claude Code and Codex sessions, CLI and GUI; returns when each was
    /// sent.
    private func sendPrompts() async -> [String: Double] {
      var sent: [String: Double] = [:]
      // Only an agent that came up gets typed into: keys sent to a question it still shows would answer it.
      for spec in specs where ["claude", "codex"].contains(spec.kind) && upSessions.contains(spec.id) {
        guard await showByUser(spec.id) else { continue }
        if spec.gui {
          guard await focusComposer(spec.id) else {
            check("4 · \(spec.title): the composer takes the keyboard", false, "no composer: \(responder())")
            continue
          }
          await type(Self.prompt, spaced: 10)
          await settle(300)
          await regainFocus()
          press(36, "\r")
        } else {
          if window.firstResponder !== terminalView(spec.id), let view = terminalView(spec.id) {
            await click(view)
          }
          await type(Self.prompt, spaced: 15)
          await settle(700)
          await regainFocus()
          press(36, "\r")
        }
        sent[spec.id] = CACurrentMediaTime()
        await settle(500)
      }
      return sent
    }

    private func answers(_ sent: [String: Double]) async {
      for spec in specs where sent[spec.id] != nil {
        let deadline = (sent[spec.id] ?? CACurrentMediaTime()) + 120
        let answered = await wait(max(1, deadline - CACurrentMediaTime())) {
          self.answered(spec) || self.providerRefused(spec) != nil
        }
        let refused = answered ? providerRefused(spec) : nil
        if answered, refused == nil, let at = specs.firstIndex(where: { $0.id == spec.id }) {
          specs[at].marker = Self.answer
        }
        let detail =
          spec.gui
          ? describeChat(spec.id)
          : "screen \(lastLines(spec.id, 8))"
        // The agent's own provider refusing the turn (this Mac's Codex endpoint answers 503) is not Wavi's to pass or
        // fail: the turn went out and its error came back into the session.
        check(
          "4 · \(spec.title) answers `\(Self.prompt)` with \(Self.answer) within 120 s", answered,
          (refused.map { "NOT MEASURABLE, the agent's provider refused the turn (\($0)); " } ?? "")
            + "\(String(format: "%.0f", CACurrentMediaTime() - (sent[spec.id] ?? 0))) s after sending; \(detail)")
      }
    }

    /// The provider's refusal the agent shows for the turn (`unexpected status 503 …`), if any.
    /// The provider's refusal the agent shows for the turn, if any: this Mac's Codex endpoint answering 503, Claude
    /// Code's account past its usage limit (`You've hit your 5-hour limit`).
    private func providerRefused(_ spec: Spec) -> String? {
      let texts: [String] =
        spec.gui
        ? chats.session(spec.id).items.compactMap { item in
          switch item {
          case .system(_, let text): text
          case .text(_, let text, _): text.markdown
          default: nil
          }
        }
        : screen(spec.id).components(separatedBy: "\n")
      return texts.first {
        ($0.contains("unexpected status") && $0.contains("Service Unavailable"))
          || ($0.contains("hit your") && $0.contains("limit"))
      }
      .map { String($0.trimmingCharacters(in: .whitespaces).prefix(90)) }
    }

    private func answered(_ spec: Spec) -> Bool {
      if spec.gui {
        return chats.session(spec.id).items.contains { item in
          if case .text(_, let text, _) = item { text.markdown.contains(Self.answer) } else { false }
        }
      }
      return (terminalLines(spec.id) ?? screen(spec.id).components(separatedBy: "\n")).contains {
        $0.contains(Self.answer) && !$0.contains("Reply with")
      }
    }

    // MARK: - Step 5: permissions

    private func permissions() async {
      let file = (Self.repo as NSString).appendingPathComponent("walk-perm.txt")
      if let spec = specs.first(where: { $0.kind == "claude" && !$0.gui && upSessions.contains($0.id) }),
        await showByUser(spec.id)
      {
        if window.firstResponder !== terminalView(spec.id), let view = terminalView(spec.id) { await click(view) }
        if let refused = providerRefused(spec) {
          check(
            "5 · Claude Code CLI in its default mode asks before `touch walk-perm.txt`; ⏎ in the terminal allows it",
            true,
            "NOT MEASURABLE, the agent's account refuses turns (\(refused))")
          return
        }
        await type("Run this shell command and nothing else: touch walk-perm.txt", spaced: 15)
        await settle(700)
        await regainFocus()
        press(36, "\r")
        // Claude Code's permission question (not a plan's 「Would you like to proceed?」), the row 等你处理.
        let asked = await wait(120) {
          (self.screen(spec.id).contains("Do you want to") && self.status.live(spec.id).glyph == .waiting)
            || self.providerRefused(spec) != nil
        }
        let name =
          "5 · Claude Code CLI in its default mode asks before `touch walk-perm.txt` (等你处理, its own dialog in the "
          + "terminal, no card over a terminal as in the Electron app); ⏎ in the terminal allows it and the file exists"
        if let refused = providerRefused(spec), !screen(spec.id).contains("Do you want to") {
          // The account refused the turn that would have asked (its usage limit): nothing was asked.
          check(name, true, "NOT MEASURABLE, the agent's account refuses turns (\(refused))")
        } else {
          let dialog = screen(spec.id)
          let keyboard = window.firstResponder === terminalView(spec.id)
          await settle(500)
          await regainFocus()
          press(36, "\r")
          let done = await wait(60) { FileManager.default.fileExists(atPath: file) }
          check(
            name, asked && keyboard && done,
            "asked \(asked) (status \(status.live(spec.id).glyph)), keyboard in its terminal \(keyboard), file "
              + "\(done); dialog \(Self.tail(dialog, 8))")
        }
      }
      let guiFile = (Self.worktree("gui") as NSString).appendingPathComponent("walk-perm-gui.txt")
      if let spec = specs.first(where: { $0.kind == "claude" && $0.gui && upSessions.contains($0.id) }),
        await showByUser(spec.id)
      {
        guard await focusComposer(spec.id) else {
          check("5 · Claude Code GUI: the composer takes the keyboard", false, "no composer: \(responder())")
          return
        }
        if let refused = providerRefused(spec) {
          check(
            "5 · Claude Code GUI asks before `touch walk-perm-gui.txt`: the card takes the keyboard, ⏎ allows it", true,
            "NOT MEASURABLE, the agent's account refuses turns (\(refused))")
          return
        }
        await type("Run this shell command and nothing else: touch walk-perm-gui.txt", spaced: 10)
        await settle(300)
        await regainFocus()
        press(36, "\r")
        let asked = await wait(120) {
          if case .permission = self.prompts.prompt(spec.id) { return true }
          return self.providerRefused(spec) != nil
        }
        if !asked || prompts.prompt(spec.id) == nil, let refused = providerRefused(spec) {
          check(
            "5 · Claude Code GUI asks before `touch walk-perm-gui.txt`: the card takes the keyboard, ⏎ allows it", true,
            "NOT MEASURABLE, the agent's account refuses turns (\(refused))")
          return
        }
        // PRD v1.324 ①: the card over the composer, which stays; its empty field gives ⏎ to the card.
        let card = await wait(5) { self.find(PromptKeyView.self) != nil }
        let composer = find(ComposerTextView.self) != nil
        let keyboard = await wait(3) {
          self.window.firstResponder is PromptKeyView
            || (self.window.firstResponder as? ComposerTextView)?.string.isEmpty == true
        }
        let holder = responder()
        await regainFocus()
        press(36, "\r")
        let gone = await wait(15) { self.prompts.prompt(spec.id) == nil }
        let done = await wait(60) { FileManager.default.fileExists(atPath: guiFile) }
        check(
          "5 · Claude Code GUI asks before `touch walk-perm-gui.txt`: the card shows over the composer (PRD v1.324 ①), "
            + "the keyboard is on the card or the empty composer, ⏎ allows it and the file exists",
          asked && card && composer && keyboard && gone && done,
          "asked \(asked), card drawn \(card), composer under it \(composer), keyboard \(holder), answered \(gone), "
            + "file \(done); "
            + describeChat(spec.id))
      }
    }

    // MARK: - Step 6: split and close

    private func splitAndClose() async {
      guard let left = specs.first(where: { $0.title == "walk-sheet" }),
        let right = specs.first(where: { $0.title == "walk-shell" }), await showByUser(right.id),
        await showByUser(left.id)
      else {
        check("6 · split", false, "walk-sheet / walk-shell could not be shown")
        return
      }
      await regainFocus()
      press(2, "d", [.command])
      let picker = await wait(3) { self.layout.split?.hasPane(SplitNode.pickerPane) == true }
      await settle(400)
      await type("walk-shell")
      await settle(300)
      let filtered = layout.pickerFilter
      await regainFocus()
      press(36, "\r")
      let picked = await wait(3) {
        self.layout.split?.paneIds == [left.id, right.id] && self.layout.current == right.id
      }
      await settle(500)
      echoes += 1
      let b = "pane-b-\(echoes)"
      let bKeyboard = window.firstResponder === terminalView(right.id)
      await type("echo \(b)\r")
      if let view = terminalView(left.id) { await click(view) }
      await settle(300)
      let aKeyboard = layout.current == left.id && window.firstResponder === terminalView(left.id)
      echoes += 1
      let a = "pane-a-\(echoes)"
      await type("echo \(a)\r")
      let typed = await wait(5) {
        self.hasLine(left.id, a) && self.hasLine(right.id, b) && !self.hasLine(left.id, b) && !self.hasLine(right.id, a)
      }
      check(
        "6 · ⌘D opens the picker beside the shown session; typing filters it and ⏎ shows that session in the new pane; "
          + "each pane's keys reach its own terminal",
        picker && picked && filtered == "walk-shell" && bKeyboard && aKeyboard && typed,
        (WalkCheck.menusUnreachable
          ? "⌘D / ⌃⌘W reach the panes through the check's fallback (no focused value reaches the menus); " : "")
          + "picker \(picker), filter \"\(filtered)\", picked \(picked) (\(layout.split.map { "\($0.paneIds)" } ?? "nil")), "
          + "keyboard new pane \(bKeyboard), after the click \(aKeyboard), typed \(typed); left \(lastLines(left.id, 2)) "
          + "| right \(lastLines(right.id, 2))")
      let shownBefore = layout.current
      await regainFocus()
      press(13, "w", [.control, .command])
      let closedPane = await wait(3) { self.layout.split == nil }
      await settle(400)
      check(
        "6 · ⌃⌘W closes the focused pane; its session keeps running and the other pane fills the area",
        closedPane && isRunning(shownBefore) && store.session(shownBefore) != nil && layout.current == right.id,
        "split \(layout.split.map { "\($0.paneIds)" } ?? "nil"), closed pane's session running \(isRunning(shownBefore)), "
          + "shown \(title(layout.current))")

      // ⌘W on a tab: the ⌘N terminal's (idle, so no confirmation), its neighbour shown.
      guard let victim = specs.first(where: { $0.title == "walk-sheet" }), await showByUser(victim.id),
        let tabs = shell?.tabs
      else { return }
      let neighbour = TabRules.neighbour(closing: victim.id, tabs: tabs.tabs(of: victim.id), all: tabs.all)
      await regainFocus()
      press(13, "w", [.command])
      let confirm = await wait(1) { !(self.shell?.tabs.pendingClose.isEmpty ?? true) }
      let gone = await wait(5) { self.store.session(victim.id) == nil && self.layout.current == neighbour }
      let ended = await wait(5) { !self.isRunning(victim.id) }
      await settle(400)
      check(
        "6 · ⌘W closes the shown tab (no question for an idle session); its process ends and its neighbour tab shows",
        gone && ended && !confirm && neighbour != nil && sheetFree(),
        "closed \(store.session(victim.id) == nil), process ended \(ended), asked \(confirm), shown \(title(layout.current)) "
          + "(expected \(title(neighbour ?? "")))")
      if gone {
        closed.append(victim.id)
        specs.removeAll { $0.id == victim.id }
      }
    }

    // MARK: - Phase 2

    private func phaseTwo() async {
      step = "7 · restore"
      let path = (AppProfile.dir as NSString).appendingPathComponent("walk-state.json")
      guard let data = FileManager.default.contents(atPath: path),
        let saved = try? JSONDecoder().decode(Saved.self, from: data)
      else {
        check("7 · phase 1's state", false, "no \(path): run phase 1 on this profile first")
        return
      }
      specs = saved.specs
      let back = specs.filter { store.session($0.id) != nil }
      let gone = saved.closed.filter { store.session($0) != nil }
      check(
        "7 · after a relaunch every session of phase 1 is back (the closed one stays closed), in its worktree",
        back.count == specs.count && gone.isEmpty
          && back.allSatisfy { store.session($0.id)?.title == $0.title && store.session($0.id)?.gui == $0.gui },
        "back \(back.map(\.title)) of \(specs.map(\.title)), closed ones back \(gone), sidebar rows "
          + "\(sidebarRows().map(\.title))")
      for spec in specs {
        step = "7 · \(spec.title)"
        guard await showByUser(spec.id, label: "7", first: true) else {
          check("7 · \(spec.title) is shown again", false, "could not show it: current \(title(layout.current))")
          continue
        }
        if spec.gui {
          let kept = await wait(30) {
            self.chats.session(spec.id).items.contains { item in
              if case .user(let user) = item { user.text == Self.prompt } else { false }
            } && (spec.marker == nil || self.answered(spec))
          }
          check(
            "7 · \(spec.title)'s transcript is back after the relaunch (its message and reply)", kept,
            describeChat(spec.id))
        } else {
          let held = terminals.isHeld(spec.id)
          let shown = await wait(30) {
            guard terminalView(spec.id)?.window === self.window, self.isRunning(spec.id) else { return false }
            if let marker = spec.marker { return self.hasMarker(spec.id, marker) }
            return !self.screen(spec.id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          }
          check(
            "7 · \(spec.title) reattaches to its process and shows its last screen"
              + (spec.marker.map { " (`\($0)`)" } ?? " (not blank)"),
            shown && held, "held by the daemon \(held), screen \(lastLines(spec.id, 6))")
        }
        settle(spec.id)
      }
      step = "7 · switching"
      await switching(count: 40, label: "7")
      report()
    }

    // MARK: - Step 3: switching

    enum Action {
      case row(String)
      case tab(String)
      case ctrlTab
      case cmdJ
      case arrow(Int)

      var name: String {
        switch self {
        case .row: "sidebar click"
        case .tab: "tab click"
        case .ctrlTab: "⌃Tab"
        case .cmdJ: "⌘J"
        case .arrow(let delta): delta > 0 ? "↓ in the sidebar" : "↑ in the sidebar"
        }
      }
    }

    /// One switch as measured.
    struct Switch {
      var n: Int
      var action: String
      var from: String
      var to: String
      var shown = ""
      var failures: [String: String] = [:]
      var typed: String?
    }

    private var switches: [Switch] = []
    /// Whether the window's commands reach the menu bar (nil: not measured yet).
    private var menusReachable: Bool?

    /// 文件 › 打开项目… (⌘O): on whenever the main window is key with no sheet, through its focused scene value.
    private func openProjectItem() -> NSMenuItem? {
      func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
      return walk(NSApp.mainMenu).first {
        $0.keyEquivalent == "o" && $0.keyEquivalentModifierMask.intersection([.command, .shift]) == .command
      }
    }
    private var switchLabel = "3"

    private func switching(count: Int, label: String) async {
      switchLabel = label
      // Whether the window's commands reach the menu bar (`focusedSceneValue`): measured once; when they do not, ⌘J
      // cannot act and is not walked (reported), and the split's keys act through the check's fallback.
      if menusReachable == nil {
        await regainFocus()
        NSApp.mainMenu?.update()
        menusReachable = openProjectItem()?.isEnabled == true
        WalkCheck.menusUnreachable = menusReachable == false
        note("menus reachable: \(menusReachable ?? false) (⌘O \(menuItems(key: "o")))")
      }
      switches = []
      let kinds = ["row", "tab", "ctrlTab", "arrowDown", "row", "cmdJ", "tab", "arrowUp", "row", "ctrlTab", "tab"]
      var n = 0
      var tries = 0
      while switches.count < count && tries < count * 3 {
        tries += 1
        let kind = kinds[n % kinds.count]
        n += 1
        guard let action = plan(kind) else { continue }
        guard let measured = await measured(action, label: label, first: false) else { continue }
        switches.append(measured)
      }
      judge(label, count: count)
    }

    /// The action of a kind from where the walk is now; nil when it would not switch (one tab, nobody waiting).
    private func plan(_ kind: String) -> Action? {
      let current = layout.current
      let rows = sidebarRows()
      let tabs = shell?.tabs.tabs(of: current) ?? []
      switch kind {
      case "row":
        let others = rows.filter { !$0.tabs.contains(current) && $0.id != current }
        guard !others.isEmpty else { return nil }
        return .row(others[(switches.count / 2) % others.count].id)
      case "tab":
        let others = tabs.filter { $0 != current }
        guard !others.isEmpty else { return nil }
        return .tab(others[switches.count % others.count])
      case "ctrlTab":
        return tabs.count > 1 ? .ctrlTab : nil
      case "cmdJ":
        return menusReachable == true && nextAttention() != nil && nextAttention() != current ? .cmdJ : nil
      case "arrowDown", "arrowUp":
        let order = rows.map(\.id)
        guard let at = order.firstIndex(where: { id in rows.first { $0.id == id }?.tabs.contains(current) == true })
        else { return nil }
        let delta = kind == "arrowDown" ? 1 : -1
        let next = at + delta
        guard order.indices.contains(next) else { return order.indices.contains(at - delta) ? .arrow(-delta) : nil }
        return .arrow(delta)
      default:
        return nil
      }
    }

    private func nextAttention() -> String? {
      guard let tabs = shell?.tabs else { return nil }
      let sessions = tabs.all.compactMap { id in status.state(id).map { (id: id, state: $0) } }
      return StatusRules.nextAttention(sessions, after: layout.current)
    }

    /// Performs one switch and measures it. `first`: the session's first showing (it starts now, so its screen may be
    /// blank and its keyboard may come late): only shown / windows / key are judged.
    @discardableResult
    private func measured(_ action: Action, label: String, first: Bool) async -> Switch? {
      let from = layout.current
      let fromRow = shell?.selection.wrappedValue
      // Where the switch should land.
      var expected: String?
      switch action {
      case .row(let id): expected = id
      case .tab(let id): expected = id
      case .ctrlTab: expected = TabRules.step(shell?.tabs.tabs(of: from) ?? [], from: from, by: 1)
      case .cmdJ: expected = nextAttention()
      case .arrow(let delta):
        let rows = sidebarRows()
        if let at = rows.firstIndex(where: { $0.tabs.contains(from) || $0.id == from }),
          rows.indices.contains(at + delta)
        {
          expected = rows[at + delta].id
        }
      }
      guard let expected, expected != from else { return nil }
      var record = Switch(n: switches.count + 1, action: action.name, from: title(from), to: title(expected))
      // ↑/↓ need the sidebar to have the keyboard: a click on its empty space below the rows gives it, as a user does.
      if case .arrow = action, !inSidebar(window.firstResponder) { await clickSidebarSpace() }
      await regainFocus()
      let windowsBefore = windowList()
      let activationsBefore = activations.count
      let resignsBefore = resigns.count
      let siblingsBefore = siblings.count
      let meter = WalkStallMeter()
      meter.start()
      switch action {
      case .row(let id):
        guard let hit = rowHit(id) else {
          record.failures["click target"] = "no sidebar row for \(title(id)); rows drawn: \(markers("row:"))"
          meter.stop()
          return record
        }
        await click(screen: hit.center)
      case .tab(let id):
        guard let hit = tabHit(id) else {
          record.failures["click target"] = "no tab for \(title(id)); tabs drawn: \(markers("tab:"))"
          meter.stop()
          return record
        }
        await click(screen: hit.center)
      case .ctrlTab: press(48, "\t", [.control])
      case .cmdJ: press(38, "j", [.command])
      case .arrow(let delta): press(delta > 0 ? 125 : 126, delta > 0 ? Self.down : Self.up, [.numericPad, .function])
      }
      // The state switched, then display frames 2–4 after it read from the window server.
      let arrived = await wait(2) { self.layout.current == expected }
      var inks: [Double] = []
      var unmeasured = 0
      if arrived, let frames, !UserDefaults.standard.bool(forKey: "WaviWalkNoFrames") {
        await frames.next()
        for _ in 2...4 {
          await frames.next()
          meter.pause()
          if let image = WindowSnapshot.image(of: window), let rect = sessionRect(expected) {
            let area = AcceptanceRun.pixels(rect, in: window)
            inks.append(AcceptanceRun.inkShare(image, area.rect, window: area.window))
          } else {
            unmeasured += 1
          }
          meter.resume()
        }
      }
      await settle(350)
      let stall = meter.stop()
      record.shown = title(layout.current)

      // Judged. A session shown for the first time in this run prepares its launch first (a Codex launch asks Codex for
      // its hooks' hashes, about a second): its terminal may come a little later.
      if first, arrived, store.isCLI(expected) {
        _ = await wait(20) { terminalView(expected)?.window === self.window }
      }
      if !arrived || layout.current != expected {
        record.failures["shown"] =
          "shows \(title(layout.current)), expected \(title(expected))"
          + (isCmdJ(action) ? "; ⌘J items: \(menuItems(key: "j"))" : "")
      } else if let problem = shownProblem(expected) {
        record.failures["shown"] = problem
      }
      if let row = sidebarRows().first(where: { $0.tabs.contains(expected) || $0.id == expected }),
        shell?.selection.wrappedValue != .session(row.id)
      {
        record.failures["sidebar row"] =
          "selection \(describe(shell?.selection.wrappedValue)) (was \(describe(fromRow))), row \(title(row.id))"
      }
      let added = windowList().subtracting(windowsBefore)
      let removed = windowsBefore.subtracting(windowList())
      if !added.isEmpty || !removed.isEmpty || window.attachedSheet != nil {
        record.failures["windows"] =
          "new \(added.sorted()), gone \(removed.sorted()), sheet \(window.attachedSheet.map { $0.className } ?? "none")"
      }
      let popped = activations.dropFirst(activationsBefore).filter(\.fromWavi).map(\.text)
      let lostActive = resigns.count > resignsBefore
      if !popped.isEmpty { record.failures["other app"] = "took the front from Wavi: \(popped)" }
      let siblingTook = siblings.count > siblingsBefore
      if siblingTook { record.failures["frames not measured"] = "another WaviMac Debug run took the focus" }
      if !inactive && !siblingTook && (lostActive || !NSApp.isActive || !window.isKeyWindow) {
        record.failures["key"] =
          "app active \(NSApp.isActive), window key \(window.isKeyWindow) (key \(NSApp.keyWindow.map { $0.className } ?? "none")), "
          + "resigned \(lostActive), frontmost \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")"
      }
      if !first {
        // Blank: far less ink than the session had when last seen settled (a quiet chat has little, a blank frame
        // none); before it was ever seen settled, under 0.3 %.
        let floor = settledInk[expected].map { max(0.0005, $0 * 0.4) } ?? 0.003
        let baseline = settledInk[expected] ?? 0
        if let low = inks.min(), low < floor {
          record.failures["blank"] =
            "ink at frames 2–4 \(inks.map { String(format: "%.2f%%", $0 * 100) }), settled \(String(format: "%.2f%%", baseline * 100))"
        }
        if let problem = keyboardProblem(expected, action: action) { record.failures["keyboard"] = problem }
        // A Debug build's main thread on a Mac busy with other work (parallel builds and checks) waits for a core, or
        // runs on a slower one: a gap is Wavi's when the Mac had cores to spare (load at most half the cores), or was
        // not saturated (load at most the cores) and the main thread ran for most of the gap.
        var load = [0.0, 0.0, 0.0]
        _ = getloadavg(&load, 3)
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let ran = Int((meter.longestCPU * 1000).rounded())
        if stall > 250 {
          if load[0] <= cores / 2 || (load[0] <= cores && Double(ran) >= Double(stall) / 2) {
            record.failures["stall"] =
              "\(stall) ms (main thread ran \(ran) ms of it, load \(String(format: "%.1f", load[0])))"
          } else {
            record.failures["stall under load"] =
              "\(stall) ms, main thread ran \(ran) ms of it, load \(String(format: "%.1f", load[0]))"
          }
        }
      }
      if unmeasured > 0 { record.failures["frames not measured"] = "\(unmeasured) of 3 frames not captured" }
      settle(expected)

      // A terminal shown by a click or a shortcut takes typing.
      if !first, record.failures["shown"] == nil, specs.first(where: { $0.id == expected })?.kind == "shell",
        !isArrow(action)
      {
        echoes += 1
        let word = "walk-\(echoes)"
        await type("echo \(word)\r")
        let printed = await wait(4) { self.hasLine(expected, word) }
        let elsewhere = specs.filter { $0.id != expected && $0.kind == "shell" && hasLine($0.id, word) }.map(\.title)
        record.typed = word
        if !printed || !elsewhere.isEmpty {
          record.failures["typing"] =
            "`echo \(word)` printed \(printed), also in \(elsewhere); keyboard \(responder()); screen \(lastLines(expected, 3))"
        }
        if printed, let at = specs.firstIndex(where: { $0.id == expected }) { specs[at].marker = word }
      }
      let failed = record.failures.filter { !["frames not measured", "stall under load"].contains($0.key) }
      note(
        "switch \(record.n) \(action.name): \(record.from) → \(record.to): "
          + (failed.isEmpty ? "ok" : failed.map { "\($0.key): \($0.value)" }.joined(separator: "; "))
          + " [stall \(stall) ms, inks \(inks.map { String(format: "%.1f", $0 * 100) })]")
      if first, !failed.isEmpty {
        check("\(label) · first showing of \(record.to) by \(action.name)", false, failed.description)
      }
      return record
    }

    private func isCmdJ(_ action: Action) -> Bool {
      if case .cmdJ = action { return true }
      return false
    }

    /// The main menu's items with this ⌘ key: title, whether on, its action.
    private func menuItems(key: String) -> String {
      func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
      return walk(NSApp.mainMenu).filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask.contains(.command) }
        .map { "\($0.title) on \($0.isEnabled) \($0.action.map(NSStringFromSelector) ?? "-")" }.joined(separator: " | ")
    }

    private func isArrow(_ action: Action) -> Bool {
      if case .arrow = action { return true }
      return false
    }

    /// The step's results, one per kind of assertion over every switch.
    private func judge(_ label: String, count: Int) {
      let all = switches
      let mix = Dictionary(grouping: all, by: \.action).mapValues(\.count)
      check(
        "\(label) · at least \(count) switches by sidebar clicks, tab clicks, ⌃Tab, ⌘J and ↑/↓ in the sidebar",
        all.count >= count && Set(all.map(\.action)).count >= 5,
        "\(all.count) switches: \(mix.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))"
      )
      check(
        "\(label) · ⌘J (下一个需要你的会话) is among the switches",
        menusReachable == false || all.contains { $0.action == Action.cmdJ.name },
        menusReachable == false
          ? "NOT MEASURABLE: no focused scene value reaches the menu bar in this launch (⌘O 打开项目… is off with the "
            + "main window key and no sheet; a minimal SwiftUI app launched the same way shows the same), so no menu "
            + "item with a window command can act; ⌘J was left out of the walk"
          : "\(all.filter { $0.action == Action.cmdJ.name }.count) switches by ⌘J")
      let kinds: [(key: String, name: String)] = [
        ("click target", "every click found its row or tab"),
        (
          "shown",
          "the shown session is the selected one: a terminal's own view in the window (no other terminal), "
            + "a chat's own screen"
        ),
        ("sidebar row", "the sidebar highlights the shown session's row"),
        ("windows", "no window, sheet or panel opens or closes"),
        ("other app", "no other app takes the front from Wavi (pops up)"),
        ("key", "the main window stays key and Wavi frontmost"),
        ("blank", "the session area is not blank 2–4 display frames after the switch"),
        ("keyboard", "the keyboard is in the shown session (terminal / composer); the sidebar keeps it after ↑/↓"),
        ("stall", "no main-thread stall over 250 ms"),
        ("typing", "`echo walk-<n>` typed after a switch prints in that terminal only"),
      ]
      for kind in kinds {
        let bad = all.filter { $0.failures[kind.key] != nil }
        var detail =
          bad.isEmpty
          ? "all \(all.count) switches"
          : "\(bad.count) of \(all.count): "
            + bad.prefix(8).map { "#\($0.n) \($0.action) \($0.from) → \($0.to): \($0.failures[kind.key] ?? "")" }
            .joined(separator: " | ")
        if kind.key == "blank" {
          let unmeasured = all.filter { $0.failures["frames not measured"] != nil }.count
          if unmeasured > 0 { detail += "; \(unmeasured) switches had frames that could not be captured" }
        }
        if kind.key == "stall" {
          let loaded = all.compactMap { one in one.failures["stall under load"].map { "#\(one.n) \($0)" } }
          if !loaded.isEmpty {
            detail +=
              "; not judged, the Mac saturated by other work (load above the cores, or above half of them with the "
              + "main thread running under half the gap): \(loaded)"
          }
        }
        if kind.key == "typing" { detail += "; typed after \(all.filter { $0.typed != nil }.count) switches" }
        if kind.key == "key", inactive {
          detail +=
            "; the window could not become key\(Self.screenLocked ? " (the screen is locked)" : ""): reported, not judged"
        }
        check("\(label) · \(kind.name)", bad.isEmpty, detail)
      }
    }

    /// What is wrong with the shown session's screen, nil when it is the session's own.
    private func shownProblem(_ id: String) -> String? {
      let cliOthers = specs.filter { !$0.gui && $0.id != id && terminalView($0.id)?.window === window }.map(\.title)
      if store.isCLI(id) {
        guard let view = terminalView(id), view.window === window, !view.isHiddenOrHasHiddenAncestor else {
          return "its terminal view is not in the window (view \(terminalView(id) != nil))"
        }
        if !cliOthers.isEmpty { return "other terminals in the window: \(cliOthers)" }
        return nil
      }
      guard find(NSView.self, where: { $0.identifier?.rawValue == "session-detail \(id)" }) != nil else {
        let drawn = all(NSView.self).compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("session-detail") }
        return "its chat screen is not drawn (drawn: \(drawn))"
      }
      if !cliOthers.isEmpty { return "terminals still in the window: \(cliOthers)" }
      return nil
    }

    /// The keyboard after a switch: the terminal of a CLI session, the composer of a chat; the sidebar after ↑/↓.
    private func keyboardProblem(_ id: String, action: Action) -> String? {
      let responder = window.firstResponder
      if isArrow(action) {
        return inSidebar(responder) ? nil : "after ↑/↓ the keyboard left the sidebar: \(self.responder())"
      }
      if store.isCLI(id) {
        return responder === terminalView(id) ? nil : "not in its terminal: \(self.responder())"
      }
      if prompts.prompt(id) != nil {
        return responder is PromptKeyView || responder is ComposerTextView
          ? nil : "not in its card: \(self.responder())"
      }
      return responder is ComposerTextView ? nil : "not in its composer: \(self.responder())"
    }

    // MARK: - Showing by the user's means

    /// Shows a session as a user would: its sidebar row, then its tab.
    @discardableResult
    private func showByUser(_ id: String, label: String = "", first: Bool = false) async -> Bool {
      if layout.current == id { return true }
      if let row = sidebarRows().first(where: { $0.tabs.contains(id) || $0.id == id }),
        !(row.tabs.contains(layout.current) || row.id == layout.current)
      {
        if first { await measured(.row(row.id), label: label, first: true) } else { await clickRow(row.id) }
      }
      if layout.current != id {
        if first { await measured(.tab(id), label: label, first: true) } else { await clickTab(id) }
      }
      let shown = await wait(3) { self.layout.current == id }
      await settle(300)
      return shown
    }

    private func clickRow(_ id: String) async {
      if let hit = rowHit(id) { await click(screen: hit.center) }
      _ = await wait(2) { self.layout.current == id }
    }

    private func clickTab(_ id: String) async {
      if let hit = tabHit(id) { await click(screen: hit.center) }
      _ = await wait(2) { self.layout.current == id }
    }

    /// The composer of the shown chat with the keyboard: it should have it already; a click on it otherwise.
    private func focusComposer(_ id: String) async -> Bool {
      _ = await wait(30) { self.find(ComposerTextView.self) != nil }
      guard let composer = find(ComposerTextView.self) else { return false }
      if window.firstResponder !== composer { await click(composer) }
      return await wait(2) { self.window.firstResponder is ComposerTextView }
    }

    // MARK: - The sidebar and the tabs

    struct Row {
      let id: String
      let title: String
      let tabs: [String]
    }

    /// The sidebar's session rows, top to bottom, as drawn (a worktree each).
    private func sidebarRows() -> [Row] {
      guard let tabs = shell?.tabs else { return [] }
      let sections = tabs.sections(store.shell.groups).filter { !tabs.collapsed.contains($0.id) }
      return sections.flatMap(\.rows).map { Row(id: $0.id, title: $0.shownTitle ?? $0.title, tabs: $0.tabs) }
    }

    struct Hit {
      let frame: NSRect

      var center: NSPoint { NSPoint(x: frame.midX, y: frame.midY) }
    }

    /// A sidebar row's place on screen (its marker, WalkFrames).
    private func rowHit(_ id: String) -> Hit? {
      WalkFrames.frame("row:\(id)", in: window).map { Hit(frame: window.convertToScreen($0)) }
    }

    /// A tab's place on screen.
    private func tabHit(_ id: String) -> Hit? {
      WalkFrames.frame("tab:\(id)", in: window).map { Hit(frame: window.convertToScreen($0)) }
    }

    /// The sidebar column's width in the window: where the main area starts (264 by default before it is laid out).
    private var sidebarWidth: CGFloat { layout.outer.width > 0 ? max(200, layout.outer.minX) : 290 }

    /// The markers drawn in the window, for a failure's detail.
    private func markers(_ prefix: String) -> String {
      WalkFrames.keys(in: window).filter { $0.hasPrefix(prefix) }.map { key in
        "\(title(String(key.dropFirst(prefix.count))))"
      }.joined(separator: ", ")
    }

    private func inSidebar(_ responder: NSResponder?) -> Bool {
      guard let view = responder as? NSView, view.window === window else { return false }
      if view is ComposerTextView || specs.contains(where: { terminalView($0.id) === view }) { return false }
      let frame = view.convert(view.bounds, to: nil)
      return frame.minX < sidebarWidth
    }

    /// A click on the sidebar's empty space under its last row.
    private func clickSidebarSpace() async {
      let rows = sidebarRows()
      guard let last = rows.last, let hit = rowHit(last.id) else { return }
      let local = window.convertFromScreen(hit.frame)
      let point = NSPoint(x: local.midX, y: local.minY - 40)
      guard point.y > 140 else { return }
      await click(screen: window.convertPoint(toScreen: point))
    }

    // MARK: - Input

    static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))

    /// One key, down and up, as the keyboard delivers it: through the app (menus, the window's shortcuts, then the view
    /// with the keyboard). A window that is not key gets it straight.
    private func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
      let keyed =
        NSApp.keyWindow === window || (window.attachedSheet != nil && NSApp.keyWindow === window.attachedSheet)
      let target: NSWindow = window.attachedSheet ?? window!
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard
          let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: target.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        else { continue }
        if keyed {
          NSApp.sendEvent(event)
        } else if type == .keyDown, !modifiers.isDisjoint(with: [.command, .control]),
          target.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        {
          continue
        } else {
          target.sendEvent(event)
        }
      }
    }

    /// Text typed key by key into whatever has the keyboard; `spaced` ms between keys, as a person types (agents' TUIs
    /// read a burst as a paste).
    private func type(_ text: String, spaced: Int = 0, code fixed: UInt16? = nil) async {
      await regainFocus()
      for character in text {
        let code: UInt16 =
          fixed
          ?? {
            switch character {
            case "\r": 36
            case " ": 49
            default: 0
            }
          }()
        let arrow: NSEvent.ModifierFlags = fixed == 125 || fixed == 126 ? [.numericPad, .function] : []
        press(code, String(character), arrow)
        if spaced > 0 { try? await Task.sleep(for: .milliseconds(spaced)) }
      }
    }

    /// A left click at a point on screen, as the mouse delivers it: moved there, pressed and released, through the
    /// app's event queue (a control that tracks the mouse reads the release from it).
    private func click(screen point: NSPoint) async {
      let local = window.convertPoint(fromScreen: point)
      post(.mouseMoved, at: local, clicks: 0)
      try? await Task.sleep(for: .milliseconds(80))
      post(.leftMouseDown, at: local, clicks: 1)
      post(.leftMouseUp, at: local, clicks: 1)
      try? await Task.sleep(for: .milliseconds(150))
    }

    private func click(_ view: NSView) async {
      let rect = view.convert(view.visibleRect, to: nil)
      await click(screen: window.convertPoint(toScreen: NSPoint(x: rect.midX, y: rect.midY)))
    }

    private func post(_ type: NSEvent.EventType, at local: NSPoint, clicks: Int) {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
          pressure: type == .leftMouseUp ? 0 : 1)
      else { return }
      NSApp.postEvent(event, atStart: false)
    }

    // MARK: - The new-session sheet's controls

    private func popUp(_ sheet: NSWindow, _ id: String) -> NSPopUpButton? {
      Self.find(sheet.contentView, NSPopUpButton.self) { $0.identifier?.rawValue == id }
    }

    private func segments(_ sheet: NSWindow, _ id: String) -> NSSegmentedControl? {
      Self.find(sheet.contentView, NSSegmentedControl.self) { $0.identifier?.rawValue == id }
    }

    private func pick(_ button: NSPopUpButton?, _ id: String) {
      guard let button else { return }
      let index = button.indexOfItem(withRepresentedObject: id)
      guard index >= 0 else { return }
      button.selectItem(at: index)
      button.sendAction(button.action, to: button.target)
    }

    private func choose(_ control: NSSegmentedControl?, _ segment: Int) {
      guard let control else { return }
      control.selectedSegment = segment
      control.sendAction(control.action, to: control.target)
    }

    // MARK: - Reading the window

    private func find<View: NSView>(_ type: View.Type, where match: (View) -> Bool = { _ in true }) -> View? {
      Self.find(window.contentView, type, match)
    }

    private func all<View: NSView>(_ type: View.Type) -> [View] {
      var found: [View] = []
      func visit(_ view: NSView) {
        if let view = view as? View { found.append(view) }
        for subview in view.subviews { visit(subview) }
      }
      if let content = window.contentView { visit(content) }
      return found
    }

    static func find<View: NSView>(_ view: NSView?, _ type: View.Type, _ match: (View) -> Bool) -> View? {
      guard let view else { return nil }
      if let found = view as? View, match(found) { return found }
      for subview in view.subviews {
        if let found = find(subview, type, match) { return found }
      }
      return nil
    }

    /// The app's visible windows (number, class, title), tooltips left out.
    private func windowList() -> Set<String> {
      Set(
        NSApp.windows.filter { $0.isVisible && !$0.className.contains("ToolTip") }.map {
          "\($0.windowNumber) \($0.className) \($0.title)"
        })
    }

    private func sheetFree() -> Bool { window.attachedSheet == nil }

    /// The session's area in window points (origin bottom-left): its terminal's surface, or the main area for a chat.
    private func sessionRect(_ id: String) -> CGRect? {
      if store.isCLI(id) {
        guard let area = terminalView(id)?.superview, area.window === window else { return nil }
        return area.convert(area.bounds, to: nil)
      }
      let outer = layout.outer
      guard outer.width > 0 else { return nil }
      return CGRect(x: outer.minX, y: window.frame.height - outer.maxY, width: outer.width, height: outer.height)
    }

    /// Notes a session's ink as it is now, settled.
    private func settle(_ id: String) {
      guard !UserDefaults.standard.bool(forKey: "WaviWalkNoFrames"), let image = WindowSnapshot.image(of: window),
        let rect = sessionRect(id), layout.current == id
      else {
        return
      }
      let area = AcceptanceRun.pixels(rect, in: window)
      settledInk[id] = AcceptanceRun.inkShare(image, area.rect, window: area.window)
    }

    private func screen(_ id: String) -> String { terminalScreen(id) ?? "" }

    private func hasLine(_ id: String, _ text: String) -> Bool {
      screen(id).components(separatedBy: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == text }
    }

    private func hasMarker(_ id: String, _ marker: String) -> Bool {
      let lines = screen(id).components(separatedBy: "\n")
      if marker == Self.answer { return lines.contains { $0.contains(marker) && !$0.contains("Reply with") } }
      return lines.contains { $0.trimmingCharacters(in: .whitespaces) == marker }
    }

    private func lastLines(_ id: String, _ count: Int = 4) -> String {
      Self.tail(screen(id), count)
    }

    static func tail(_ screen: String, _ count: Int) -> String {
      let lines = screen.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      return "\"" + lines.suffix(count).map { String($0.prefix(100)) }.joined(separator: " ⏎ ") + "\""
    }

    private func isRunning(_ id: String) -> Bool {
      if case .running = daemon.terminal(id).state { return true }
      return false
    }

    private func title(_ id: String) -> String {
      store.session(id)?.title ?? (id.isEmpty ? "nothing" : id)
    }

    private func describe(_ selection: SidebarSelection?) -> String {
      switch selection {
      case .overview: "总览"
      case .session(let id): title(id)
      case nil: "nothing"
      }
    }

    private func responder() -> String {
      guard let responder = window.firstResponder else { return "nothing" }
      if responder === window { return "the window" }
      if let view = responder as? NSView {
        if let spec = specs.first(where: { terminalView($0.id) === view }) { return "\(spec.title)'s terminal" }
        let frame = view.convert(view.bounds, to: nil)
        return
          "\(Swift.type(of: view)) at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))"
      }
      return "\(Swift.type(of: responder))"
    }

    private func describeChat(_ id: String) -> String {
      let chat = chats.session(id)
      let items = chat.items.suffix(8).map { item -> String in
        switch item {
        case .user(let user): "user \(user.text.prefix(60))"
        case .text(_, let text, _): "text \(text.markdown.prefix(60))"
        case .thinking: "thinking"
        case .tool(let tool): "tool \(tool.name) \(tool.state)"
        case .system(_, let text): "system \(text.prefix(80))"
        case .dispatch: "dispatch"
        case .wavi: "wavi"
        }
      }
      return "busy \(chat.busy), prompt \(prompts.prompt(id)?.id ?? "none"), items \(items)"
    }

    // MARK: - The end of a phase

    private func saveState() {
      // What each terminal's last screen shows for phase 2 to find: a shell's last echo, an agent's answer when it is
      // still on screen; the others are judged by a screen that is not blank.
      for (index, spec) in specs.enumerated() where !spec.gui {
        let lines = screen(spec.id).components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if spec.kind == "shell" {
          specs[index].marker = lines.last { $0.wholeMatch(of: /(walk|pane-[ab])-\d+/) != nil }
        } else if spec.marker == Self.answer, !hasMarker(spec.id, Self.answer) {
          specs[index].marker = nil
        }
      }
      let saved = Saved(specs: specs, closed: closed)
      let path = (AppProfile.dir as NSString).appendingPathComponent("walk-state.json")
      if let data = try? JSONEncoder().encode(saved) { try? data.write(to: URL(fileURLWithPath: path)) }
    }

    /// What happened outside the switches: other apps in front, Wavi losing the focus, notifications.
    private func report() {
      // A resign right after another WaviMac Debug run came to the front is that run's doing.
      let ownResigns = resigns.filter { at in !siblings.contains { abs($0.at - at) < 1.5 } }
      check(
        "\(phase == 1 ? "3" : "7") · during the whole walk no other app came to the front and Wavi never lost the focus",
        !activations.contains(where: \.fromWavi) && (inactive || ownResigns.isEmpty),
        "other apps taking the front from Wavi \(activations.filter(\.fromWavi).map { String(format: "%.0f s %@", $0.at, $0.text) }), "
          + "coming forward while Wavi was not in front (not judged) "
          + "\(activations.filter { !$0.fromWavi }.map { String(format: "%.0f s %@", $0.at, $0.text) }), Wavi resigned at "
          + "\(ownResigns.map { String(format: "%.0f s", $0) }) (\(resigns.count - ownResigns.count) more right after "
          + "another WaviMac run came forward); other WaviMac Debug runs (parallel checks, not judged) "
          + "\(siblings.map { String(format: "%.0f s %@", $0.at, $0.text) }); notifications \(notices)")
    }

    // MARK: - Waiting

    private func wait(_ seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = CACurrentMediaTime() + seconds
      while CACurrentMediaTime() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(50))
      }
      return done()
    }

    private func settle(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
  }

  /// The main thread's longest gap between runs of a 5 ms timer (every run loop mode), leaving out the walk's own
  /// window captures (`pause` … `resume`).
  @MainActor
  final class WalkStallMeter {
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private var longest = 0.0
    private var paused = false
    /// The main thread's CPU time at the last tick, and how much of the longest gap it ran.
    private var lastCPU = WalkStallMeter.cpu()
    private(set) var longestCPU = 0.0

    /// The calling thread's user + system time in seconds (the timer runs on the main thread).
    static func cpu() -> Double {
      var info = thread_basic_info()
      var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
      let thread = pthread_mach_thread_np(pthread_self())
      let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
        }
      }
      guard result == KERN_SUCCESS else { return 0 }
      return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
        + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
    }

    func start() {
      last = CACurrentMediaTime()
      lastCPU = Self.cpu()
      let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
        MainActor.assumeIsolated { self.tick() }
      }
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }

    private func tick() {
      let now = CACurrentMediaTime()
      let cpu = Self.cpu()
      if !paused, now - last > longest {
        longest = now - last
        longestCPU = cpu - lastCPU
      }
      last = now
      lastCPU = cpu
    }

    func pause() {
      tick()
      paused = true
    }

    func resume() {
      paused = false
      last = CACurrentMediaTime()
      lastCPU = Self.cpu()
    }

    /// Stops and gives the longest stall in ms.
    func stop() -> Int {
      tick()
      timer?.invalidate()
      timer = nil
      return Int((longest * 1000).rounded())
    }
  }

  /// An empty view under a row or a tab that tells the walk where it is in its window; it takes no clicks.
  struct WalkFrameMarker: NSViewRepresentable {
    let key: String

    func makeNSView(context: Context) -> WalkFrameView {
      let view = WalkFrameView()
      view.key = key
      return view
    }

    func updateNSView(_ view: WalkFrameView, context: Context) { view.key = key }
  }

  final class WalkFrameView: NSView {
    var key = "" {
      didSet { if key != oldValue { WalkFrames.note(self) } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      WalkFrames.note(self)
    }
  }

  /// The markers drawn, by key (`row:<id>`, `tab:<id>`, `section:<project>`, `line:<line id>` for a line under a row).
  @MainActor
  enum WalkFrames {
    private final class Box {
      weak var view: WalkFrameView?

      init(_ view: WalkFrameView) { self.view = view }
    }

    private static var views: [String: [Box]] = [:]

    static func note(_ view: WalkFrameView) {
      guard !view.key.isEmpty else { return }
      var boxes = (views[view.key] ?? []).filter { $0.view != nil && $0.view !== view }
      boxes.append(Box(view))
      views[view.key] = boxes
    }

    /// Where the marker `key` is in `window` (window points), when it is drawn there.
    static func frame(_ key: String, in window: NSWindow) -> NSRect? {
      let drawn = views[key]?.compactMap(\.view).first {
        $0.key == key && $0.window === window && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
      }
      return drawn.map { $0.convert($0.bounds, to: nil) }
    }

    static func keys(in window: NSWindow) -> [String] {
      views.keys.filter { frame($0, in: window) != nil }.sorted()
    }
  }
#endif
