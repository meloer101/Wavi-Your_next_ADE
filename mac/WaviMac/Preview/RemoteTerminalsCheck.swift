// Debug builds only: RemoteWindowsCheck's run of the phone's terminals (`-WaviRemoteAgents crush,gemini,… -WaviRemoteTerminals
// YES`; docs/prd/2026-12-22-design-phone-terminal.md, 验收 2): a stand-in terminal program under each agent's name says its
// size, what it was typed, the keys and the wheel it got; the paired phone opens it, and only what the phone is sent is
// read. Crush and OpenCode's stand-ins are full-screen programs, the others print and scroll. The first one is also shown
// in a pane, which has its own size back once the phone leaves.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum RemoteTerminalsCheck {
    static var asked: Bool { UserDefaults.standard.bool(forKey: "WaviRemoteTerminals") }
    private static let fullScreen: Set<CliAgent> = [.crush, .opencode]

    static func writeFakes(bin: String, node: String) {
      guard asked else { return }
      try? program.write(toFile: NodePath.join(bin, "fake-terminal.js"), atomically: true, encoding: .utf8)
      for agent in RemoteAgentsCheck.agents {
        let text = """
          #!/bin/sh
          if [ "$1" = "--version" ]; then echo "9.9.9"; exit 0; fi
          FAKE_FULL=\(fullScreen.contains(agent) ? "1" : "") exec "\(node)" "\(bin)/fake-terminal.js"
          """
        for name in Set([agent.cliBinary, agent.spec.binary]) {
          let path = NodePath.join(bin, name)
          try? text.write(toFile: path, atomically: true, encoding: .utf8)
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
      }
    }

    static func run(
      _ agent: CliAgent, project: String, phone: RemoteWindowsCheck.PhoneClient, _ store: WorkspaceStore,
      _ terminals: Terminals, _ check: (String, Bool, String) -> Void
    ) async {
      let name = agent.rawValue
      let full = fullScreen.contains(agent)
      func shows(_ text: String, _ seconds: Double = 15) async -> Bool {
        await RemoteWindowsCheck.waitFor(seconds) { phone.terminal.rows.values.contains { $0.contains(text) } }
      }
      func tail() -> String {
        phone.terminal.rows.sorted { $0.key < $1.key }.map(\.value).filter { !$0.isEmpty }.suffix(6).joined(
          separator: " ⏎ ")
      }
      func open(_ id: String) async -> Bool {
        phone.forgetTerminal()
        let watched = await phone.request("watch", [("session", .string(id))]).ok
        let size: [(String, OrderedJSON)] = [("session", .string(id)), ("cols", .number(51)), ("rows", .number(42))]
        return await phone.request("terminal", size).ok && watched
      }
      func press(_ id: String, _ key: String) async -> Bool {
        await phone.request("terminal-key", [("session", .string(id)), ("key", .string(key))]).ok
      }

      // An agent with a GUI is one from the phone: its terminal session is made on the Mac.
      var id = ""
      if agent.gui == nil {
        let made = await phone.request(
          "new-session", [("project", .string(project)), ("workdir", .string("current")), ("agent", .string(name))])
        id = made.data?.object?["session"]?.string ?? ""
      } else {
        id =
          store.create(
            NewSessionRequest(project: project, plan: .current, agent: .agent(agent), ui: .cli, task: nil)) ?? ""
      }
      let row = await phone.waitForRow(id, 10) { $0["terminal"] == .bool(true) }
      let opened = await open(id)
      let sized = await shows("SIZE 51x42", 30)
      check(
        "\(name): its terminal opens at the phone's size", row != nil && opened && sized, "row \(row != nil), \(tail())"
      )
      guard sized else { return }

      let sent = await phone.request(
        "send", [("session", .string(id)), ("text", .string("hello 续期")), ("photos", .array([]))])
      let said = await shows("SAID hello 续期")
      check("\(name): a message is typed and entered", sent.ok && said, "\(sent.text), \(tail())")

      var pressed = true
      for (key, seen) in [
        ("up", "KEY <ESC>[A"), ("shift-tab", "KEY <ESC>[Z"), ("ctrl-k", "KEY <0b>"), ("enter", "KEY <0d>"),
      ] {
        let ok = await press(id, key)
        let came = await shows(seen)
        pressed = pressed && ok && came
      }
      check("\(name): the key row's keys arrive", pressed, tail())

      if full {
        _ = await phone.request("terminal-scroll", [("session", .string(id)), ("rows", .number(-3))])
        let wheel = await shows("WHEEL -3")
        check(
          "\(name): a drag scrolls the program's own view", wheel && phone.terminal.last["full"] == .bool(true), tail())
      } else {
        // 60 lines before a 42-row screen: the first ones are above it.
        let above = phone.terminal.rows.values.contains("line 1")
        check("\(name): the lines above the screen are on the phone", above, "\(phone.terminal.rows.count) rows")
      }

      if agent == RemoteAgentsCheck.agents.first { await inPane(id, name, store, terminals, open, shows, phone, check) }
      _ = await phone.request("watch", [("session", .null)])
      let own = await RemoteWindowsCheck.waitFor(10) {
        let text = terminals.headlessScreen(id, scrollback: 0)?.text ?? terminalScreen(id) ?? ""
        // The last size it said: a program that only prints leaves the ones before on the screen.
        let sizes = text.split(separator: "\n").filter { $0.contains("SIZE ") }
        return sizes.last.map { !$0.contains("51x42") } == true
      }
      check(
        "\(name): its own size is back once the phone left", own,
        terminals.headlessScreen(id, scrollback: 0)?.text ?? "")
      terminals.close(id)
    }

    /// The session in a pane of a window that is never on screen: the phone's size while it looks, the pane's after.
    private static func inPane(
      _ id: String, _ name: String, _ store: WorkspaceStore, _ terminals: Terminals, _ open: (String) async -> Bool,
      _ shows: (String, Double) async -> Bool, _ phone: RemoteWindowsCheck.PhoneClient,
      _ check: (String, Bool, String) -> Void
    ) async {
      guard case .ready(let daemon) = terminals.phase, let request = store.spawnRequest(id) else { return }
      terminals.releaseHeadless(id)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered,
        defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: TerminalSurface(terminal: daemon.terminal(id), request: request, held: true, takesFocus: false))
      window.contentView?.layoutSubtreeIfNeeded()
      let taken = await RemoteWindowsCheck.waitFor(10) { terminalColumns(id) == 51 && terminalRows(id) == 42 }
      let again = await open(id)
      let same = await shows("SIZE 51x42", 10)
      check("\(name): a pane shows it at the phone's size too", taken && again && same, "\(terminalColumns(id) ?? 0)")
      _ = await phone.request("watch", [("session", .null)])
      let back = await RemoteWindowsCheck.waitFor(10) {
        guard let cols = terminalColumns(id), let rows = terminalRows(id), cols > 60 else { return false }
        return terminalScreen(id)?.contains("SIZE \(cols)x\(rows)") == true
      }
      check(
        "\(name): the pane has its own size back", back,
        "\(terminalColumns(id) ?? 0)x\(terminalRows(id) ?? 0) \(terminalScreen(id)?.suffix(200) ?? "")")
      _ = await open(id)
      _ = await shows("SIZE 51x42", 10)
    }

    /// Says its size, what was entered, each key and the wheel; FAKE_FULL: on the alternate screen, with mouse reports.
    private static let program = #"""
      const full = process.env.FAKE_FULL === '1'
      const log = []
      let line = ''
      let wheel = 0
      const size = () => 'SIZE ' + process.stdout.columns + 'x' + process.stdout.rows
      const draw = () => {
        const rows = [size(), 'WHEEL ' + wheel, ...log.slice(-20), '> ' + line]
        process.stdout.write('\x1b[2J\x1b[H' + rows.join('\r\n'))
      }
      const say = (text) => {
        log.push(text)
        if (full) draw()
        else process.stdout.write('\r\x1b[K\x1b[32m' + text + '\x1b[0m\r\n> ' + line)
      }
      if (process.stdin.isTTY) process.stdin.setRawMode(true)
      process.stdout.write('\x1b[?2004h')
      if (full) { process.stdout.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h'); draw() }
      else { for (let i = 1; i <= 60; i++) process.stdout.write('line ' + i + ' \r\n'); say(size()) }
      process.stdout.on('resize', () => (full ? draw() : say(size())))
      const named = (key) => 'KEY ' + key.replace(/\x1b/g, '<ESC>').replace(/[\x00-\x1f]/g, (c) => '<' + c.charCodeAt(0).toString(16).padStart(2, '0') + '>')
      let paste = null
      process.stdin.on('data', (data) => {
        let rest = data.toString()
        while (rest) {
          if (paste !== null) {
            const end = rest.indexOf('\x1b[201~')
            line += end < 0 ? rest : rest.slice(0, end)
            rest = end < 0 ? '' : rest.slice(end + 6)
            if (end >= 0) paste = null
            continue
          }
          if (rest.startsWith('\x1b[200~')) { paste = ''; rest = rest.slice(6); continue }
          const mouse = rest.match(/^\x1b\[<(\d+);\d+;\d+[Mm]/)
          if (mouse) { wheel += mouse[1] === '64' ? -1 : mouse[1] === '65' ? 1 : 0; rest = rest.slice(mouse[0].length); draw(); continue }
          const key = rest.match(/^\x1b\[[A-Z]|^\x1bO[A-Z]|^[\x00-\x1f]/)
          if (key) {
            rest = rest.slice(key[0].length)
            if (key[0] === '\r' && line) { const text = line; line = ''; say('SAID ' + text) } else say(named(key[0]))
            continue
          }
          line += rest[0]
          rest = rest.slice(1)
          if (!full) process.stdout.write('\r\x1b[K> ' + line)
        }
        if (full) draw(); else process.stdout.write('\r\x1b[K> ' + line)
      })
      """#
  }
#endif
