// Debug builds only: `-WaviHookCheck <out.json>` with `-WaviProfile <dir>` and `-WaviHookFolder <dir>` checks a Claude
// Code session's live status along the real path (the agent's hook command → the daemon's hook socket → the relay to
// this app → HookRelay → StatusStore), then quits (0 when every check passed). The profile's workspace.json has one
// project at the folder with a Claude Code session as its active one; `claude` on the login shell's PATH is a fake
// that runs the hook commands of its `--settings` file on steps appended to `<folder>/.fake-steps` (e2e/fake-hook-
// claude.ts). Run it twice:
// - First run (the daemon does not hold the session): the window shows it and its pane spawns it with Wavi's hooks; a
//   PermissionRequest is answered at once with an empty body (nothing is held, PRD F3) and the row shows 等你处理 with
//   the notification and Dock badge StatusRules gives; PostToolUse takes it back to 运行中, Stop to 待审阅 (空闲 while
//   it is being looked at). The session is left running.
// - Second run (the daemon holds it; between the runs the caller appends a UserPromptSubmit step, which the daemon
//   journals while no app streams the session): the row is there, the pane reattaches with the earlier output, and the
//   journaled hook brings the status to 运行中. Then the session is ended and closed, and the daemon shut down.
#if DEBUG
  import AppKit
  import SwiftTerm
  import WaviCore
  import WaviKit

  @MainActor
  enum HookCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private struct Reply {
      let event: String
      let status: Int
      let body: String
      let ms: Double
    }

    /// What the first run prints, looked for on the reattached screen.
    private static let marker = "hook-check-marker"

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviHookCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(
            store, terminals, folder: defaults.string(forKey: "WaviHookFolder"),
            profiled: defaults.string(forKey: "WaviProfile") != nil)
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ terminals: Terminals, folder: String?, profiled: Bool) async
      -> [Result]
    {
      guard profiled, !store.isPreview, let folder else {
        return [Result(check: "hooks", pass: false, detail: "launch with -WaviProfile and -WaviHookFolder")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      for _ in 0..<50 where !store.loaded { await settle() }
      var daemon: DaemonTerminals?
      for _ in 0..<50 where daemon == nil {
        if case .ready(let ready) = terminals.phase { daemon = ready } else { await settle() }
      }
      guard let daemon, let status = terminals.hooks.status, let id = store.activeSession,
        store.session(id)?.kind == .agent(.claude)
      else {
        return [
          Result(
            check: "hooks", pass: false,
            detail: "daemon \(daemon != nil) (\(terminals.phase)), status \(terminals.hooks.status != nil), active "
              + "\(store.activeSession ?? "none") \(store.activeSession.flatMap(store.session)?.kind.rawValue ?? "")")
        ]
      }
      if terminals.isHeld(id) {
        await relaunch(store, terminals, daemon, status, id, check: check)
      } else {
        await first(store, terminals, daemon, status, id, folder: folder, check: check)
      }
      return results
    }

    // MARK: First run

    private static func first(
      _ store: WorkspaceStore, _ terminals: Terminals, _ daemon: DaemonTerminals, _ status: StatusStore, _ id: String,
      folder: String, check: (String, Bool, String) -> Void
    ) async {
      var replies: [Reply] = []
      let relay = daemon.connection.onHook
      daemon.connection.onHook = { hook, reply in
        let start = Date()
        guard let relay else { return reply(200, "") }
        relay(hook) { code, body in
          replies.append(
            Reply(event: hook.event, status: code, body: body, ms: Date().timeIntervalSince(start) * 1000))
          reply(code, body)
        }
      }
      var notes: [StatusNotification] = []
      let post = status.post
      status.post = {
        notes.append($0)
        post($0)
      }

      // Ready once a hook event came in (the SessionStart may come before this check has started watching replies).
      let started = await wait(seconds: 20) { status.state(id)?.phase == .ready && status.state(id)?.hooksSeen == true }
      check(
        "the pane spawns Claude Code with Wavi's hooks and its SessionStart reaches the status", started,
        "phase \(status.state(id)?.phase.map(\.rawValue) ?? "none"), hooks seen \(status.state(id)?.hooksSeen ?? false)"
      )
      guard started else { return }

      step(folder, #"{"hook":"PermissionRequest","payload":{"tool_name":"Bash","tool_input":{"command":"ls"}}}"#)
      let waiting = await wait(seconds: 10) { status.live(id).glyph == .waiting }
      let permission = replies.first { $0.event == "PermissionRequest" }
      check(
        "a PermissionRequest is answered at once with an empty body and the row shows 等你处理",
        waiting && permission?.status == 200 && permission?.body == "" && (permission?.ms ?? .infinity) < 500,
        "glyph \(status.live(id).glyph), reply \(permission.map { "\($0.status) \"\($0.body)\" in \(Int($0.ms)) ms" } ?? "none")"
      )
      let lookedAt = status.lookedAt(id)
      let noticed = notes.contains { $0.tag == id }
      let label = NSApp.dockTile.badgeLabel ?? ""
      check(
        "the notification and the Dock badge follow StatusRules",
        status.badge == 1 && label == StatusRules.badgeLabel(1) && noticed == !lookedAt,
        "badge \(status.badge) \"\(label)\", looked at \(lookedAt), notified \(noticed)")

      step(
        folder,
        #"{"hook":"PostToolUse","payload":{"tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{}}}"#)
      let running = await wait(seconds: 10) { status.live(id).glyph == .running }
      check("PostToolUse takes it back to 运行中", running, "glyph \(status.live(id).glyph)")

      step(folder, #"{"print":"\#(marker)\r\n"}"#)
      step(folder, #"{"hook":"Stop","payload":{"last_assistant_message":"all done"}}"#)
      let unread = !status.lookedAt(id)
      let expected: SessionStatus = unread ? .done : .idle
      let stopped = await wait(seconds: 10) { status.live(id).glyph == expected }
      // A finished turn's notification waits StatusRules.doneCoalesce for others to share it.
      try? await Task.sleep(for: .seconds(StatusRules.doneCoalesce + 0.5))
      let notices = notes.filter { $0.tag == id }.count
      let badge = StatusRules.badgeCount([status.state(id)?.status].compactMap { $0 })
      check(
        "Stop ends the turn: 待审阅 with its notification, or 空闲 while it is being looked at",
        stopped && status.state(id)?.lastReply == "all done" && status.badge == badge
          && NSApp.dockTile.badgeLabel ?? "" == StatusRules.badgeLabel(badge) && notices == (unread ? 2 : 0),
        "glyph \(status.live(id).glyph), expected \(expected), reply \(status.state(id)?.lastReply ?? "none"), "
          + "badge \(status.badge), notifications \(notices)")
      let kept = await wait(seconds: 5) { store.session(id)?.lastReply == "all done" }
      check(
        "the last reply is saved with the session, so its sidebar line survives a relaunch (PRD v1.360)", kept,
        "workspace reply \(store.session(id)?.lastReply ?? "none")")
      let printed = await wait(seconds: 5) { screen().contains(marker) }
      check("the terminal shows the agent's output", printed, "screen has the marker: \(printed)")
      await store.flush()
    }

    // MARK: Second run

    private static func relaunch(
      _ store: WorkspaceStore, _ terminals: Terminals, _ daemon: DaemonTerminals, _ status: StatusStore,
      _ id: String, check: (String, Bool, String) -> Void
    ) async {
      let shown = await wait(seconds: 10) { screen().contains(marker) }
      let rows = store.shell.groups.flatMap(\.rows).map(\.id)
      let drawn = ModelCheck.sidebar.flatMap(\.rows)
      check(
        "after a relaunch the row is there and the pane reattaches with the earlier output",
        rows.contains(id) && drawn.contains(id) && shown,
        "rows \(rows), sidebar \(drawn), screen has the marker: \(shown)")
      let running = await wait(seconds: 10) { status.live(id).glyph == .running }
      check(
        "the hook sent while the app was closed reaches the status on reattach",
        running && status.state(id)?.phase == .ready,
        "glyph \(status.live(id).glyph), phase \(status.state(id)?.phase.map(\.rawValue) ?? "none")")

      let terminal = daemon.terminal(id)
      terminal.kill()
      _ = await wait(seconds: 10) { if case .exited = terminal.state { true } else { false } }
      store.remove([id])
      await store.flush()
      await daemon.connection.shutdown(killSessions: true)
    }

    // MARK: Helpers

    private static func step(_ folder: String, _ line: String) {
      let path = (folder as NSString).appendingPathComponent(".fake-steps")
      guard let handle = FileHandle(forWritingAtPath: path) ?? createdHandle(path) else { return }
      handle.seekToEndOfFile()
      handle.write(Data((line + "\n").utf8))
      try? handle.close()
    }

    private static func createdHandle(_ path: String) -> FileHandle? {
      FileManager.default.createFile(atPath: path, contents: nil)
      return FileHandle(forWritingAtPath: path)
    }

    /// The text of the terminal the window shows.
    private static func screen() -> String {
      func find(_ view: NSView) -> TerminalView? {
        if let terminal = view as? TerminalView { return terminal }
        return view.subviews.lazy.compactMap(find).first
      }
      let views = NSApp.windows.compactMap(\.contentView).compactMap(find)
      return views.map { String(decoding: $0.getTerminal().getBufferAsData(), as: UTF8.self) }.joined()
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
