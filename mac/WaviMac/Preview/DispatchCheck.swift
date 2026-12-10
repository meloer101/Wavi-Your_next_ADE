// Debug builds only: `-WaviDispatchCheck <out.json>` with `-WaviProfile <dir>` checks dispatch (PRD F21) along the real
// path — the real `wavi` (the TS CLI, through the profile's `<profile>/bin/wavi` wrapper that DispatchService writes)
// asks this app over its request folders, the confirm bar answers, children start in new worktrees, reports come back
// — then quits (0 when every check passed). The profile's workspace.json has one project (a git repository on `main`)
// with a Claude Code terminal session `s-lead` (the one shown) and a Claude Code GUI session `s-gui`. The login shell's
// PATH has a fake `claude` (a TUI stand-in that writes its argv to `.fake-argv` in its folder, and
// src/main/gui/fixtures/fake-claude.mjs for `-p`). HOME must be inside the check's folder, next to the repository, so
// worktrees go there. Each `wavi` runs as one session would, with the env DispatchService gives that session's launch
// (WAVI_DIR, WAVI_TOKEN, WAVI_BIN; the launch itself does not carry them yet) and, for the terminal leader, a Claude
// inbox socket the check listens on.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum DispatchCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ chats: ChatStore, _ hub: DispatchHub,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviDispatchCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(store, terminals, guis, chats, hub)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(
      _ store: WorkspaceStore, _ terminals: Terminals, _ guis: GuiSessions, _ chats: ChatStore, _ hub: DispatchHub
    ) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: String(detail.prefix(600))))
      }
      _ = await wait(seconds: 20) { store.loaded && hub.service != nil && terminals.hooks.status != nil }
      guard let service = hub.service, terminals.hooks.status != nil,
        let repo = store.file.projects.first?.rootPath, store.session("s-lead") != nil, store.session("s-gui") != nil
      else {
        return [
          Result(
            check: "dispatch", pass: false,
            detail: "loaded \(store.loaded), service \(hub.service != nil), status \(terminals.hooks.status != nil)")
        ]
      }
      let root = (repo as NSString).deletingLastPathComponent
      let home = ProcessInfo.processInfo.environment["HOME"] ?? ""
      guard home.hasPrefix(root + "/") else {
        return [Result(check: "HOME is the check's own", pass: false, detail: "HOME \(home), repository \(repo)")]
      }
      var notes: [StatusNotification] = []
      hub.focused = { false }
      hub.post = { notes.append($0) }
      guard let node = await DispatchHub.cliCommand()?.first else {
        return [Result(check: "node and wavi-cli.js", pass: false, detail: "not found")]
      }
      // The terminal leader's Claude inbox: every line Wavi writes there, appended to inbox.log.
      // A Unix socket path stays under 104 bytes: a short one of this run's own.
      let socket = "/private/tmp/wavi-dc-\(getpid()).sock"
      let inboxLog = root + "/inbox.log"
      try? FileManager.default.removeItem(atPath: socket)
      try? FileManager.default.removeItem(atPath: inboxLog)
      let listener = Process()
      listener.executableURL = URL(fileURLWithPath: node)
      listener.arguments = [
        "-e",
        "const fs=require('fs');require('net').createServer(c=>c.on('data',d=>fs.appendFileSync(process.argv[2],d))).listen(process.argv[1])",
        socket, inboxLog,
      ]
      try? listener.run()
      defer {
        listener.terminate()
        try? FileManager.default.removeItem(atPath: socket)
      }
      _ = await wait(seconds: 5) { FileManager.default.fileExists(atPath: socket) }
      let inbox = { (try? String(contentsOfFile: inboxLog, encoding: .utf8)) ?? "" }

      func wavi(_ session: String, child: Bool = false, inbox withInbox: Bool = false, _ args: [String]) async -> String
      {
        guard let launch = service.launch(sessionId: session, agent: .claude, child: child) else {
          return "no launch for \(session)"
        }
        // Never an inbox the app inherited (from a Claude session that started it): only the check's own.
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE_CODE_MESSAGING_") }
          .merging(launch.env) { $1 }
        env["PATH"] = launch.pathPrefix + ":" + (node as NSString).deletingLastPathComponent + ":/usr/bin:/bin"
        if withInbox {
          env["CLAUDE_CODE_MESSAGING_SOCKET"] = socket
          env["CLAUDE_CODE_MESSAGING_TOKEN"] = "inbox-token"
        }
        let wrapper = launch.env["WAVI_BIN"] ?? ""
        return await Task.detached {
          let process = Process()
          process.executableURL = URL(fileURLWithPath: wrapper)
          process.arguments = args
          process.environment = env
          let pipe = Pipe()
          process.standardOutput = pipe
          process.standardError = pipe
          do { try process.run() } catch { return "could not run wavi: \(error)" }
          let data = pipe.fileHandleForReading.readDataToEndOfFile()
          process.waitUntilExit()
          return String(decoding: data, as: UTF8.self)
        }.value
      }

      // 1. A terminal leader's `wavi run` waits for 开始 in the bar under it, with a notification.
      let ran = await wavi(
        "s-lead", inbox: true, ["run", "claude", "Fix the login form\nKeep the API as it is.", "--title", "Fix login"])
      let first = hub.confirms.first { $0.parentId == "s-lead" }
      let drawn = await wait(seconds: 5) { DispatchConfirmBar.drawn["s-lead"] == 1 }
      check(
        "wavi run from the user's session answers at once and waits for 开始 in the confirm bar under it",
        ran.contains("waits for the user's 开始") && first != nil && drawn,
        "wavi: \(ran) drawn \(DispatchConfirmBar.drawn)")
      check(
        "a notification says the session wants to open one, when Wavi is not in front",
        notes.contains { $0.title.contains("Claude Code") && $0.tag == "s-lead" }, "\(notes)")
      guard let first else { return results }

      // 2. 开始 starts the child in a new worktree, in the background, with the brief as its first message.
      let shown = store.activeSession
      hub.decide(parent: "s-lead", go: true)
      let childId = first.childId
      let made = await wait(seconds: 30) {
        guard let worktree = store.worktree(of: childId) else { return false }
        return FileManager.default.fileExists(atPath: worktree.path + "/.fake-argv")
      }
      let child = store.session(childId)
      let worktree = store.worktree(of: childId)
      let argv = worktree.flatMap { try? String(contentsOfFile: $0.path + "/.fake-argv", encoding: .utf8) } ?? ""
      check(
        "开始 adds the child under its dispatcher, makes its worktree off main and starts it with the brief",
        made && child?.dispatchedBy == "s-lead" && worktree?.branch.isEmpty == false && worktree?.baseBranch == "main"
          && argv.contains("Fix the login form") && argv.contains("wavi report") && hub.confirms.isEmpty,
        "child \(child.map { "\($0.dispatchedBy ?? "-") \($0.title)" } ?? "none"), worktree \(worktree?.path ?? "-") "
          + "\(worktree?.branch ?? "-") from \(worktree?.baseBranch ?? "-"), argv \(argv.prefix(200))")
      check(
        "the child starts without taking the window from its dispatcher", store.activeSession == shown,
        "active \(store.activeSession ?? "none")")
      let noticed = await wait(seconds: 10) { inbox().contains(childId) && inbox().contains("inbox-token") }
      check(
        "the leader hears what started through its Claude inbox", noticed, "inbox \(inbox().suffix(300))")

      // 3. The child's `wavi report` reaches the leader's inbox after the batch wait.
      let reportedOut = await wavi(childId, child: true, ["report", "Done: the login form is fixed."])
      let delivered = await wait(seconds: 15) { inbox().contains("Done: the login form is fixed.") }
      check(
        "wavi report from the child reaches the leader's inbox",
        reportedOut.contains("Reported to") && delivered && inbox().contains("[Wavi 派活报告]"),
        "wavi: \(reportedOut) inbox \(inbox().suffix(300))")

      // 4. ls / read / send / stop on the child.
      let listed = await wavi("s-lead", ["ls"])
      let read = await wavi("s-lead", ["read", childId])
      let stopped = await wavi("s-lead", ["stop", childId])
      let sent = await wavi("s-lead", ["send", childId, "Also keep the old route."])
      check(
        "wavi ls and wavi read show the child", listed.contains("id \(childId)") && read.contains("\"Fix login\""),
        "ls: \(listed) read: \(read)")
      check(
        "wavi stop leaves an idle child alone; wavi send without a channel waits under it for 送进去",
        stopped.contains("not working") && sent.contains("NOT sent") && hub.held[childId]?.count == 1,
        "stop: \(stopped) send: \(sent) held \(hub.held[childId]?.count ?? 0)")
      let other = await wavi("s-gui", ["read", childId])
      check(
        "a session that did not start the child cannot read it", other.contains("not_found"), "read: \(other)")

      // 5. 拒绝 starts nothing and tells the leader.
      _ = await wavi("s-lead", inbox: true, ["run", "claude", "Write the release notes", "--title", "Notes"])
      let denied = hub.confirms.first { $0.parentId == "s-lead" }
      hub.decide(parent: "s-lead", go: false)
      let told = await wait(seconds: 10) { denied.map { inbox().contains($0.childId) } ?? false }
      check(
        "拒绝 starts nothing and the leader hears it was declined",
        denied != nil && told && denied.map { store.session($0.childId) == nil } == true && hub.confirms.isEmpty
          && inbox().contains("用户拒绝了这些会话"),
        "denied \(denied?.childId ?? "none"), inbox \(inbox().suffix(300))")

      // 6. A GUI leader: its child's report goes into its chat.
      let guiRun = await wavi("s-gui", ["run", "claude", "Add a health endpoint", "--title", "Health"])
      let guiConfirm = hub.confirms.first { $0.parentId == "s-gui" }
      hub.decide(parent: "s-gui", go: true)
      var guiChild: String?
      if let guiConfirm {
        _ = await wait(seconds: 30) {
          store.session(guiConfirm.childId) != nil && !store.isMakingWorktree(guiConfirm.childId)
        }
        guiChild = guiConfirm.childId
      }
      check(
        "a GUI leader's child opens as a GUI session",
        guiRun.contains("shown as a chat") && guiChild.flatMap { store.session($0)?.gui } == true,
        "wavi: \(guiRun)")
      if let guiChild {
        let out = await wavi(guiChild, child: true, ["report", "Health endpoint added at /healthz."])
        let inChat = await wait(seconds: 40) {
          chats.session("s-gui").items.contains {
            if case .user(_, let text, _) = $0 { text.contains("Health endpoint added at /healthz.") } else { false }
          }
        }
        check(
          "the child's report goes into the GUI leader's chat", out.contains("Reported to") && inChat,
          "wavi: \(out) items \(chats.session("s-gui").items.count)")
      }
      await store.flush()
      return results
    }

    private static func wait(seconds: Int, _ done: () async -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if await done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return await done()
    }
  }
#endif
