// Debug builds only: `-WaviLifecycleCheck <out.json>` (with `-WaviProfile <dir>`: it adds a project to that profile's
// workspace, starts terminals in its daemon and kills that daemon) checks the daemon's recovery and the quit's parts
// (ROADMAP N4 P2), then quits (0 when every check passed). Two parts:
// - Pure: the restart backoff; what an errored agent session's bar offers (重新启动 on its conversation after an exit,
//   重试这一轮 after a failed turn, no 让 agent 修复 for a plan limit); a choice menu or a confirmation over the input
//   line refuses the bar's sends; window-state.json's coordinates round-trip.
// - Along the real path, with a terminal session shown in a window of its own: its disk snapshot is painted before its
//   process starts; killing the daemon keeps its screen, marks it lost and starts a new daemon; 全部恢复 starts a new
//   process in the same view under 「[终端进程已重启]」; a Claude Code session's reported conversation id is saved and
//   its next launch resumes it; a running session counts for 退出并结束所有会话's question; its title comes from its
//   first prompt, then from the agent's own name, never over a rename or on a terminal (PRD F2); a session taken as
//   held that the daemon does not have, its folder deleted, gives way in the main window to the launch-issue bar once
//   its preparation gives up; moving the main window writes window-state.json.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum LifecycleCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// `-WaviLifecycleShots <dir>`: the bars drawn off screen in both appearances, for comparing with Figma 140A / 140B.
    private static var shots: String?
    private static var guis: GuiSessions?

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviLifecycleCheck") else { return }
      shots = defaults.string(forKey: "WaviLifecycleShots")
      self.guis = guis
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = pure()
          results += await live(store, terminals, profiled: defaults.string(forKey: "WaviProfile") != nil)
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
      let delays = [1, 2, 3, 7, 8].map { Terminals.restartDelay(recentCrashes: $0) }
      check(
        "a daemon that keeps dying is started again after 0.5 s, 1 s, 2 s, … up to 30 s",
        delays == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(30), .seconds(30)], "\(delays)")

      func state(_ kind: AgentKind, _ status: WaviKit.SessionStatus, _ phase: AgentPhase, _ action: String?)
        -> SessionState
      {
        var state = SessionState(kind: kind, now: 0, options: SessionState.Options(phase: phase))
        state.status = status
        state.currentAction = action
        return state
      }
      let claude = AgentKind.agent(.claude)
      let exited = AgentErrorSteps.of(state(claude, .error, .exited, nil), limitNote: nil)
      let failed = AgentErrorSteps.of(state(claude, .error, .ready, "pnpm build 失败 · 2 个错误"), limitNote: nil)
      let limited = AgentErrorSteps.of(
        state(claude, .error, .ready, "rate_limit"), limitNote: "Claude 额度用完 · 17:22 恢复")
      let idle = AgentErrorSteps.of(state(claude, .idle, .ready, nil), limitNote: nil)
      let shell = AgentErrorSteps.of(state(.shell, .error, .exited, nil), limitNote: nil)
      check(
        "an agent that exited: 进程异常退出, 重新启动 on its conversation and 让 agent 修复",
        exited == AgentErrorSteps(summary: "进程异常退出", canFix: true, retry: .resume), "\(String(describing: exited))")
      check(
        "a failed turn: its error, 重试这一轮 and 让 agent 修复",
        failed == AgentErrorSteps(summary: "pnpm build 失败 · 2 个错误", canFix: true, retry: .continue),
        "\(String(describing: failed))")
      check(
        "a plan limit: the reset time and 重试这一轮, no 让 agent 修复; no bar for an idle agent or a terminal",
        limited == AgentErrorSteps(summary: "Claude 额度用完 · 17:22 恢复", canFix: false, retry: .continue)
          && idle == nil && shell == nil,
        "limited \(String(describing: limited)), idle \(String(describing: idle)), shell \(String(describing: shell))")
      let fix = AgentErrorSteps.fixPrompt("pnpm build 失败", lang: .zh)
      check(
        "让 agent 修复 types one line marked as Wavi's with the error in it",
        fix == "（来自 Wavi）刚才出错了（pnpm build 失败）。请先找出原因并修复，然后继续之前的任务。", fix)

      let menu =
        "Some output\n What do you want to do?\n ❯ 1. Stop and wait for limit to reset\n   2. Upgrade\n"
        + " Enter to confirm · Esc to cancel"
      let trust = "Quick safety check\n❯ 1. Yes, I trust this folder\n  2. No, exit"
      let prompt = "> \n? for shortcuts"
      let refusals = [
        SendProtocol.refusal(claude, screen: menu), SendProtocol.refusal(claude, screen: trust),
        SendProtocol.refusal(claude, screen: prompt), SendProtocol.refusal(.agent(.gemini), screen: menu),
      ].map { $0?.text(.zh) }
      check(
        "a choice menu or a confirmation over the input line refuses the bar's sends (Claude Code, Codex)",
        refusals == ["终端里有选择框，请先在终端中处理", "终端里有确认框，请先在终端中处理", nil, nil], "\(refusals)")

      let frame = NSRect(x: 120, y: 80, width: 1000, height: 700)
      let round = WindowCoordinates.appKit(WindowCoordinates.electron(frame))
      let primary = NSScreen.screens.first?.frame.height ?? 0
      check(
        "window-state.json keeps Electron's coordinates (top-left origin) and reads back to the same frame",
        round == frame && WindowCoordinates.electron(frame).y == Double(primary - frame.maxY),
        "\(frame) → \(WindowCoordinates.electron(frame)) → \(round)")
      return results
    }

    // MARK: The real path

    private static func live(_ store: WorkspaceStore, _ terminals: Terminals, profiled: Bool) async -> [Result] {
      guard profiled, !store.isPreview else {
        return [Result(check: "live", pass: false, detail: "launch with -WaviProfile <throwaway dir>")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(seconds: 20) {
        if case .ready = terminals.phase { return store.loaded && terminals.hooks.status != nil }
        return false
      }
      guard case .ready(let first) = terminals.phase, let status = terminals.hooks.status else {
        return [Result(check: "live", pass: false, detail: "phase \(terminals.phase), loaded \(store.loaded)")]
      }
      let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-lifecycle-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
      guard let project = store.addProject(folder),
        let shell = store.create(
          NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil)),
        let claude = store.create(
          NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .cli, task: nil))
      else { return [Result(check: "live", pass: false, detail: "could not add a project and its sessions")] }

      // Resume: the id a SessionStart hook reports is saved; the next launch carries it.
      await store.prepare(claude)
      let fresh = store.spawnRequest(claude)?.args?.last ?? ""
      store.noteAgentSessionId(claude, "0f8b1c2e-lifecycle")
      store.noteAgentSessionId(shell, "0f8b1c2e-lifecycle")
      await store.restart(claude)
      let resumed = store.spawnRequest(claude)?.args?.last ?? ""
      await store.flush()
      let saved = disk()?.sessions.first { $0.id == claude }?.agentSessionId
      check(
        "a Claude Code session's reported conversation id is saved (not a terminal's) and its next launch resumes it",
        !fresh.contains("--resume") && resumed.contains("'--resume' '0f8b1c2e-lifecycle'")
          && saved == "0f8b1c2e-lifecycle" && store.session(shell)?.agentSessionId == nil,
        "first launch resumes \(fresh.contains("--resume")), next \(resumed.contains("0f8b1c2e-lifecycle")), saved "
          + "\(saved ?? "none"), terminal \(store.session(shell)?.agentSessionId ?? "none")")

      // A running session counts for 退出并结束所有会话's question.
      let before = store.activeSessionCount()
      status.signal(claude, .launch)
      status.handle(claude, .sessionStart(agentSessionId: "0f8b1c2e-lifecycle"))
      status.handle(claude, .promptSubmit(prompt: "work"))
      let during = store.activeSessionCount()
      check(
        "退出并结束所有会话 asks about the sessions running or waiting: none, then the one working",
        before == 0 && during == 1, "before \(before), working \(during)")

      // The title (PRD F2): the first prompt above, then the agent's own name, never over a rename or on a terminal.
      let fromPrompt = store.session(claude)
      status.handle(claude, .agentTitle(title: "Fix login API"))
      let fromAgent = store.session(claude)
      status.handle(claude, .promptSubmit(prompt: "second prompt"))
      let afterSecond = store.session(claude)?.title
      store.renameSession(claude, "我的名字")
      status.handle(claude, .agentTitle(title: "Another name"))
      status.handle(shell, .agentTitle(title: "Shell name"))
      await store.flush()
      let named = disk()?.sessions.first { $0.id == claude }
      check(
        "a session is titled by its first prompt, then by the agent's own name; a rename and a terminal keep theirs",
        fromPrompt?.title == "work" && fromPrompt?.titleSource == .prompt && fromAgent?.title == "Fix login API"
          && fromAgent?.titleSource == .agent && afterSecond == "Fix login API" && named?.title == "我的名字"
          && named?.titleSource == .user && store.session(shell)?.title == WorkspaceStore.defaultTitle(.shell),
        "prompt \(fromPrompt?.title ?? "nil") \(String(describing: fromPrompt?.titleSource)), agent "
          + "\(fromAgent?.title ?? "nil"), second \(afterSecond ?? "nil"), saved \(named?.title ?? "nil") "
          + "\(String(describing: named?.titleSource)), terminal \(store.session(shell)?.title ?? "nil")")

      // The cold path: the screen on disk is painted before the process starts.
      let snapshot = "RESTORE-MARK-42 \u{1b}[31m红\u{1b}[0m\r\n"
      try? FileManager.default.createDirectory(atPath: TerminalSnapshots.dir, withIntermediateDirectories: true)
      try? OrderedJSON.object(JSONObject([("cols", .number(80)), ("rows", .number(24)), ("data", .string(snapshot))]))
        .stringify().write(
          toFile: (TerminalSnapshots.dir as NSString).appendingPathComponent("\(shell).json"), atomically: true,
          encoding: .utf8)
      await store.prepare(shell)
      guard let request = store.spawnRequest(shell) else {
        return results + [Result(check: "live", pass: false, detail: "no launch for the terminal")]
      }
      let window = NSWindow(
        contentRect: NSRect(x: -3000, y: -3000, width: 800, height: 500), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: TerminalPane(session: shell, request: request, takesFocus: false).environment(terminals))
      window.orderBack(nil)
      let painted = await wait(seconds: 5) { terminalText(shell)?.contains("RESTORE-MARK-42") == true }
      let running = await wait(seconds: 10) {
        if case .running = first.terminal(shell).state { return true }
        return false
      }
      let order = terminalText(shell)
      check(
        "a session the daemon does not hold paints its last screen from disk, then its process starts",
        painted && running,
        "painted \(painted), running \(running), text \(order?.prefix(80).debugDescription ?? "none")")

      // A second terminal that no pane shows: 全部恢复 starts it too, with no pane.
      let hidden = store.create(NewSessionRequest(project: project, plan: .current, agent: .shell, ui: nil, task: nil))
      if let hidden {
        await store.prepare(hidden)
        if let hiddenRequest = store.spawnRequest(hidden) { terminals.startHeadless(hidden, hiddenRequest) }
      }
      first.terminal(shell).write("echo BEFORE-$((3+4))\r")
      let typed = await wait(seconds: 5) { terminalText(shell)?.contains("BEFORE-7") == true }

      // The daemon dies.
      let oldPid = first.connection.welcome?.pid ?? 0
      kill(pid_t(oldPid), SIGKILL)
      let lost = await wait(seconds: 5) { terminals.lost.contains(shell) }
      let back = await wait(seconds: 10) {
        if case .ready(let daemon) = terminals.phase { return daemon !== first }
        return false
      }
      guard case .ready(let second) = terminals.phase else {
        return results + [Result(check: "a new daemon", pass: false, detail: "phase \(terminals.phase)")]
      }
      let newPid = second.connection.welcome?.pid ?? 0
      let kept = terminalText(shell)?.contains("BEFORE-7") == true
      check(
        "a daemon killed mid-session: its session is lost (全部恢复), its screen stays, a new daemon is started",
        typed && lost && back && newPid != oldPid && newPid > 0 && kept
          && terminals.lost.filter { store.session($0) != nil } == Set([shell, hidden].compactMap { $0 }),
        "typed \(typed), lost \(terminals.lost), new daemon \(back) (\(oldPid) → \(newPid)), screen kept \(kept)")

      shoot("140A", LaunchIssueBar(session: shell), store, terminals, status)
      await terminals.recoverAll(store)
      let restarted = await wait(seconds: 10) {
        if case .running = second.terminal(shell).state { return true }
        return false
      }
      let paneless = hidden.map { !hasTerminalView($0) } ?? false
      let hiddenBack = await wait(seconds: 10) {
        guard let hidden else { return false }
        if case .running = second.terminal(hidden).state { return true }
        return false
      }
      check(
        "全部恢复 also starts the lost session no pane shows", paneless && hiddenBack,
        "no view \(paneless), state \(hidden.map { "\(second.terminal($0).state)" } ?? "no session")")
      second.terminal(shell).write("echo AFTER-$((4+5))\r")
      let after = await wait(seconds: 5) { terminalText(shell)?.contains("AFTER-9") == true }
      // A wide character is followed by an empty cell in the buffer's text.
      let text = (terminalText(shell) ?? "").replacingOccurrences(of: "\0", with: "")
      check(
        "全部恢复 starts a new process in the same view: the old screen, 「[终端进程已重启]」, then the new shell",
        terminals.lost.isEmpty && restarted && after && text.contains("BEFORE-7") && text.contains("[终端进程已重启]")
          && (text.range(of: "BEFORE-7")?.lowerBound ?? text.endIndex)
            < (text.range(of: "[终端进程已重启]")?.lowerBound ?? text.startIndex),
        "lost \(terminals.lost), running \(restarted), typed \(after), text "
          + String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)).debugDescription)

      // A failed turn's bar (Figma 140B).
      status.handle(claude, .stopFailure(message: "pnpm build 失败 · 2 个错误", reason: "server_error"))
      shoot("140B", LaunchIssueBar(session: claude), store, terminals, status)

      // A session taken as held that the daemon does not have, its folder deleted, shown in the main window: the
      // attach misses and the preparation gives up, so it stops counting as held, its terminal is idle with no view
      // left attaching, and the pane shows 项目目录不存在 (8218dac5). Made, deleted and marked with no await between, so
      // nothing prepares it while its folder is still there.
      let goneFolder = (NSTemporaryDirectory() as NSString).appendingPathComponent(
        "wavi-lifecycle-gone-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(atPath: goneFolder, withIntermediateDirectories: true)
      let gone = store.addProject(goneFolder).flatMap {
        store.create(NewSessionRequest(project: $0, plan: .current, agent: .agent(.claude), ui: .cli, task: nil))
      }
      try? FileManager.default.removeItem(atPath: goneFolder)
      if let gone {
        terminals.markHeld(gone)
        StatusPreview.window?.selection.wrappedValue = .session(gone)
        StatusPreview.window?.selectedTab.wrappedValue = gone
      }
      let gonePath = gone.flatMap { store.worktree(of: $0)?.path } ?? goneFolder
      let goneLine = "项目目录不存在：\(gonePath)"
      func goneState() -> DaemonTerminal.State? {
        guard let gone, case .ready(let daemon) = terminals.phase else { return nil }
        return daemon.terminal(gone).state
      }
      let gaveWay = await wait(seconds: 10) {
        guard let gone else { return false }
        return !terminals.isHeld(gone) && goneState() == .idle && !hasTerminalView(gone)
          && terminals.issues.issues[gone] == .cwdMissing(gonePath) && LaunchIssueBar.drawn[gone]?.summary == goneLine
      }
      check(
        "a held session the daemon does not have, its folder gone: once its preparation gives up it is no longer held, "
          + "its terminal is idle with no view attaching, and the pane shows 项目目录不存在",
        gaveWay && gone.map { store.spawnRequest($0) == nil } == true,
        "held \(gone.map(terminals.isHeld) ?? true), state \(goneState().map { "\($0)" } ?? "none"), view "
          + "\(gone.map(hasTerminalView) ?? false), issue \(String(describing: terminals.issues.issues[gone ?? ""])), "
          + "bar \(LaunchIssueBar.drawn[gone ?? ""]?.summary ?? "none"), "
          + "launch \(gone.map { store.spawnRequest($0) != nil } ?? false)")

      // The main window's frame goes to window-state.json once moves settle.
      if let main = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0 !== window }) {
        let target = NSRect(x: 140, y: 120, width: 1100, height: 720)
        main.setFrame(target, display: true)
        let file = (AppProfile.dir as NSString).appendingPathComponent("window-state.json")
        let expected = SavedWindowState(
          bounds: WindowCoordinates.electron(main.frame), maximized: false, fullScreen: false
        ).fileText
        let written = await wait(seconds: 3) { (try? String(contentsOfFile: file, encoding: .utf8)) == expected }
        check(
          "moving the main window writes window-state.json within a second", written,
          "expected \(expected), file \((try? String(contentsOfFile: file, encoding: .utf8)) ?? "none")")
      } else {
        check("moving the main window writes window-state.json", false, "no main window")
      }

      window.close()
      store.remove([shell, claude] + [hidden, gone].compactMap { $0 })
      await store.flush()
      return results
    }

    /// Writes `<shots>/<name>-light.png` and `-dark.png` of a bar, 1100 pt wide, drawn in a window off screen.
    private static func shoot(
      _ name: String, _ bar: LaunchIssueBar, _ store: WorkspaceStore, _ terminals: Terminals, _ status: StatusStore
    ) {
      guard let shots, let guis else { return }
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(
          rootView: bar.padding(.top, 16).frame(width: 1100).background(Color(nsColor: .sessionColumn))
            .environment(terminals).environment(store).environment(status).environment(guis))
        let window = NSWindow(
          contentRect: NSRect(x: -4000, y: -4000, width: 1100, height: 120), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.frame.size = host.fittingSize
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
