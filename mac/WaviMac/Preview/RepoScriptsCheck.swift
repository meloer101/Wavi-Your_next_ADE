// Debug builds only: `-WaviRepoScriptsCheck <out.json>` with `-WaviProfile <fresh dir>` checks a repository's scripts
// (ROADMAP N4 P9, PRD F4) on git repositories it makes, then quits (0 when every check passed). Run with `HOME` set to a
// folder whose path contains `wavi-repo-scripts` (new worktrees go to `<HOME>/.tr/worktrees`; the check refuses to run
// otherwise). Along the real paths (WorkspaceStore.create → the worktree → ScriptRuns → the pty daemon), with the
// approval sheet answered by `GitAlerts.answer` and the sessions started with no pane (a check launch has no window):
// - a new worktree with 准备 on asks 运行仓库 <repo> 的脚本？ once, then its session's own terminal runs the setup
//   script first (its line and its output there, the file it writes in the worktree), and the shell starts after it;
// - a failing setup leaves the strip's state (退出码 3, the TS's text and 继续打开终端 / 仍然启动 <agent>), the runner
//   waits in the terminal, and 继续 lets the shell start;
// - a launch that is not made (a prepare that returns before its request) leaves the setup queued for the next one;
// - a `.tr/settings.toml` that cannot be read (a symlink to a file without permissions) is said under the session and
//   the terminal starts without setup;
// - ▶ makes a `run` session (plain terminal, titled run) running the `run` script with the worktree's TR_PORT; the
//   button shows / stops by where it is pressed; ■ ends the process (its pid is gone); ▶ again reruns it in the same
//   session, also with the pane's prepare and a restart racing ▶; a run session gets no launch by itself (after a
//   relaunch it waits for ▶);
// - a GUI session's launch environment has the TR_PORT the CLI terminal of that worktree has.
// `-WaviRepoScriptsShots <dir>`: 144C's strip and 144D / 144E's button drawn off screen, light and dark.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum RepoScriptsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviRepoScriptsCheck") else { return }
      let shots = defaults.string(forKey: "WaviRepoScriptsShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await run(store, terminals, shots: shots)
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    /// What each session's process wrote, from the daemon's stream (the sessions have no view).
    private static var output: [String: String] = [:]

    private static func run(_ store: WorkspaceStore, _ terminals: Terminals, shots: String?) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: String(detail.prefix(900))))
      }
      let home = AppEnvironment.current()["HOME"] ?? ""
      guard home.contains("wavi-repo-scripts"), !store.isPreview else {
        return [Result(check: "repo scripts", pass: false, detail: "HOME \(home) is not the check's own folder")]
      }
      _ = await wait(seconds: 15) { store.loaded && store.repoScripts != nil }
      var daemon: DaemonTerminals?
      for _ in 0..<50 where daemon == nil {
        if case .ready(let ready) = terminals.phase { daemon = ready } else { await pause(0.3) }
      }
      guard let daemon else {
        return [Result(check: "repo scripts", pass: false, detail: "no daemon: \(terminals.phase)")]
      }
      let stream = daemon.onText
      daemon.onText = { id, text in
        stream?(id, text)
        output[id, default: ""] += text
      }
      var asked: [String] = []
      GitAlerts.answer = { message in
        asked.append(message)
        return true
      }
      let runs = ScriptRuns.shared

      // Two repositories: one whose setup succeeds, one whose setup fails.
      let ok = makeRepo(
        home + "/repos/acme-ok",
        setup: #"echo "setup-out-$((6*7))"; echo done > setup-marker.txt"#,
        run: #"echo "run-port=$TR_PORT."; echo "run-pid=$$."; exec sleep 600"#)
      let bad = makeRepo(home + "/repos/acme-bad", setup: "echo setup-bad-out; exit 3", run: nil)

      // MARK: Setup that succeeds
      guard let okSession = await newWorktreeSession(store, repo: ok, folder: "p9-ok", agent: .shell),
        let okTree = store.worktree(of: okSession)
      else {
        check("a new worktree session in acme-ok", false, "\(store.file.sessions.count) sessions")
        return results
      }
      let okAsked = asked
      check(
        "a new worktree with 准备 on asks 运行仓库 acme-ok 的脚本？ once before the setup runs",
        okAsked == ["运行仓库 acme-ok 的脚本？"], "asked \(okAsked)")
      guard let okRequest = store.spawnRequest(okSession) else {
        check("the session's launch is made after the worktree", false, "\(runs.setups[okSession].debugDescription)")
        return results
      }
      check(
        "the session's own terminal launch runs the setup script before the shell (TS: the first terminal, `before`)",
        (okRequest.args ?? []).joined(separator: " ").contains("tr-setup") && runs.setups[okSession] == .running,
        "args \((okRequest.args ?? []).joined(separator: " ").prefix(200)), state \(String(describing: runs.setups[okSession]))"
      )
      terminals.startHeadless(okSession, okRequest)
      let setupDone = await wait(seconds: 30) {
        (output[okSession] ?? "").contains("setup-out-42") && runs.setups[okSession] == nil
      }
      let marker = FileManager.default.fileExists(atPath: okTree.path + "/setup-marker.txt")
      check(
        "the setup's line and output are in that terminal, it ran in the worktree, and it ended (setup-done)",
        setupDone && marker && (output[okSession] ?? "").contains("[运行 setup 脚本 · .tr/settings.toml]"),
        "out \(clean(output[okSession]).suffix(300)); marker \(marker); state \(String(describing: runs.setups[okSession]))"
      )
      daemon.terminal(okSession).write("echo \"after-$((5*5)).\"; echo \"cli-port=$TR_PORT.\"\r")
      let shellUp = await wait(seconds: 15) { (output[okSession] ?? "").contains("after-25.") }
      check(
        "the shell starts in the same terminal after the setup", shellUp,
        clean(output[okSession]).suffix(200).description)

      // MARK: Setup that fails
      asked = []
      guard let badSession = await newWorktreeSession(store, repo: bad, folder: "p9-bad", agent: .shell),
        let badRequest = store.spawnRequest(badSession)
      else {
        check("a new worktree session in acme-bad", false, "")
        return results
      }
      terminals.startHeadless(badSession, badRequest)
      let failed = await wait(seconds: 30) { runs.setups[badSession] == .failed(code: 3) }
      let badOut = clean(output[badSession])
      check(
        "a failing setup leaves its output and the runner's line in the terminal, and the strip's state 退出码 3",
        failed && badOut.contains("setup-bad-out") && badOut.contains("[setup 脚本失败，退出码 3 · 按回车继续]"),
        "state \(String(describing: runs.setups[badSession])); out \(badOut.suffix(300))")
      check(
        "the strip says the TS's text, with 继续打开终端 for a terminal and 仍然启动 Codex for Codex",
        String(ui: "setup 脚本失败（退出码 \(String(3))），输出留在终端里") == "setup 脚本失败（退出码 3），输出留在终端里"
          && SetupStrip.goOn(.shell) == "继续打开终端" && SetupStrip.goOn(.agent(.codex)) == "仍然启动 Codex",
        "\(SetupStrip.goOn(.shell)) / \(SetupStrip.goOn(.agent(.codex)))")
      if let shots { shootStrip(shots) }
      runs.continueAfterSetup(badSession)
      let goneOn = await wait(seconds: 15) { runs.setups[badSession] == nil }
      daemon.terminal(badSession).write("echo \"bad-after-$((4*4)).\"\r")
      let badShell = await wait(seconds: 15) { (output[badSession] ?? "").contains("bad-after-16.") }
      check(
        "继续 sends ↵ to the waiting runner: the strip goes and the shell starts", goneOn && badShell,
        "state \(String(describing: runs.setups[badSession])); shell \(badShell)")

      // MARK: A launch that is not made keeps the setup for the next one
      guard
        let later = store.create(
          NewSessionRequest(
            project: store.worktree(of: okSession)?.projectId ?? "",
            plan: .existing(path: okTree.path, branch: okTree.branch), agent: .shell, ui: nil, task: nil))
      else {
        check("a second terminal in acme-ok's worktree", false, "")
        return results
      }
      await runs.prepareSetup(later, worktreePath: okTree.path)
      let queued = runs.setups[later]
      // What a prepare that returns before its request (session gone, no program, a restart) did with the setup.
      let aborted = await runs.setupBefore(later, cwd: okTree.path)
      let kept = runs.setups[later]
      await store.prepare(later)
      let laterRequest = store.spawnRequest(later)
      let laterRuns =
        (laterRequest?.args ?? []).joined(separator: " ").contains("tr-setup") && runs.setups[later] == .running
      if let laterRequest { terminals.startHeadless(later, laterRequest) }
      let laterDone = await wait(seconds: 30) {
        (output[later] ?? "").contains("setup-out-42") && runs.setups[later] == nil
      }
      check(
        "a launch that is not made leaves the setup queued; the next launch runs it (then it is under way, then done)",
        queued == .queued && aborted != nil && kept == .queued && laterRuns && laterDone,
        "queued \(String(describing: queued)), after an unmade launch \(String(describing: kept)), next launch runs "
          + "it \(laterRuns), done \(laterDone)")

      // MARK: A settings file that cannot be read
      let lockedTarget = home + "/locked-settings.toml"
      try? "[scripts]\nsetup = \"echo never\"\n".write(toFile: lockedTarget, atomically: true, encoding: .utf8)
      let locked = makeRepo(home + "/repos/acme-locked", setup: "echo never", run: nil, settingsLink: lockedTarget)
      chmod(lockedTarget, 0)
      asked = []
      let lockedSession = await newWorktreeSession(store, repo: locked, folder: "p9-locked", agent: .shell)
      let lockedState = lockedSession.flatMap { runs.setups[$0] }
      let lockedArgs = lockedSession.flatMap { store.spawnRequest($0)?.args } ?? []
      var reason = ""
      if case .skipped(let why) = lockedState { reason = why }
      check(
        "a .tr/settings.toml that cannot be read says why under the session (知道了) and the terminal starts without setup",
        !reason.isEmpty && asked.isEmpty && !lockedArgs.isEmpty
          && !lockedArgs.joined(separator: " ").contains("tr-setup"),
        "state \(String(describing: lockedState)), asked \(asked), args \(lockedArgs.joined(separator: " ").prefix(80))"
      )
      chmod(lockedTarget, 0o644)
      if let lockedSession { runs.dismissSetupNote(lockedSession) }

      // MARK: Run / stop
      runs.refresh(okTree.path)
      _ = await wait(seconds: 10) { runCommand(store, okSession) != nil }
      check(
        "the Run button is there for a worktree whose .tr/settings.toml has run, not for one without",
        runCommand(store, okSession)?.contains("exec sleep 600") == true
          && ScriptRuns.shared.info(store.worktree(of: badSession)?.path ?? "")?.scripts.run == nil,
        "ok \(runCommand(store, okSession) ?? "nil")")
      var shown: [String] = []
      check(
        "before a run the button starts it", action(store, okSession) == .start,
        "\(action(store, okSession))")
      // The pane that `show` mounts prepares the session at the same time (MainWindow's `.task { prepare }`).
      await runs.press(worktree: okTree, .start) { id in
        shown.append(id)
        Task { await store.prepare(id) }
      }
      guard let runSession = runs.runSession(of: okTree.id), let runRequest = store.spawnRequest(runSession) else {
        check("▶ makes a run session with a launch", false, "shown \(shown)")
        return results
      }
      terminals.startHeadless(runSession, runRequest)
      let started = await wait(seconds: 20) { pid(output[runSession]) != nil }
      let runPid = pid(output[runSession])
      let saved = store.session(runSession)
      let assigned = await store.portEnv(okTree.path)["TR_PORT"] ?? "none"
      check(
        "▶ adds a plain terminal session titled run in the worktree, shows it and runs the run script with its TR_PORT",
        started && runPid.map { kill($0, 0) == 0 } == true && saved?.kind == .shell && saved?.title == "run"
          && saved?.runScript == true && shown == [runSession]
          && (output[runSession] ?? "").contains("run-port=\(assigned).")
          && (runRequest.args ?? [])
            == ScriptLaunch.runShellArgs(runCommand(store, okSession) ?? ""),
        "pid \(runPid.map(String.init) ?? "none"), title \(saved?.title ?? "nil"), shown \(shown), "
          + "port \(assigned), out \(clean(output[runSession]).suffix(200))")
      check(
        "while it runs: ▶ shows it from another session, ■ stops it in the run session",
        runs.isRunning(runSession) && action(store, okSession) == .show && action(store, runSession) == .stop
          && RunScriptButton.title(.stop, command: "pnpm dev --port $TR_PORT", port: 4173)
            == "停止 run 脚本 · pnpm dev --port $TR_PORT · TR_PORT 4173",
        "running \(runs.isRunning(runSession)), from ok \(action(store, okSession)), in run \(action(store, runSession))"
      )
      if let shots { shootButton(shots, store, runSession, name: "144E") }
      shown = []
      await runs.press(worktree: okTree, .show) { shown.append($0) }
      check("show selects the run session", shown == [runSession], "\(shown)")
      await runs.press(worktree: okTree, .stop) { _ in }
      let stopped = await wait(seconds: 10) {
        runPid.map { kill($0, 0) != 0 } == true && !runs.isRunning(runSession)
      }
      check(
        "■ ends the script's process and the button goes back to ▶",
        stopped && action(store, runSession) == .start,
        "pid \(runPid.map(String.init) ?? "none") alive \(runPid.map { kill($0, 0) == 0 } ?? false), "
          + "running \(runs.isRunning(runSession))")
      if let shots { shootButton(shots, store, okSession, name: "144D") }
      let waits = await runs.runLaunch(runSession, cwd: okTree.path)
      check(
        "a run session gets no launch by itself (it waits for ▶ after a relaunch)", waits == nil,
        "launch \(waits.map { $0.argv.joined(separator: " ") } ?? "nil")")

      // ▶ again: the same session runs it again.
      let before = (output[runSession] ?? "").count
      // With the pane's prepare and another restart racing it.
      let racing = Task { await store.restart(runSession) }
      await runs.press(worktree: okTree, .start) { id in Task { await store.prepare(id) } }
      await racing.value
      if let again = store.spawnRequest(runSession) { terminals.startHeadless(runSession, again) }
      let rerun = await wait(seconds: 20) { pid(String((output[runSession] ?? "").dropFirst(before))) != nil }
      let rerunPid = pid(String((output[runSession] ?? "").dropFirst(before)))
      check(
        "▶ again reruns the script in the same run session (no second one), with prepares racing it",
        rerun && store.file.sessions.filter { $0.runScript }.count == 1 && runs.isRunning(runSession),
        "rerun \(rerun), run sessions \(store.file.sessions.filter { $0.runScript }.count)")
      await runs.press(worktree: okTree, .stop) { _ in }
      _ = await wait(seconds: 10) { rerunPid.map { kill($0, 0) != 0 } ?? true }

      // MARK: GUI TR_PORT
      let cliPort = firstMatch(output[okSession], /cli-port=(\d+)\./)
      let gui = try? await GuiLaunchPrep.prepare(
        GuiLaunch(sessionId: "s-gui-port-check", cwd: okTree.path, agent: .claude), resume: nil,
        hooks: terminals.hooks, durable: true, portEnv: await store.portEnv(okTree.path))
      check(
        "a GUI session's launch environment has TR_PORT equal to the CLI terminal's of the same worktree",
        cliPort != nil && gui?.env["TR_PORT"] == cliPort,
        "cli \(cliPort ?? "none"), gui \(gui?.env["TR_PORT"] ?? "none")")
      terminals.hooks.closed("s-gui-port-check")

      // Leave nothing running.
      for id in [okSession, badSession, runSession, later] + (lockedSession.map { [$0] } ?? []) { terminals.close(id) }
      await daemon.connection.shutdown(killSessions: true)
      return results
    }

    // MARK: - Helpers

    /// The `run` script the toolbar's button is there for (SessionToolbar's condition).
    private static func runCommand(_ store: WorkspaceStore, _ shown: String) -> String? {
      store.worktree(of: shown).flatMap { ScriptRuns.shared.info($0.path)?.scripts.run }
    }

    private static func action(_ store: WorkspaceStore, _ shown: String) -> ScriptRuns.RunAction {
      let worktree = store.worktree(of: shown)
      let run = worktree.flatMap { ScriptRuns.shared.runSession(of: $0.id) }
      return ScriptRuns.action(running: ScriptRuns.shared.isRunning(run), runIsShown: run == shown)
    }

    /// A git repository with one commit holding `.tr/settings.toml`.
    /// `settingsLink`: `.tr/settings.toml` is a symlink to that file instead.
    private static func makeRepo(_ dir: String, setup: String, run: String?, settingsLink: String? = nil) -> String {
      try? FileManager.default.createDirectory(atPath: dir + "/.tr", withIntermediateDirectories: true)
      var toml = "[scripts]\nsetup = \(quote(setup))\n"
      if let run { toml += "run = \(quote(run))\n" }
      if let settingsLink {
        try? FileManager.default.createSymbolicLink(
          atPath: dir + "/.tr/settings.toml", withDestinationPath: settingsLink)
      } else {
        try? toml.write(toFile: dir + "/.tr/settings.toml", atomically: true, encoding: .utf8)
      }
      git(dir, ["init", "-q", "-b", "main"])
      git(dir, ["add", "-A"])
      git(dir, ["-c", "user.name=w", "-c", "user.email=w@w", "commit", "-q", "-m", "start"])
      return dir
    }

    /// A TOML basic string.
    private static func quote(_ text: String) -> String {
      "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// 新 worktree with 准备 on, as the sheet's 创建 asks for it; returns once its launch is made.
    private static func newWorktreeSession(
      _ store: WorkspaceStore, repo: String, folder: String, agent: AgentKind
    ) async -> String? {
      guard let project = store.addProject(repo) else { return nil }
      let git = await store.newSessionGit(project)
      guard !git.worktreesDir.isEmpty,
        let id = store.create(
          NewSessionRequest(
            project: project,
            plan: .worktree(
              path: git.worktreesDir + "/" + folder, branch: "p9/" + folder, base: "main", folder: folder,
              prepare: true),
            agent: agent, ui: nil, task: nil))
      else { return nil }
      _ = await wait(seconds: 30) { !store.isMakingWorktree(id) && store.spawnRequest(id) != nil }
      return id
    }

    /// The `run-pid=<n>.` the run script prints.
    private static func pid(_ text: String?) -> Int32? { firstMatch(text, /run-pid=(\d+)\./).flatMap { Int32($0) } }

    private static func firstMatch(_ text: String?, _ regex: Regex<(Substring, Substring)>) -> String? {
      text?.firstMatch(of: regex).map { String($0.1) }
    }

    /// The stream without escape sequences, for the report.
    private static func clean(_ text: String?) -> String {
      (text ?? "").replacing(/\u{1B}(\[[0-9;?]*[ -\/]*[@-~]|\][^\u{07}]*\u{07})/, with: "")
    }

    @discardableResult
    private static func git(_ dir: String, _ args: [String]) -> Int32 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", dir] + args
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try? process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }

    private static func wait(seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: - Shots

    /// 144C: the strip under the terminal at the surface's width (1128 + 20 on each side), for a Codex session.
    private static func shootStrip(_ dir: String) {
      let strip = SetupStrip.strip(
        glyph: AnyView(StatusGlyph(status: .error, size: 11.5)),
        text: String(ui: "setup 脚本失败（退出码 \(String(1))），输出留在终端里")
      ) {
        Button(SetupStrip.goOn(.agent(.codex))) {}
      }
      shoot(dir, "144C-strip", size: NSSize(width: 1168, height: 120)) {
        VStack(spacing: 0) {
          Color.clear
          strip
        }
        .background(Color(nsColor: .windowBackgroundColor))
      }
    }

    /// 144D / 144E: the Run button as the shown session sees it (the toolbar's glass does not draw off screen, so the
    /// button's own bordered look stands for it).
    private static func shootButton(
      _ dir: String, _ store: WorkspaceStore, _ session: String, name: String
    ) {
      shoot(dir, "\(name)-button", size: NSSize(width: 200, height: 80)) {
        HStack {
          RunScriptButton(session: session) { _ in }
            .controlSize(.large)
            .labelStyle(.iconOnly)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(store)
      }
    }

    private static func shoot(_ dir: String, _ name: String, size: NSSize, _ content: () -> some View) {
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(rootView: content().frame(width: size.width, height: size.height))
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
          to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("\(name)-\(suffix).png")))
        window.close()
      }
    }
  }
#endif
