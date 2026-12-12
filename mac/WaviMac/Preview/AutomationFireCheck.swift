// Debug builds only: `-WaviAutomationFireCheck <out.json>` with `-WaviProfile <temp dir>` checks the window side of
// 自动化 and 手机 along the real paths, then quits (0 when every step passes). The caller writes the profile:
// workspace.json with the project `p-fire` whose main checkout holds a Claude Code session `s-claude` (the active one)
// and a terminal `s-shell`; settings.json with 允许手机连接 on, on a free loopback port. `claude` on the login shell's
// PATH is e2e/fake-hook-claude.ts's fake (its hook commands run on steps appended to `<folder>/.fake-steps`). Steps:
// the services hear that the window is ready once the workspace is loaded; a phone counts as connected, so a
// PermissionRequest from the fake is held by the relay, reaches the phone server's prompt list, and its hook traffic
// reaches the phone's feed (`activity`); an answer from the phone's side resolves it and the list empties; a listener
// started in `s-shell` shows in that session's ports, and goes when it stops; with the main window closed the services
// hear it is gone and a schedule change still arrives, and opened again it is ready. Dispatch (`-WaviCliScript` names
// wavi-cli.js): the fake's argv has dispatch's system prompt and the fake runs `wavi ls` (a `{"sh": …}` step the
// fixture adds to the fake), which the hub answers. A task due in two seconds opens its run's session in a new worktree
// with the task's message as the first one and reports it; that session's turn ends with nothing changed and 自动归档
// archives it. With `issue-watch.json` on 全部直接领 and a fake `gh` listing issue #7 (TR_FAKE_GH_DIR, the project's
// origin naming github.com/acme/widget), #7 is claimed and its session starts with the issue's link in its first
// message; turned off, its turn end is looked at once and left, turned on it waits for 批准. issue-watch.json's #5 (处理中
// in the workspace's terminal `s-issue5`) is still there after the launch. An adopted GUI Claude's permissions are not
// held for the phone. The due task runs after the window was closed and opened again, so 自动归档 also shows the
// status listeners outlive the window. The app's HOME is the caller's temp folder, where the worktrees go. The daemon
// of the profile is shut down at the end, its sessions with it.
#if DEBUG
  import AppKit
  import Darwin
  import WaviCore
  import WaviKit

  @MainActor
  enum AutomationFireCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static let claudeId = "s-claude"
    static let shellId = "s-shell"

    /// Before the services start: the phone server on the loopback. Nil when the check is not asked for.
    static func prepareIfRequested(_ defaults: UserDefaults = .standard) -> String? {
      guard defaults.string(forKey: "WaviAutomationFireCheck") != nil,
        defaults.string(forKey: "WaviProfile")?.hasPrefix("/") == true
      else { return nil }
      return "127.0.0.1"
    }

    static func scheduleIfRequested(
      _ automation: Automation, _ store: WorkspaceStore, _ terminals: Terminals, _ ports: SessionPorts,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviAutomationFireCheck"),
        defaults.string(forKey: "WaviProfile")?.hasPrefix("/") == true
      else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(automation, store, terminals, ports)
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(
      _ automation: Automation, _ store: WorkspaceStore, _ terminals: Terminals, _ ports: SessionPorts
    ) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }

      // Ready: the workspace is loaded in the shown window.
      let ready = await waitFor(20) { store.loaded && AutomationProbe.windowReady }
      check(
        "the services hear the window is ready once its workspace is loaded", ready,
        "loaded \(store.loaded), ready \(AutomationProbe.windowReady)")
      guard ready, let folder = store.worktree(of: claudeId)?.path else {
        check("the fixture's sessions are there", false, "sessions \(store.file.sessions.map(\.id))")
        return results
      }
      // issue-watch.json's #5 is 处理中 in `s-issue5`, a session of workspace.json: read before the workspace was, it
      // looked gone; it has to be there still.
      try? await Task.sleep(for: .seconds(2))
      let kept = automation.issueWatch?.issues.first { $0.number == 5 }
      check(
        "a saved working issue whose session is in the workspace is kept across the launch",
        kept?.state == .working && store.session("s-issue5") != nil, "record \(kept?.state.rawValue ?? "none")")
      // The same record seen through a workspace not read yet: every session looks gone, nothing may be dropped.
      let cold = automation.issueRunner(on: WorkspaceStore(profile: AppProfile.dir), terminals)
      cold?.reconcile()
      try? await Task.sleep(for: .seconds(1))
      let coldKept = automation.issueWatch?.issues.first { $0.number == 5 }
      check(
        "an issue runner does not drop records before its workspace is read",
        cold != nil && coldKept?.state == .working,
        "runner \(cold != nil), record \(coldKept?.state.rawValue ?? "none")")
      guard await waitFor(30, { FileManager.default.fileExists(atPath: folder + "/.fake-pid") }),
        case .ready(let daemon) = terminals.phase
      else {
        check("the fake claude starts", false, "no .fake-pid in \(folder), phase \(terminals.phase)")
        return results
      }

      // 手机: a PermissionRequest held for a connected phone reaches its list; its answer clears it.
      terminals.hooks.phonesConnected = { true }
      AutomationProbe.activity = []
      step(folder, #"{"hook":"PermissionRequest","payload":{"tool_name":"Bash","tool_input":{"command":"ls"}}}"#)
      var listed: [String] = []
      let deadline = Date().addingTimeInterval(8)
      while Date() < deadline {
        listed = await automation.remoteService.promptIds()
        if !listed.isEmpty { break }
        try? await Task.sleep(for: .milliseconds(100))
      }
      let held = listed.first.map { terminals.hooks.isHeld($0) } ?? false
      check(
        "a PermissionRequest is held while a phone is connected and reaches the phone's prompt list",
        listed.count == 1 && held, "listed \(listed), held by the relay \(held)")
      check(
        "the session's hook traffic reaches the phone's feed (activity)", AutomationProbe.activity.contains(claudeId),
        "activity \(AutomationProbe.activity)")
      if let id = listed.first {
        let answered = terminals.hooks.respond(id, .allowOnce)
        var left = listed
        let end = Date().addingTimeInterval(5)
        while Date() < end {
          left = await automation.remoteService.promptIds()
          if left.isEmpty { break }
          try? await Task.sleep(for: .milliseconds(100))
        }
        check(
          "an answer from the phone's side resolves it and the phone's list empties", answered && left.isEmpty,
          "answered \(answered), left \(left)")
      }
      // A GUI Claude the daemon kept (adopted after a relaunch): its permissions stay on its card, not the phone's.
      let heldBefore = terminals.hooks.holdsPermission(.claude, "s-adopted-gui")
      terminals.hooks.adoptGui("s-adopted-gui", [])
      let heldAfter = terminals.hooks.holdsPermission(.claude, "s-adopted-gui")
      terminals.hooks.closed("s-adopted-gui")
      check(
        "an adopted GUI Claude's permission requests are not held for the phone", heldBefore && !heldAfter,
        "held before \(heldBefore), after adopting \(heldAfter)")
      terminals.hooks.phonesConnected = { false }

      // Ports: a listener in s-shell shows in that session's ports and goes when it stops.
      await store.prepare(shellId)
      guard let request = store.spawnRequest(shellId) else {
        check("the terminal session starts", false, "no spawn request for \(shellId)")
        return results
      }
      let shell = daemon.terminal(shellId)
      shell.start(request, held: false)
      let port = freePort()
      _ = await waitFor(10) {
        if case .running = shell.state { return true }
        return false
      }
      try? await Task.sleep(for: .milliseconds(800))
      shell.write("exec python3 -m http.server \(port) --bind 127.0.0.1\r")
      let shown = await waitFor(15) { ports.ports(shellId).contains { $0.port == port } }
      let tag = ports.ports(shellId).first { $0.port == port }
      check(
        "a listener started in the terminal shows in its session's ports", shown && tag?.host == "localhost",
        "port \(port), ports \(ports.ports(shellId).map { "\($0.host):\($0.port) \($0.label)" })")
      shell.write("\u{03}")
      let gone = await waitFor(15) { !ports.ports(shellId).contains { $0.port == port } }
      check("the port goes when the listener stops", gone, "ports \(ports.ports(shellId).map(\.port))")

      await dispatchSteps(folder, check)
      await issueSteps(automation, store, check)

      // The services outlive the main window: closed (⌘W), a schedule change still arrives; opened again, it is ready.
      let main = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
      main?.close()
      let notReady = await waitFor(5) { !AutomationProbe.windowReady }
      let made = try? await automation.scheduleService.create(disabledDraft)
      let arrived = await waitFor(5) { automation.schedules.contains { $0.id == made?.id } }
      check(
        "with the main window closed the services are told it is gone and a schedule change still arrives",
        main != nil && notReady && made != nil && arrived,
        "window \(main?.identifier?.rawValue ?? "none"), ready \(AutomationProbe.windowReady), made \(made?.id ?? "none"), "
          + "tasks \(automation.schedules.map(\.name))")
      NotificationClicks.shared.openMain?()
      let reopened = await waitFor(10) {
        AutomationProbe.windowReady
          && NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
      }
      let again = try? await automation.scheduleService.create(disabledDraft)
      let arrivedAgain = await waitFor(5) { automation.schedules.contains { $0.id == again?.id } }
      check(
        "opened again the window is ready and the next schedule change arrives",
        reopened && again != nil && arrivedAgain,
        "ready \(AutomationProbe.windowReady), made \(again?.id ?? "none"), tasks \(automation.schedules.map(\.id))")
      for id in [made?.id, again?.id].compactMap(\.self) { try? await automation.scheduleService.remove(id) }
      // After the reopen: the status listeners still hear a turn end (自动归档 below).
      await scheduleSteps(automation, store, check)
      return results
    }

    /// The fake's argv carries dispatch's system prompt; `wavi ls` run by the fake is answered by the hub.
    private static func dispatchSteps(_ folder: String, _ check: (String, Bool, String) -> Void) async {
      let argv = (try? String(contentsOfFile: folder + "/.fake-argv", encoding: .utf8)) ?? ""
      check(
        "a launched agent gets dispatch's system prompt", argv.contains("--append-system-prompt"),
        "argv \(argv.prefix(160))")
      let exitFile = folder + "/.wavi-exit"
      try? FileManager.default.removeItem(atPath: exitFile)
      step(folder, #"{"sh":"env | grep -c '^WAVI_' > .wavi-env; wavi ls > .wavi-out 2>&1; echo $? > .wavi-exit"}"#)
      let ran = await waitFor(30) { FileManager.default.fileExists(atPath: exitFile) }
      func read(_ name: String) -> String {
        ((try? String(contentsOfFile: folder + "/" + name, encoding: .utf8)) ?? "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
      }
      check(
        "the agent runs `wavi` (WAVI_DIR / WAVI_TOKEN / WAVI_BIN, the wrapper on PATH) and the hub answers it",
        ran && read(".wavi-exit") == "0" && read(".wavi-env") == "3",
        "ran \(ran), exit \(read(".wavi-exit")), WAVI_ variables \(read(".wavi-env")), out \(read(".wavi-out").prefix(200))"
      )
    }

    /// A task due in two seconds opens its session with its message; the session's unchanged first turn is archived.
    private static func scheduleSteps(
      _ automation: Automation, _ store: WorkspaceStore, _ check: (String, Bool, String) -> Void
    ) async {
      let now = Date().timeIntervalSince1970 * 1000
      let made = try? await automation.scheduleService.create(dueDraft(at: now + 2000))
      func runs() -> [ScheduleRun] { automation.schedules.first { $0.id == made?.id }?.runs ?? [] }
      let opened = await waitFor(60) { runs().contains { $0.outcome == .opened && $0.sessionId != nil } }
      let id = runs().first { $0.outcome == .opened }?.sessionId
      let folder = id.flatMap { store.worktree(of: $0)?.path }
      let argvFile = (folder ?? "/nonexistent") + "/.fake-argv"
      let sent = await waitFor(30) {
        ((try? String(contentsOfFile: argvFile, encoding: .utf8)) ?? "").contains(dueMessage)
      }
      let session = id.flatMap { store.session($0) }
      check(
        "a task that is due opens its session in a new worktree, with its message first, and the run is reported",
        made != nil && opened && sent && session?.scheduledBy?.id == made?.id
          && folder != store.worktree(of: claudeId)?.path,
        "made \(made?.id ?? "none"), runs \(runs().map { "\($0.outcome.rawValue) \($0.reason ?? "")" }), folder \(folder ?? "none"), "
          + "argv has the message \(sent)")
      guard let folder, sent else { return }
      step(folder, #"{"hook":"UserPromptSubmit","payload":{"prompt":"go"}}"#)
      try? await Task.sleep(for: .milliseconds(800))
      step(folder, #"{"hook":"Stop","payload":{}}"#)
      let archived = await waitFor(40) { runs().contains { $0.outcome == .archived } }
      check(
        "自动归档: the run's first turn ends with nothing changed and its worktree is archived",
        archived,
        "runs \(runs().map(\.outcome.rawValue)), folder there \(FileManager.default.fileExists(atPath: folder))")
      if let made { try? await automation.scheduleService.remove(made.id) }
    }

    /// 自动领取 claims #7 from the fake gh and starts its session with the issue's link in the first message.
    private static func issueSteps(
      _ automation: Automation, _ store: WorkspaceStore, _ check: (String, Bool, String) -> Void
    ) async {
      let link = "https://github.com/acme/widget/issues/7"
      var found: String?
      let started = await waitFor(60) {
        found =
          store.file.sessions.first { session in
            guard let path = store.worktree(of: session.id)?.path else { return false }
            return ((try? String(contentsOfFile: path + "/.fake-argv", encoding: .utf8)) ?? "").contains(link)
          }?.id
        return found != nil
      }
      let calls =
        AppEnvironment.current()["TR_FAKE_GH_DIR"].flatMap {
          try? String(contentsOfFile: $0 + "/calls", encoding: .utf8)
        } ?? ""
      check(
        "an issue on 全部直接领 is claimed through gh and its session starts with the issue in its first message",
        started && calls.contains("--add-assignee=@me"),
        "session \(found ?? "none"), gh claimed \(calls.contains("--add-assignee=@me")), "
          + "sessions \(store.file.sessions.map(\.title))")
      // The project is turned off, then the turn ends: the turn end is looked at, left as it is, and not taken again
      // and again; turned on, the same turn end (nothing changed, no 验收命令) makes the issue wait for 批准.
      guard let found, let path = store.worktree(of: found)?.path else { return }
      _ = await waitFor(10) { FileManager.default.fileExists(atPath: path + "/.fake-pid") }
      func project(_ on: Bool) async {
        _ = await automation.issueService.watcher.saveProject("p-fire", draft: projectDraft(on))
        _ = await waitFor(5) { automation.issueWatch?.projects.first { $0.projectId == "p-fire" }?.enabled == on }
      }
      await project(false)
      let looked = automation.issueRunner?.turnsLookedAt ?? 0
      step(path, #"{"hook":"UserPromptSubmit","payload":{"prompt":"go"}}"#)
      try? await Task.sleep(for: .milliseconds(800))
      step(path, #"{"hook":"Stop","payload":{}}"#)
      func record() -> IssueRecord? { automation.issueWatch?.issues.first { $0.number == 7 } }
      _ = await waitFor(5) { (automation.issueRunner?.turnsLookedAt ?? 0) > looked }
      try? await Task.sleep(for: .seconds(3))
      let times = (automation.issueRunner?.turnsLookedAt ?? 0) - looked
      check(
        "a turn end of a project turned off is looked at once and left (no loop)",
        (1...3).contains(times) && record()?.state == .working,
        "looked at \(times) times, state \(record()?.state.rawValue ?? "none")")
      await project(true)
      let awaiting = await waitFor(30) { record()?.state == .awaiting }
      check(
        "the claimed issue's turn ends with nothing changed and it waits for 批准", awaiting,
        "state \(record()?.state.rawValue ?? "none")")
    }

    private static let dueMessage = "scheduled-hello"

    /// issue-watch.json's project as 设置 · 自动化 saves it, on or off.
    private static func projectDraft(_ on: Bool) -> OrderedJSON {
      .object(
        JSONObject([
          ("enabled", .bool(on)), ("mode", .string("all")), ("label", .string("wavi")), ("agent", .string("claude")),
          ("ui", .string("cli")),
        ]))
    }

    /// A task due once at `at`, in the fixture's project, archived when its run changes nothing.
    private static func dueDraft(at: Double) -> OrderedJSON {
      .object(
        JSONObject([
          ("name", .string("Due now")), ("enabled", .bool(true)),
          (
            "action",
            .object(
              JSONObject([
                ("kind", .string("new")), ("projectId", .string("p-fire")), ("base", .string("main")),
                ("agent", .string("claude")), ("ui", .string("cli")), ("autoArchive", .bool(true)),
              ]))
          ),
          ("prompt", .string(dueMessage)),
          ("timing", .object(JSONObject([("kind", .string("once")), ("at", .number(at))]))),
          ("missed", .string("skip")),
        ]))
    }

    /// A task that never runs (off), in the fixture's project.
    private static let disabledDraft: OrderedJSON = .object(
      JSONObject([
        ("name", .string("Closed window")), ("enabled", .bool(false)),
        (
          "action",
          .object(
            JSONObject([
              ("kind", .string("new")), ("projectId", .string("p-fire")), ("base", .string("main")),
              ("agent", .string("claude")), ("ui", .string("cli")), ("autoArchive", .bool(false)),
            ]))
        ),
        ("prompt", .string("echo")),
        ("timing", .object(JSONObject([("kind", .string("daily")), ("time", .string("09:00"))]))),
        ("missed", .string("skip")),
      ]))

    private static func step(_ folder: String, _ line: String) {
      let file = folder + "/.fake-steps"
      if !FileManager.default.fileExists(atPath: file) { FileManager.default.createFile(atPath: file, contents: nil) }
      guard let handle = FileHandle(forWritingAtPath: file) else { return }
      handle.seekToEndOfFile()
      handle.write(Data((line + "\n").utf8))
      try? handle.close()
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return condition()
    }

    /// A loopback port nothing listens on now.
    private static func freePort() -> Int {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      defer { close(fd) }
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      addr.sin_port = 0
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
      }
      _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
      }
      return Int(UInt16(bigEndian: addr.sin_port))
    }
  }
#endif
