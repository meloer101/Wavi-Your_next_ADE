// Debug builds only: `-WaviStressCheck <out.json>` with `-WaviProfile <throwaway dir>` (and `-WaviStressSeconds <n>`,
// default 60) drives the main window the way daily use does, for ROADMAP R0 (the 2026-12-13 crashes in SwiftUI's stack
// layout): three terminals streaming output, Claude Code sessions whose status, current action and todos change every
// few hundred milliseconds (their sidebar rows grow and shrink, their turning glyph comes and goes), the pointer moving
// over the sidebar rows, the tabs and the toolbar, and the overview, the right panel, the sidebar and the window size
// toggled under it. The Claude Code sessions are never shown, so no agent is started. With `-WaviPreview` instead of a
// profile it streams into the preview's GUI chat (a reply growing token by token, tool rows added and dropped) under the
// same pointer moves and toggles. It writes how many steps ran and quits 0 when the app is still running at the end;
// run it in an Address or Thread Sanitizer build to see a memory error or a race where it happens.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum StressCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ chats: ChatStore, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviStressCheck") else { return }
      let seconds = max(5, defaults.integer(forKey: "WaviStressSeconds").nonZero ?? 60)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results =
            store.isPreview
            ? await preview(chats, seconds: seconds)
            : await run(store, terminals, seconds: seconds, profiled: defaults.string(forKey: "WaviProfile"))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ terminals: Terminals, seconds: Int, profiled: String?) async
      -> [Result]
    {
      guard profiled != nil else {
        return [
          Result(check: "stress", pass: false, detail: "launch with -WaviProfile <throwaway dir> or -WaviPreview")
        ]
      }
      _ = await wait(seconds: 20) {
        if case .ready = terminals.phase { return store.loaded && terminals.hooks.status != nil }
        return false
      }
      guard case .ready(let daemon) = terminals.phase, let status = terminals.hooks.status,
        let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
      else {
        return [
          Result(
            check: "stress", pass: false,
            detail: "phase \(terminals.phase), loaded \(store.loaded), status \(terminals.hooks.status != nil), "
              + "windows \(NSApp.windows.map { "\($0.className) visible \($0.isVisible) main \($0.canBecomeMain)" })")
        ]
      }

      // Three projects: two terminals streaming in the first, one in the second, four Claude Code sessions in the third.
      let base = (NSTemporaryDirectory() as NSString).appendingPathComponent("wavi-stress-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(atPath: base) }
      func folder(_ name: String) -> String {
        let path = (base as NSString).appendingPathComponent(name)
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
      }
      guard let shells = store.addProject(folder("shells")), let more = store.addProject(folder("more")),
        let agents = store.addProject(folder("agents"))
      else { return [Result(check: "stress", pass: false, detail: "could not add the projects")] }
      func create(_ project: String, _ agent: AgentKind, _ ui: SessionUi?) -> String? {
        store.create(NewSessionRequest(project: project, plan: .current, agent: agent, ui: ui, task: nil))
      }
      let streaming = [create(more, .shell, nil), create(shells, .shell, nil), create(shells, .shell, nil)]
        .compactMap { $0 }
      let claudes = (0..<4).compactMap { _ in create(agents, .agent(.claude), .cli) }
      guard streaming.count == 3, claudes.count == 4 else {
        return [Result(check: "stress", pass: false, detail: "could not create the sessions")]
      }
      // Lines of varied length, with wide characters, about 50 a second per terminal.
      let script =
        "i=0; while :; do i=$((i+1)); printf '%s 行 %d %s\\n' \"$(date +%T)\" $i \"$(printf '%.0s=' $(seq 1 $((i % 90))))\";"
        + " sleep 0.02; done\r"
      for id in streaming {
        await store.prepare(id)
        guard let request = store.spawnRequest(id) else { continue }
        terminals.startHeadless(id, request)
      }
      _ = await wait(seconds: 10) {
        streaming.allSatisfy { if case .running = daemon.terminal($0).state { true } else { false } }
      }
      for id in streaming { daemon.terminal(id).write(script) }

      // The Claude Code sessions' turns, a step every few hundred milliseconds.
      for id in claudes {
        status.signal(id, .launch)
        status.handle(id, .sessionStart(agentSessionId: UUID().uuidString))
      }
      func agentStep(_ id: String, _ n: Int) {
        switch n % 6 {
        case 0: status.handle(id, .promptSubmit(prompt: "第 \(n) 轮：fix the layout of row \(n)"))
        case 1: status.handle(id, .toolStart(tool: "Bash", input: ["command": .string("ls -la \(n)")], agentId: nil))
        case 2:
          status.handle(
            id,
            .todos(
              (0..<(n % 4 + 1)).map {
                TodoItem(id: "t\($0)", text: "任务 \($0) of turn \(n)", status: $0 == 0 ? .inProgress : .pending)
              }))
        case 3: status.handle(id, .toolEnd(tool: "Bash", input: [:], ok: true, agentId: nil))
        case 4: status.handle(id, .notification(kind: n % 12 == 4 ? .permission : .idle))
        default: status.handle(id, .stop(message: "done \(n)", workflows: nil))
        }
      }

      let steps = await drive(window, seconds: seconds) { step in
        for (index, id) in claudes.enumerated() where (step + index) % 2 == 0 { agentStep(id, step / 2 + index) }
      }
      let alive = streaming.filter { if case .running = daemon.terminal($0).state { true } else { false } }.count
      for id in streaming { daemon.terminal(id).write("\u{3}") }
      return [
        Result(
          check: "the window survives \(seconds) s of streaming terminals, changing rows, pointer moves and toggles",
          pass: steps > 0, detail: "\(steps) steps, \(alive) of \(streaming.count) terminals still running")
      ]
    }

    /// The preview's GUI chat streaming: a reply grows by a few words each step, with a code block and a list every so
    /// often; every 30 steps a tool row is added; the oldest items go once there are more than 60; the run row turns
    /// from 思考中 to the call running now and back, and is gone between turns.
    private static func preview(_ chats: ChatStore, seconds: Int) async -> [Result] {
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
        return [Result(check: "stress", pass: false, detail: "no main window")]
      }
      let chat = chats.session("cookie")
      let words = "布局 the stack re-measures its rows while the pointer moves over them 每一步 and a tool row lands".split(
        separator: " ")
      var reply = ""
      var replies = 0
      let steps = await drive(window, seconds: seconds) { step in
        chat.busy = true
        reply += " " + words[step % words.count]
        if step % 17 == 0 { reply += "\n\n```swift\nlet row = \(step)\n```\n" }
        if step % 23 == 0 { reply += "\n\n- item \(step)\n- 第二项 \(step)\n" }
        var items = chat.items
        if case .text(let id, _, _) = items.last, id == "stress-\(replies)" { items.removeLast() }
        if step % 30 == 0 {
          items.append(.text(id: "stress-\(replies)", text: AgentText(reply)))
          replies += 1
          reply = ""
          items.append(
            .tool(ToolItemState(id: "stress-tool-\(step)", name: "Read", arg: "file-\(step).swift", state: .ok)))
        }
        items.append(.text(id: "stress-\(replies)", text: AgentText(reply)))
        if items.count > 60 { items.removeFirst(items.count - 60) }
        chat.items = items
        // The run row (147F): 思考中, then the call running now, its argument changing; gone between turns.
        let since = Date().timeIntervalSince1970 * 1000 - Double(step % 90) * 25
        switch step % 90 {
        case 0..<5: chat.run = nil
        case 5..<20: chat.run = RunRowState(since: since)
        default:
          chat.run = RunRowState(
            verb: step % 3 == 0 ? "读取" : "运行", name: "Read", arg: step % 4 == 0 ? nil : "src/file-\(step).swift",
            since: since)
        }
        if step % 90 == 0 { chat.busy = false }
      }
      return [
        Result(
          check: "the window survives \(seconds) s of a streaming GUI chat, pointer moves and toggles",
          pass: steps > 0, detail: "\(steps) steps, \(replies) replies, \(chat.items.count) items")
      ]
    }

    /// Runs `tick` every 25 ms for `seconds` while the pointer moves over the sidebar's rows, the tabs and toolbar along
    /// the top and the session column, and the overview, the right panel, the sidebar and the window size change.
    private static func drive(_ window: NSWindow, seconds: Int, _ tick: (Int) -> Void) async -> Int {
      func move(to point: NSPoint) {
        let event = NSEvent.mouseEvent(
          with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        if let event { window.sendEvent(event) }
      }
      func spots() -> [NSPoint] {
        let size = window.contentView?.bounds.size ?? .zero
        let rows = stride(from: 60.0, to: max(61, Double(size.height) - 60), by: 13).map {
          NSPoint(x: 120, y: Double(size.height) - $0)
        }
        let top = stride(from: 280.0, to: max(281, Double(size.width) - 20), by: 37).map {
          NSPoint(x: $0, y: Double(size.height) - 22)
        }
        let middle = stride(from: 300.0, to: max(301, Double(size.width) - 20), by: 29).flatMap { x in
          [0.3, 0.5, 0.7].map { NSPoint(x: x, y: Double(size.height) * $0) }
        }
        return rows + top + middle
      }
      let sizes = [NSSize(width: 1180, height: 760), NSSize(width: 900, height: 560), NSSize(width: 1440, height: 900)]
      let end = Date().addingTimeInterval(Double(seconds))
      var step = 0
      while Date() < end {
        step += 1
        tick(step)
        let places = spots()
        for k in 0..<6 { move(to: places[(step * 7 + k * 3) % places.count]) }
        switch step % 40 {
        case 9: shortcut(window, code: 0, "a", [.command, .shift])  // ⇧⌘A: the overview, and back.
        case 13: shortcut(window, code: 11, "b", [.command, .shift])  // ⇧⌘B: the right panel.
        case 19: shortcut(window, code: 48, "\t", [.control])  // ⌃Tab: the next tab.
        case 23: window.setFrame(NSRect(origin: window.frame.origin, size: sizes[(step / 40) % 3]), display: true)
        case 29, 31: shortcut(window, code: 1, "s", [.command, .control])  // ⌃⌘S: the sidebar.
        default: break
        }
        try? await Task.sleep(for: .milliseconds(25))
      }
      return step
    }

    private static func shortcut(
      _ window: NSWindow, code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags
    ) {
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
          keyCode: code)
      else { return }
      if !window.performKeyEquivalent(with: event) { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
    }

    private static func wait(seconds: Int, _ done: () -> Bool) async -> Bool {
      for _ in 0..<(seconds * 10) {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }
  }

  extension Int {
    fileprivate var nonZero: Int? { self == 0 ? nil : self }
  }
#endif
