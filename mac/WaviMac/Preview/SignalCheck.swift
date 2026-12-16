// Debug builds only: `-WaviSignalCheck <out.json>` (with `-WaviProfile <dir>`, so the daemon and workspace are a
// throwaway's) checks what the terminals tell the live status (SessionSignals, ROADMAP N4 P1), then quits (0 when every
// check passed). Two parts:
// - On a StatusStore of its own with the screen and the clock injected: a Claude trust dialog on screen after output
//   blocks the session (等你处理, 等你确认：信任此文件夹) and the agent's UI releases it on the tick; a lost Stop heals
//   once the `✳` title has said idle for the heal time; a Claude session up with no hook is `hooksSilent` (the toolbar's
//   状态仅按标题判断) until its first hook event; the start watchdog's timeout is that signal; OSC 7501's query is
//   answered and its reports drive an OpenCode session; the sessions that need you are the collapsed sidebar's count.
// - Along the real path (the daemon's PTY → DaemonTerminals.onText → SessionSignals → the window's StatusStore), with
//   headless sessions that run a script instead of an agent: OSC 7501 query, working and idle, then the launch
//   script's signed `exit;3` marker (已退出); a `missing` marker gives the launch-issue bar's missing CLI and its install
//   hint; markers without the session's token change nothing.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum SignalCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ terminals: Terminals, _ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviSignalCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await injected()
          results += await daemon(terminals, profiled: defaults.string(forKey: "WaviProfile") != nil)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func agentState(_ kind: AgentKind, now: Double) -> SessionState {
      SessionState(kind: kind, now: now, options: SessionState.Options(phase: .notStarted))
    }

    // MARK: Injected screen and clock

    private static func injected() async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      var clock: Double = 1_000_000
      var screens: [String: String] = [:]
      var written: [(String, String)] = []
      let status = StatusStore()
      status.now = { clock }
      status.lang = .zh
      status.post = { _ in }
      status.setBadge = { _ in }
      status.readScreen = { screens[$0] ?? "" }
      let hooks = AgentHooks(keepsStatus: false)
      hooks.status = status
      let signals = SessionSignals(hooks: hooks, issues: LaunchIssues())
      signals.write = { written.append(($0, $1)) }
      signals.hasView = { _ in true }

      // A trust dialog after output, then the agent's UI.
      status.track("trust", state: agentState(.agent(.claude), now: clock), fallback: "")
      status.signal("trust", .launch)
      screens["trust"] = "Quick safety check\n❯ 1. Yes, I trust this folder\n  2. No, exit"
      signals.output("trust", "x")
      try? await Task.sleep(for: .milliseconds(400))
      let blocked = status.state("trust")
      let attention = status.attention
      check(
        "a trust dialog on screen after output blocks the session: 等你处理, 等你确认：信任此文件夹",
        blocked?.phase == .blocked && status.live("trust").glyph == .waiting
          && blocked?.currentAction == "等你确认：信任此文件夹",
        "phase \(blocked?.phase?.rawValue ?? "none"), glyph \(status.live("trust").glyph), action "
          + "\(blocked?.currentAction ?? "none")")
      screens["trust"] = "Claude Code v2.1.0\n> \n? for shortcuts"
      status.tick()
      check(
        "the agent's UI on the next tick releases it: ready and idle",
        status.state("trust")?.phase == .ready && status.state("trust")?.status == .idle,
        "phase \(status.state("trust")?.phase?.rawValue ?? "none"), status "
          + "\(status.state("trust")?.status.rawValue ?? "none")")

      // A lost Stop: the idle title heals the turn after the heal time.
      status.track("heal", state: agentState(.agent(.claude), now: clock), fallback: "")
      status.signal("heal", .reattached(exited: false))
      status.handle("heal", .sessionStart(agentSessionId: nil))
      status.handle("heal", .promptSubmit(prompt: "retry"))
      signals.title("heal", "✳ Claude Code")
      clock += 5_000
      status.tick()
      let early = status.state("heal")?.status
      clock += 2_000
      status.tick()
      let healed = status.state("heal")?.status
      check(
        "a lost Stop heals once the ✳ title said idle for the heal time (still running at 5 s)",
        early == .running && healed != .running && healed != nil,
        "at 5 s \(early?.rawValue ?? "none"), at 7 s \(healed?.rawValue ?? "none")")

      // Hooks that never report: hooksSilent, the toolbar's note, cleared by the first hook event.
      status.track("silent", state: agentState(.agent(.claude), now: clock), fallback: "")
      status.signal("silent", .launch)
      screens["silent"] = "Claude Code v2.1.0\n? for shortcuts"
      status.tick()
      let watchdog = StartWatchdog(timeoutMs: 100) { status.signal($0, .hooksSilent) }
      watchdog.arm("silent")
      try? await Task.sleep(for: .milliseconds(400))
      let silent = status.hooksHealth.degraded("silent")
      status.handle("silent", .sessionStart(agentSessionId: nil))
      check(
        "a Claude session up with no hook: the start watchdog makes it hooksSilent (状态仅按标题判断); its first hook "
          + "event clears it",
        silent && !status.hooksHealth.degraded("silent"),
        "phase \(status.state("silent")?.phase?.rawValue ?? "none"), silent \(silent), after SessionStart "
          + "\(status.hooksHealth.degraded("silent"))")

      // OSC 7501 for a CLI without hooks of its own.
      status.track("oc", state: agentState(.agent(.opencode), now: clock), fallback: "")
      status.signal("oc", .launch)
      signals.output("oc", "\u{1B}]7501;?\u{1B}\\")
      signals.output("oc", "work \u{1B}]7501;state=work")
      signals.output("oc", "ing\u{07}")
      let running = status.state("oc")?.status
      signals.output("oc", "\u{1B}]7501;state=idle\u{07}")
      let idle = status.state("oc")?.status
      check(
        "OSC 7501: the query is answered at once; a report split across chunks drives the status",
        written.map(\.1) == [ProgramStatus.reply] && written.first?.0 == "oc" && running == .running
          && idle != .running && idle != nil,
        "written \(written.map { "\($0.0) \($0.1.debugDescription)" }), working → \(running?.rawValue ?? "none"), "
          + "idle → \(idle?.rawValue ?? "none")")
      signals.output("heal", "\u{1B}]7501;state=working\u{07}")
      check(
        "Claude has hooks of its own: its OSC 7501 is not read", status.state("heal")?.status != .running,
        "status \(status.state("heal")?.status.rawValue ?? "none")")

      check(
        "the collapsed sidebar's count is the sessions that need you: 1 while the trust dialog blocked, 0 after",
        attention == 1
          && status.attention == StatusRules.badgeCount(status.trackedIds.compactMap { status.state($0)?.status }),
        "while blocked \(attention), now \(status.attention)")
      return results
    }

    // MARK: The real path

    private static func daemon(_ terminals: Terminals, profiled: Bool) async -> [Result] {
      guard profiled else {
        return [Result(check: "daemon", pass: false, detail: "launch with -WaviProfile <throwaway dir>")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(seconds: 20) {
        if case .ready = terminals.phase { return terminals.hooks.status != nil }
        return false
      }
      guard case .ready = terminals.phase, let status = terminals.hooks.status else {
        return [Result(check: "daemon", pass: false, detail: "phase \(terminals.phase), status nil")]
      }
      var written: [(String, String)] = []
      let write = terminals.signals.write
      terminals.signals.write = { id, data in
        written.append((id, data))
        write(id, data)
      }
      var printed: [(String, String)] = []
      terminals.signals.printLine = { printed.append(($0, $1)) }
      let cwd = NSTemporaryDirectory()
      // `signed`: launched as the app launches agents, with a token in the marker (AgentHooks.recordLaunch).
      func start(_ id: String, _ kind: AgentKind, _ script: String, signed: Bool = true) {
        terminals.hooks.recordLaunch(id, signed: signed)
        status.track(id, state: agentState(kind, now: status.now()), fallback: "")
        terminals.startHeadless(
          id,
          HostSpawnRequest(
            id: id, cwd: cwd, agent: "shell", command: "/bin/sh", args: ["-c", script],
            baseEnv: AppEnvironment.current(), cols: 80, rows: 24))
      }

      // The launch script signs its marker with the session's token (AgentLaunch.markerToken).
      func signed(_ id: String) -> String { terminals.hooks.markerToken(id).map { "\($0);" } ?? "" }
      start(
        "sig-oc", .agent(.opencode),
        #"printf '\033]7501;?\033\\'; sleep 0.5; printf 'busy \033]7501;state=working\007'; sleep 1.5; "#
          + #"printf '\033]7501;state=idle\007'; sleep 1.5; printf '\033]7771;"# + signed("sig-oc")
          + #"exit;3\007'; sleep 2"#)
      let spawned = await wait(seconds: 10) { status.state("sig-oc")?.phase == .starting }
      let answered = await wait(seconds: 5) { written.contains { $0 == ("sig-oc", ProgramStatus.reply) } }
      let working = await wait(seconds: 5) { status.state("sig-oc")?.status == .running }
      let idle = await wait(seconds: 5) { status.state("sig-oc")?.status != .running }
      let exited = await wait(seconds: 5) { status.state("sig-oc")?.phase == .exited }
      check(
        "a real PTY's OSC 7501 reaches the status: query answered, working → 运行中, idle → not running",
        spawned && answered && working && idle,
        "spawned \(spawned), answered \(answered), working \(working), idle \(idle)")
      check(
        "the launch script's exit;3 marker from the PTY: 已退出", exited && status.live("sig-oc").glyph == .exited,
        "phase \(status.state("sig-oc")?.phase?.rawValue ?? "none"), glyph \(status.live("sig-oc").glyph)")

      // Output that is not the launch script's: unsigned, or signed with another session's token.
      start(
        "sig-fake", .agent(.claude),
        #"printf 'x\033]7771;exit;3\007\033]7771;missing\007\033]7771;"# + signed("sig-other")
          + #"exit;3\007'; sleep 3"#)
      let fakeSpawned = await wait(seconds: 10) { status.state("sig-fake")?.phase == .starting }
      try? await Task.sleep(for: .milliseconds(1500))
      check(
        "a marker without the session's token is ignored: not 已退出, no missing-CLI bar",
        fakeSpawned && status.state("sig-fake")?.phase == .starting && terminals.issues.issues["sig-fake"] == nil,
        "spawned \(fakeSpawned), phase \(status.state("sig-fake")?.phase?.rawValue ?? "none"), "
          + "issue \(terminals.issues.issues["sig-fake"].map { "\($0)" } ?? "none")")

      // A session launched without a token (by an earlier build, or with no key): its plain marker still counts.
      start("sig-old", .agent(.opencode), #"sleep 0.5; printf '\033]7771;exit;0\007'; sleep 2"#, signed: false)
      let oldExited = await wait(seconds: 10) { status.state("sig-old")?.phase == .exited }
      check(
        "a session launched without a token: its unsigned exit marker still gives 已退出",
        oldExited, "phase \(status.state("sig-old")?.phase?.rawValue ?? "none")")

      start("sig-miss", .agent(.claude), #"printf '\033]7771;"# + signed("sig-miss") + #"missing\007'; sleep 2"#)
      let missing = await wait(seconds: 10) { terminals.issues.issues["sig-miss"] != nil }
      let issue = terminals.issues.issues["sig-miss"]
      let hint = await wait(seconds: 2) { printed.contains { $0.0 == "sig-miss" } }
      check(
        "a missing marker: the launch-issue bar's missing CLI with 重新启动, and the install hint for the terminal",
        missing && issue == .missingCli("Claude Code") && issue?.nextSteps(terminal: false)?.restart == true
          && printed.first { $0.0 == "sig-miss" }?.1.contains(CliAgent.claude.cliInstall) == true,
        "issue \(issue.map { "\($0)" } ?? "none"), hint \(hint) \(printed.map(\.1).joined().debugDescription), "
          + "phase \(status.state("sig-miss")?.phase?.rawValue ?? "none")")

      for id in ["sig-oc", "sig-fake", "sig-old", "sig-miss"] {
        terminals.close(id)
        status.forget(id)
      }
      return results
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
