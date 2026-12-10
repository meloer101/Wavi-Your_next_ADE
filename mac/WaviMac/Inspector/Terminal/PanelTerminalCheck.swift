// Debug builds only: `-WaviTerminalPanelCheck <out.json>` with `-WaviProfile <dir>` and `-WaviInspector terminal` checks
// the right panel's 终端 view on real data, then quits (0 when every check passed). The profile's workspace.json has a
// project whose session (a plain terminal) is in a linked worktree; it is the active one. Run it twice:
// - First run (the daemon holds no panel shell): the view opens one shell under `panel-<worktreeId>-1`; `pwd -P` typed
//   into it prints the worktree's real path; the session's own terminal keeps its own screen; `$TR_PORT` in both is
//   the port RepoScriptsService assigns to the worktree. It also starts a panel
//   shell of a worktree the workspace does not have (`panel-gone-1`) and writes its pid to `panel-gone.pid` in the out
//   file's folder. Both are
//   left running.
// - Second run (the daemon holds them): the view takes the shell in again (reattached with the first run's screen, no
//   second shell), and `panel-gone-1` was ended at launch. Then the tab is closed (its shell ends) and the daemon is
//   shut down with every session.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum PanelTerminalCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// Printed by the panel shell (typed as `$((6*7))`, so only the output has it).
    private static let panelMarker = "panel-check-42"
    private static let sessionMarker = "session-check-25"
    private static let goneId = "panel-gone-1"

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviTerminalPanelCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(
            store, terminals, pidFile: (path as NSString).deletingLastPathComponent + "/panel-gone.pid",
            profiled: defaults.string(forKey: "WaviProfile") != nil)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ terminals: Terminals, pidFile: String, profiled: Bool) async
      -> [Result]
    {
      guard profiled, !store.isPreview else {
        return [Result(check: "panel terminal", pass: false, detail: "launch with -WaviProfile, without -WaviPreview")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(seconds: 15) { store.loaded }
      var daemon: DaemonTerminals?
      for _ in 0..<50 where daemon == nil {
        if case .ready(let ready) = terminals.phase { daemon = ready } else { await settle() }
      }
      guard let daemon, let session = store.activeSession, let worktree = store.worktree(of: session),
        !worktree.isMain
      else {
        return [
          Result(
            check: "panel terminal", pass: false,
            detail: "daemon \(daemon != nil) (\(terminals.phase)), active \(store.activeSession ?? "none") "
              + "in a linked worktree: \(store.activeSession.flatMap(store.worktree(of:)).map { !$0.isMain } ?? false)")
        ]
      }
      let panel = terminals.panel
      let expected = PanelTerminalId.make(worktree.id, 1)
      if terminals.isHeld(expected) {
        await relaunch(panel, terminals, daemon, worktree.id, expected, pidFile: pidFile, check: check)
      } else {
        await first(panel, daemon, worktree, session, expected, pidFile: pidFile, check: check)
        await ports(store, daemon, worktree, panel: panel.tabs(worktree.id).active, session: session, check: check)
      }
      return results
    }

    // MARK: First run

    private static func first(
      _ panel: PanelTerminals, _ daemon: DaemonTerminals, _ worktree: PersistedWorktree, _ session: String,
      _ expected: String, pidFile: String, check: (String, Bool, String) -> Void
    ) async {
      let opened = await wait(seconds: 15) {
        panel.tabs(worktree.id).active.map { running(daemon.terminal($0)) } ?? false
      }
      let tabs = panel.tabs(worktree.id)
      guard opened, let id = tabs.active else {
        check("the view opens a shell in the session's worktree", false, "tabs \(tabs.ids)")
        return
      }
      let ref = PanelTerminalId.parse(id)
      check(
        "the shell's id is panel-terminal.ts's form and not a session's",
        id == expected && ref == PanelTerminalId.Ref(worktreeId: worktree.id, n: 1) && id != session
          && !PanelTerminalId.isPanel(session) && tabs.ids == [id],
        "panel \(id), session \(session), tabs \(tabs.ids)")

      let real = URL(fileURLWithPath: worktree.path).resolvingSymlinksInPath().path
      daemon.terminal(id).write("pwd -P; echo panel-check-$((6*7))\r")
      let printed = await wait(seconds: 10) { flat(id).contains(panelMarker) }
      check(
        "the shell starts in the worktree: pwd -P shows its real path", printed && flat(id).contains(real),
        "worktree \(real), screen has it: \(flat(id).contains(real)), marker: \(printed)")

      let sessionTerminal = daemon.terminal(session)
      let sessionUp = await wait(seconds: 15) { running(sessionTerminal) }
      if sessionUp { sessionTerminal.write("echo session-check-$((5*5))\r") }
      let sessionPrinted = await wait(seconds: 10) { flat(session).contains(sessionMarker) }
      check(
        "the session's own terminal is unaffected (its own process and screen)",
        sessionUp && sessionPrinted && !flat(session).contains(panelMarker) && !flat(id).contains(sessionMarker)
          && pid(sessionTerminal) != pid(daemon.terminal(id)),
        "session running \(sessionUp), prints its own: \(sessionPrinted), panel output in the session: "
          + "\(flat(session).contains(panelMarker)), session output in the panel: \(flat(id).contains(sessionMarker))")

      // A panel shell of a worktree that is not in the workspace, for the second run's launch sweep.
      let gone = daemon.terminal(goneId)
      gone.start(
        HostSpawnRequest(
          id: goneId, cwd: worktree.path, agent: "shell", baseEnv: ProcessInfo.processInfo.environment, cols: 80,
          rows: 24),
        held: false)
      let goneUp = await wait(seconds: 10) { running(gone) }
      if let goneProcess = pid(gone) { try? "\(goneProcess)".write(toFile: pidFile, atomically: true, encoding: .utf8) }
      check(
        "first run leaves the shells running for the relaunch", goneUp && running(daemon.terminal(id)),
        "\(goneId) running \(goneUp), pid \(pid(gone).map(String.init) ?? "none")")
    }

    /// TR_PORT (PRD F4): the panel shell and the session's terminal of the worktree both have the port
    /// RepoScriptsService assigns to the worktree's real path.
    private static func ports(
      _ store: WorkspaceStore, _ daemon: DaemonTerminals, _ worktree: PersistedWorktree, panel: String?,
      session: String, check: (String, Bool, String) -> Void
    ) async {
      let assigned = await store.portEnv(worktree.path)["TR_PORT"]
      var shown: [String: Bool] = [:]
      for id in [panel, session].compactMap(\.self) {
        daemon.terminal(id).write("echo tr-port=$TR_PORT.\r")
        shown[id] = await wait(seconds: 10) { assigned.map { flat(id).contains("tr-port=\($0).") } ?? false }
      }
      check(
        "TR_PORT in the panel shell and in the session's CLI terminal is the worktree's assigned port",
        assigned != nil && panel.map { shown[$0] == true } == true && shown[session] == true,
        "assigned \(assigned ?? "none"), panel \(panel.flatMap { shown[$0] }.map(String.init) ?? "no tab"), "
          + "session \(shown[session] == true)")
    }

    // MARK: Second run

    private static func relaunch(
      _ panel: PanelTerminals, _ terminals: Terminals, _ daemon: DaemonTerminals, _ worktreeId: String,
      _ expected: String, pidFile: String, check: (String, Bool, String) -> Void
    ) async {
      let back = await wait(seconds: 15) { running(daemon.terminal(expected)) && flat(expected).contains(panelMarker) }
      let tabs = panel.tabs(worktreeId)
      check(
        "after a relaunch the panel shell is reattached (Electron reattaches it), with its screen and no second shell",
        back && tabs.ids == [expected] && tabs.active == expected,
        "held \(terminals.isHeld(expected)), running \(running(daemon.terminal(expected))), earlier output on screen "
          + "\(flat(expected).contains(panelMarker)), tabs \(tabs.ids)")

      let gonePid = (try? String(contentsOfFile: pidFile, encoding: .utf8)).flatMap { Int32($0) }
      let ended = await wait(seconds: 10) { gonePid.map { kill($0, 0) != 0 } ?? false }
      check(
        "a panel shell of a worktree no longer in the workspace is ended at launch", ended,
        "pid \(gonePid.map(String.init) ?? "none") gone: \(ended)")

      let shellPid = pid(daemon.terminal(expected))
      panel.close(expected)
      let closed = await wait(seconds: 10) {
        panel.tabs(worktreeId).ids.isEmpty && (shellPid.map { kill($0, 0) != 0 } ?? false)
      }
      check(
        "closing the tab ends its shell", closed,
        "tabs \(panel.tabs(worktreeId).ids), pid \(shellPid.map(String.init) ?? "none")")

      await daemon.connection.shutdown(killSessions: true)
    }

    // MARK: Helpers

    private static func running(_ terminal: DaemonTerminal) -> Bool { pid(terminal) != nil }

    private static func pid(_ terminal: DaemonTerminal) -> Int32? {
      if case .running(let pid) = terminal.state { return Int32(pid) }
      return nil
    }

    /// The terminal's text with its line breaks taken out (a long path wraps in the narrow panel) and the empty cell
    /// after each wide (CJK) character.
    private static func flat(_ id: String) -> String {
      (terminalText(id) ?? "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        .replacingOccurrences(of: "\0", with: "")
    }

    private static func wait(seconds: Int, _ done: () -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(300)) }
  }
#endif
