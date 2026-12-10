// Debug builds only: `-WaviAutomationFireCheck <out.json>` with `-WaviProfile <temp dir>` checks the window side of
// 自动化 and 手机 along the real paths, then quits (0 when every step passes). The caller writes the profile:
// workspace.json with the project `p-fire` whose main checkout holds a Claude Code session `s-claude` (the active one)
// and a terminal `s-shell`; settings.json with 允许手机连接 on, on a free loopback port. `claude` on the login shell's
// PATH is e2e/fake-hook-claude.ts's fake (its hook commands run on steps appended to `<folder>/.fake-steps`). Steps:
// the services hear that the window is ready once the workspace is loaded; a phone counts as connected, so a
// PermissionRequest from the fake is held by the relay, reaches the phone server's prompt list, and its hook traffic
// reaches the phone's feed (`activity`); an answer from the phone's side resolves it and the list empties; a listener
// started in `s-shell` shows in that session's ports, and goes when it stops; with the main window closed the services
// hear it is gone and a schedule change still arrives, and opened again it is ready. The daemon of the profile is shut down
// at the end, its sessions with it.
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
          exit(results.allSatisfy(\.pass) ? 0 : 1)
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
      return results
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
      guard let handle = FileHandle(forWritingAtPath: folder + "/.fake-steps") else { return }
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
