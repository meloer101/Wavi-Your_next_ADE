// Debug builds only: `-WaviAcceptanceCheck <out.json>` with `-WaviProfile <fresh dir>` is the native app's acceptance
// run (ROADMAP N4 P14, what N5 depends on): the behaviours the Electron app's e2e specs measured inside Chromium
// (cjk-dom-width, glyph-atlas, reload-race, terminal-flicker, webgl-cjk-stress, scale) and the timing specs, measured
// in the real main window through the real daemon, then quits (0 when every check passed). Each result's detail holds
// the numbers and the budget they passed against. Parts, in this order (`-WaviAcceptanceParts cjk,git` runs some):
// - cjk: Chinese takes 2 cells, ASCII 1, emoji 2: the caret's column after mixed output, each cell's width, a wide
//   character that does not fit the last column wraps, and the font's glyphs fit their 2 cells.
// - switch: switching between four sessions full of text never composites a blank terminal frame (the window as the
//   window server has it, each display frame after the switch).
// - cjk8: eight sessions print 3000 coloured Chinese lines each at once: every line arrives, in order and intact, and
//   the main thread's longest stall stays under budget.
// - tui: vim, less, top and htop (when installed) draw, follow a window resize and quit back to the shell's screen.
// - panel: the right panel opened and closed and the sidebar hidden and shown over vim: one buffer resize and one PTY
//   size per animation, the final one, after its frames, and vim redrawn at it; a window drag (posted mouse events)
//   that starts during either animation resizes the terminal with it.
// - output: 10 MB of mixed output: time to the end, no line lost at the end, longest main-thread stall.
// - latency: typing in a 2×2 split, idle, with three panes streaming and with four (SplitCheck's measurement, the
//   fake agent e2e/cjk-agent.mjs): key-down to the display update that shows the answer.
// - ultracode: a terminal printing a Claude prompt box with and without `ultracode` on its border: the toolbar's mark
//   (Figma 147N) follows it, a screen with no box keeps it; the mark drawn off screen in both appearances
//   (`ultracode-light.png`, `ultracode-dark.png` in `<profile>/acceptance`).
// - switchcost: the switch part's terminal / GUI timing alone (two fresh terminals), for profiling it;
//   `-WaviSwitchRoute 0…3` runs only one of its four directions (terminal → terminal, terminal → GUI, GUI → GUI,
//   GUI → terminal; the switch back is not measured) and `-WaviSwitchRounds <n>` that many rounds (6), for `sample`.
// - typing: 20 keys/s for 5 s into a pane that streams (the fake agent at 40 lines/s, then a flood): screen updates,
//   draws and daemon messages per second against the same 5 s without keys, and the longest main-thread stall.
// - git: a 5001-commit repository (the git-panel-perf.spec.ts fixture, built with git fast-import): the Git 图谱's first
//   screen, then three reloads of the graph.
// - footprint: twenty sessions open (topped up with shells): `scripts/footprint.sh` over the app and its daemon,
//   leaving out every process the daemon runs (shells, agents).
// Fixtures go under `<profile>/acceptance`. Launch through LaunchServices so the main window appears (`open -n -W
// --env HOME=<dir with an empty .zshrc> --env SHELL=/bin/zsh … --args -WaviAcceptanceCheck …`), with
// `-WaviAcceptanceRepo <checkout>` (scripts/footprint.sh, e2e/cjk-agent.mjs) and `-WaviAcceptanceNode <node>`.
#if DEBUG
  import AppKit
  import QuartzCore
  import WaviCore
  import WaviKit

  @MainActor
  enum AcceptanceCheck {
    struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static let parts = [
      "cjk", "switch", "cjk8", "tui", "panel", "output", "latency", "typing", "ultracode", "switchcost", "git",
      "footprint",
    ]

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ graphs: GitGraphStore, _ chats: ChatStore,
      _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviAcceptanceCheck") else { return }
      let wanted = defaults.string(forKey: "WaviAcceptanceParts").map {
        $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      }
      let repo = defaults.string(forKey: "WaviAcceptanceRepo")
      let node = defaults.string(forKey: "WaviAcceptanceNode")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results: [Result] = []
          if let run = await AcceptanceRun.start(
            store, terminals, graphs, chats, repo: repo, node: node,
            failed: {
              results.append(Result(check: "acceptance", pass: false, detail: $0))
            })
          {
            for name in wanted ?? [] where !parts.contains(name) {
              run.check("acceptance: part \(name)", false, "no such part (\(parts.joined(separator: ",")))")
            }
            for part in parts where wanted?.contains(part) ?? true {
              let started = CACurrentMediaTime()
              let before = run.results.count
              await run.part(part)
              // A part that stopped early (no shell, no terminal view) measured nothing: that is a failure.
              if run.results.count == before {
                run.check("acceptance: part \(part)", false, "measured nothing: it stopped before its first result")
              }
              NSLog("acceptance part \(part): \(Int(CACurrentMediaTime() - started)) s")
            }
            run.finish()
            results = run.results
          }
          if results.isEmpty {
            results.append(Result(check: "acceptance", pass: false, detail: "no part ran (-WaviAcceptanceParts empty)"))
          }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }
  }

  /// One acceptance run: the main window, its panes, the daemon, a project of its own and the scratch folder.
  @MainActor
  final class AcceptanceRun {
    let store: WorkspaceStore
    let terminals: Terminals
    let graphs: GitGraphStore
    /// The GUI sessions' chats (the switch part fills two with long transcripts).
    let chats: ChatStore
    let daemon: DaemonTerminals
    let window: NSWindow
    let layout: PaneLayout
    let project: String
    /// `<profile>/acceptance`: fixtures and the project folder.
    let scratch: String
    let repo: String?
    let node: String?
    let frames: FrameClock
    private(set) var results: [AcceptanceCheck.Result] = []
    /// The latency part's sessions, which run the fake agent instead of a shell.
    var agentSessions: Set<String> = []
    private var markers = 0
    /// The window size every part starts from (Figma 139K's).
    static let size = NSSize(width: 1440, height: 900)

    private init(
      store: WorkspaceStore, terminals: Terminals, graphs: GitGraphStore, chats: ChatStore, daemon: DaemonTerminals,
      window: NSWindow,
      layout: PaneLayout, project: String, scratch: String, repo: String?, node: String?
    ) {
      self.store = store
      self.terminals = terminals
      self.graphs = graphs
      self.chats = chats
      self.daemon = daemon
      self.window = window
      self.layout = layout
      self.project = project
      self.scratch = scratch
      self.repo = repo
      self.node = node
      frames = FrameClock(window.contentView ?? NSView())
    }

    static func start(
      _ store: WorkspaceStore, _ terminals: Terminals, _ graphs: GitGraphStore, _ chats: ChatStore, repo: String?,
      node: String?, failed: (String) -> Void
    ) async -> AcceptanceRun? {
      guard !store.isPreview, UserDefaults.standard.string(forKey: "WaviProfile") != nil else {
        failed("launch with -WaviProfile <fresh dir> and without -WaviPreview")
        return nil
      }
      _ = await wait(20) { store.loaded && terminals.isReady }
      guard case .ready(let daemon) = terminals.phase else {
        failed("no daemon: \(terminals.phase)")
        return nil
      }
      _ = await wait(30) { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } && SplitCheck.layout != nil }
      let windows = NSApp.windows.map {
        "\($0.title.isEmpty ? "untitled" : $0.title) visible \($0.isVisible) \($0.frame)"
      }
      guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
        let layout = SplitCheck.layout
      else {
        failed(
          "no main window (windows \(windows.count): \(windows)); started outside LaunchServices or with the screen "
            + "off, the window does not appear: launch with `open -n -W` while the screen is on")
        return nil
      }
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
      window.setContentSize(size)
      let scratch = (AppProfile.dir as NSString).appendingPathComponent("acceptance")
      let work = (scratch as NSString).appendingPathComponent("work")
      try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
      guard let project = store.addProject(work) else {
        failed("could not add the project \(work)")
        return nil
      }
      return AcceptanceRun(
        store: store, terminals: terminals, graphs: graphs, chats: chats, daemon: daemon, window: window,
        layout: layout,
        project: project, scratch: scratch, repo: repo, node: node)
    }

    func check(_ name: String, _ pass: Bool, _ detail: String) {
      results.append(AcceptanceCheck.Result(check: name, pass: pass, detail: detail))
    }

    func part(_ name: String) async {
      window.setContentSize(Self.size)
      layout.load(PaneView(split: nil, activeSessionId: layout.active()))
      switch name {
      case "cjk": await cjk()
      case "switch": await switching()
      case "cjk8": await eightSessions()
      case "tui": await tuis()
      case "panel": await panelOverTui()
      case "output": await bigOutput()
      case "latency": await splitLatency()
      case "typing": await typingWhileStreaming()
      case "ultracode": await ultracodeMark()
      case "switchcost": await switchCostsAlone()
      case "git": await gitGraph()
      case "footprint": await footprint()
      default: break
      }
    }

    func finish() {
      frames.stop()
      TerminalChanges.changed = nil
    }

    // MARK: Sessions

    /// A new terminal in the run's project (`project`: another one), shown and its shell ready, screen cleared.
    func shell(in project: String? = nil) async -> String? {
      guard
        let id = store.create(
          NewSessionRequest(project: project ?? self.project, plan: .current, agent: .shell, ui: nil, task: nil))
      else { return nil }
      layout.setActive(id)
      let up = await Self.wait(20) {
        guard terminalView(id)?.window === self.window, case .running = self.daemon.terminal(id).state else {
          return false
        }
        return true
      }
      guard up, await run(id, "clear") else {
        check("shell \(id)", false, "no running shell: \(daemon.terminal(id).state), screen \(screen(id).suffix(200))")
        return nil
      }
      return id
    }

    /// Types `command` at the shell's prompt and waits for it to finish (a marker it prints after).
    @discardableResult
    func run(_ id: String, _ command: String, seconds: Double = 20) async -> Bool {
      markers += 1
      let mark = "@@m\(markers)@@"
      // The typed line shows `'@@m3''@@'`; only the output reads `@@m3@@`.
      daemon.terminal(id).write("\(command); echo '@@m\(markers)''@@'\r")
      return await Self.wait(seconds) { self.screen(id).contains(mark) }
    }

    func screen(_ id: String) -> String { terminalScreen(id) ?? "" }

    func screenLines(_ id: String) -> [String] { screen(id).components(separatedBy: "\n") }

    func write(_ name: String, _ text: String) -> String {
      let path = (scratch as NSString).appendingPathComponent(name)
      try? text.write(toFile: path, atomically: true, encoding: .utf8)
      return path
    }

    static func wait(_ seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = CACurrentMediaTime() + seconds
      while CACurrentMediaTime() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(20))
      }
      return done()
    }

    static func settle(_ ms: Int = 300) async { try? await Task.sleep(for: .milliseconds(ms)) }

    static func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }

    // MARK: Git graph

    /// PRD F6: a 5000-commit repository's 图谱 first screen < 300 ms (e2e/git-panel-perf.spec.ts TARGET_MS).
    static let gitBudgetMs = 300

    func gitGraph() async {
      let repoDir = (scratch as NSString).appendingPathComponent("big")
      let built = CACurrentMediaTime()
      guard let commits = Self.bigRepo(repoDir) else {
        check("git: the 5001-commit fixture", false, "git fast-import failed in \(repoDir)")
        return
      }
      let buildMs = Self.ms(CACurrentMediaTime() - built)
      guard let projectId = store.addProject(repoDir), let id = await shell(in: projectId),
        let root = store.worktree(of: id)?.path
      else {
        check("git: a session in the repository", false, "no project or session for \(repoDir)")
        return
      }
      await Self.settle(1000)
      let before = graphs.state(root).loads
      // When the store applied the page, from the store itself: a poll on the main actor waits behind every frame's
      // layout while the panel opens and saw the page up to 450 ms after it was there (2026-12-14).
      var applied: CFTimeInterval?
      graphs.loaded = { if $0 == root && applied == nil { applied = CACurrentMediaTime() } }
      let opened = CACurrentMediaTime()
      InspectorPanels.shared.show(.git, session: id)
      let loaded = await Self.wait(20) {
        self.graphs.state(root).loads > before && self.graphs.state(root).graph.data != nil
      }
      graphs.loaded = nil
      let drawn = await frames.frame(after: applied ?? CACurrentMediaTime())
      let first = Self.ms(drawn - opened)
      let rows = graphs.state(root).graph.data?.commits.count ?? 0
      var reloads: [Int] = []
      for _ in 0..<3 {
        let started = CACurrentMediaTime()
        await graphs.loadGraph(root)
        reloads.append(Self.ms(CACurrentMediaTime() - started))
      }
      InspectorPanels.shared.set(id, nil)
      let best = reloads.min() ?? Int.max
      check(
        "git: a \(commits)-commit repository's 图谱 shows its first screen in < \(Self.gitBudgetMs) ms",
        loaded && rows > 0 && first < Self.gitBudgetMs && best < Self.gitBudgetMs && commits == 5001,
        "open → first page applied + the display frame after it \(first) ms (\(rows) rows); reloads \(reloads.map(String.init).joined(separator: " / ")) "
          + "ms; budget \(Self.gitBudgetMs) ms (PRD F6); fixture built in \(buildMs) ms, no commit-graph file")
    }

    /// e2e/git-panel-perf.spec.ts's fixture: 200 feature branches of 12 commits, each next to 12 commits on main and
    /// merged back with --no-ff except the last four; no commit-graph file. Returns `git rev-list --all --count`.
    static func bigRepo(_ dir: String) -> Int? {
      try? FileManager.default.removeItem(atPath: dir)
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      guard git(["init", "-q", "-b", "main"], in: dir) != nil else { return nil }
      var out: [String] = []
      var mark = 0
      var time = 1_700_000_000
      func commit(_ ref: String, _ message: String, from: Int?, merge: Int? = nil) -> Int {
        mark += 1
        time += 60
        out += [
          "commit \(ref)", "mark :\(mark)", "committer e2e <e2e@example.com> \(time) +0000",
          "data \(message.utf8.count)", message,
        ]
        if let from { out.append("from :\(from)") }
        if let merge { out.append("merge :\(merge)") }
        out += ["M 644 inline file.txt", "data \(String(mark).count + 1)", "\(mark)", ""]
        return mark
      }
      var main = commit("refs/heads/main", "Initial commit", from: nil)
      for b in 0..<200 {
        var feature = main
        for i in 0..<12 { feature = commit("refs/heads/feature-\(b)", "Feature \(b) step \(i)", from: feature) }
        for i in 0..<12 { main = commit("refs/heads/main", "Main work \(b).\(i)", from: main) }
        main =
          b < 196
          ? commit("refs/heads/main", "Merge branch 'feature-\(b)'", from: main, merge: feature)
          : commit("refs/heads/main", "More main work \(b)", from: main)
      }
      guard git(["fast-import", "--quiet"], in: dir, input: out.joined(separator: "\n") + "\n") != nil,
        git(["reset", "-q", "--hard", "main"], in: dir) != nil,
        let count = git(["rev-list", "--all", "--count"], in: dir)
      else { return nil }
      return Int(count.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func git(_ args: [String], in dir: String, input: String? = nil) -> String? {
      run("/usr/bin/git", args, in: dir, input: input)
    }

    /// Runs a program to its end: its standard output, nil when it failed.
    static func run(_ program: String, _ args: [String], in dir: String? = nil, input: String? = nil) -> String? {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: program)
      process.arguments = args
      if let dir { process.currentDirectoryURL = URL(fileURLWithPath: dir) }
      let output = Pipe()
      let stdin = Pipe()
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      process.standardInput = stdin
      do { try process.run() } catch { return nil }
      if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
      try? stdin.fileHandleForWriting.close()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    // MARK: Footprint

    /// PRD §1.3: resident memory < 1.5 GB, judged by phys_footprint (§6.12).
    static let footprintBudgetMb = 1536.0

    func footprint() async {
      guard let repo else {
        check("footprint", false, "launch with -WaviAcceptanceRepo <checkout> (scripts/footprint.sh)")
        return
      }
      let script = write("fill.sh", Self.cjkScript)
      var added = 0
      while store.file.sessions.count < 20 {
        guard await shell() != nil else { break }
        added += 1
      }
      // Every shell's scrollback filled to the terminal's limit (10 000 lines), all at once; the agent sessions of
      // the latency part keep what they streamed.
      let shells = store.file.sessions.map(\.id).filter { !agentSessions.contains($0) && running($0) }
      for (index, id) in shells.enumerated() {
        daemon.terminal(id).write("clear; /bin/sh '\(script)' \(100 + index) \(Self.scrollback)\r")
      }
      let filled = await Self.wait(120) {
        shells.enumerated().allSatisfy { self.screen($0.element).contains("@@CJK8-\(100 + $0.offset)@@") }
      }
      // Every session shown once (its terminal view made, as a user who looked at each one).
      for session in store.file.sessions where terminalView(session.id) == nil {
        layout.setActive(session.id)
        await Self.settle(200)
      }
      await Self.settle(5000)
      let me = ProcessInfo.processInfo.processIdentifier
      let table = Self.processes()
      let dir = Terminals.location.dir
      guard let daemonPid = table.first(where: { $0.command.contains("WaviDaemon") && $0.command.contains(dir) })?.pid
      else {
        check("footprint", false, "no WaviDaemon --dir \(dir) in the process table")
        return
      }
      // Everything the daemon runs is a session's: shells, agents, what they started.
      let children = table.filter { $0.ppid == daemonPid }
      let excludes = Set(children.map { "^" + Self.escapeRegex(String($0.command.prefix(60))) })
      let args = excludes.sorted().flatMap { ["-x", $0] } + [String(me), String(daemonPid)]
      guard
        let output = Self.run(
          "/bin/bash", [(repo as NSString).appendingPathComponent("scripts/footprint.sh")] + args)
      else {
        check("footprint", false, "scripts/footprint.sh failed")
        return
      }
      var byPid: [Int32: Double] = [:]
      var total = 0.0
      var counted = 0
      for line in output.split(separator: "\n") {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 3 else { continue }
        if fields[0] == "TOTAL" {
          total = Double(fields[1]) ?? 0
          counted = Int(fields[2]) ?? 0
        } else if let pid = Int32(fields[0]), let mb = Double(fields[2]) {
          byPid[pid] = mb
        }
      }
      let helpers = byPid.filter { $0.key != me && $0.key != daemonPid }.values.reduce(0, +)
      let live = store.file.sessions.map(\.id).filter(running)
      let depths = live.map { terminalLines($0)?.count ?? 0 }
      let full = depths.filter { $0 >= Self.scrollback }.count
      let agentDepths = live.filter(agentSessions.contains).map { terminalLines($0)?.count ?? 0 }
      check(
        "footprint: \(live.count) running terminals, \(full) with full scrollback, app + daemon < "
          + "\(Int(Self.footprintBudgetMb)) MB phys_footprint",
        total > 0 && total < Self.footprintBudgetMb && live.count >= 20 && filled && full >= shells.count,
        String(
          format: "total %.1f MB over %d processes (app %.1f, daemon %.1f, other app processes %.1f); %d running "
            + "terminals (%d topped up), %d shells filled to %d lines (filled %@), %d agent sessions at %@ lines; "
            + "%d daemon children left out; budget %.0f MB (PRD §1.3)",
          total, counted, byPid[me] ?? 0, byPid[daemonPid] ?? 0, helpers, live.count, added, full, Self.scrollback,
          String(filled) as NSString, agentDepths.count,
          agentDepths.map(String.init).joined(separator: "/") as NSString, children.count, Self.footprintBudgetMb))
    }

    /// The terminal's scrollback (TerminalSurface: `changeHistorySize(10_000)`).
    static let scrollback = 10_000

    func running(_ id: String) -> Bool {
      if case .running = daemon.terminal(id).state { return true }
      return false
    }

    static func processes() -> [(pid: Int32, ppid: Int32, command: String)] {
      (run("/bin/ps", ["-axo", "pid=,ppid=,command="]) ?? "").split(separator: "\n").compactMap { line in
        let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard fields.count == 3, let pid = Int32(fields[0]), let ppid = Int32(fields[1]) else { return nil }
        return (pid, ppid, String(fields[2]))
      }
    }

    /// `text` as an extended regex that matches it literally, spaces made loose (footprint.sh's awk collapses them).
    static func escapeRegex(_ text: String) -> String {
      var out = ""
      for character in text {
        if character == " " {
          out += " +"
        } else if "\\^$.|?*+()[]{}".contains(character) {
          out += "\\\(character)"
        } else {
          out.append(character)
        }
      }
      return out
    }

    /// The coloured Chinese lines the cjk8 and footprint parts print: `S<k> L<00001> <payload>`, then `@@CJK8-<k>@@`.
    static let cjkScript = #"""
      k=$1; n=$2; i=1
      while [ $i -le $n ]; do
        printf '\033[%dmS%s L%05d\033[0m 中文输出测试，全角标点。混合 ASCII 😀 第%d行\n' $(( i % 6 + 31 )) $k $i $i
        i=$((i+1))
      done
      printf '@@CJK8-%s@@\n' $k
      """#

    static func cjkPayload(_ k: Int, _ i: Int) -> String {
      "S\(k) L\(String(format: "%05d", i)) 中文输出测试，全角标点。混合 ASCII 😀 第\(i)行"
    }
  }

  /// The main thread's longest gap between runs of a 5 ms timer (in every run loop mode): how long the UI could not
  /// answer.
  @MainActor
  final class StallMeter {
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private var longest = 0.0

    func start() {
      last = CACurrentMediaTime()
      longest = 0
      let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
        MainActor.assumeIsolated { self.tick() }
      }
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }

    private func tick() {
      let now = CACurrentMediaTime()
      longest = max(longest, now - last)
      last = now
    }

    /// Stops and gives the longest stall in ms.
    func stop() -> Int {
      tick()
      timer?.invalidate()
      timer = nil
      return AcceptanceRun.ms(longest)
    }
  }

  /// Display frames of the window's screen (CADisplayLink); a 100 ms fallback keeps `next` from waiting forever when
  /// the link does not fire (the screen is off).
  @MainActor
  final class FrameClock: NSObject {
    private var link: CADisplayLink?
    /// Each wait and when it began.
    private var waiting: [(continuation: CheckedContinuation<Void, Never>, since: CFTimeInterval)] = []
    private var fallback: Timer?
    /// Frames the display link delivered.
    private(set) var ticks = 0
    /// Waits that saw no display frame for 100 ms and were ended by the fallback.
    private(set) var missed = 0

    init(_ view: NSView) {
      super.init()
      let link = view.displayLink(target: self, selector: #selector(frame(_:)))
      link.add(to: .main, forMode: .common)
      self.link = link
      let fallback = Timer(timeInterval: 0.02, repeats: true) { _ in
        MainActor.assumeIsolated { self.expire() }
      }
      RunLoop.main.add(fallback, forMode: .common)
      self.fallback = fallback
    }

    @objc private func frame(_ link: CADisplayLink) {
      ticks += 1
      times.append(CACurrentMediaTime())
      if times.count > 600 { times.removeFirst(times.count - 600) }
      let now = waiting
      waiting = []
      for wait in now { wait.continuation.resume() }
    }

    /// Ends the waits that have had no frame for 100 ms.
    private func expire() {
      let now = CACurrentMediaTime()
      let late = waiting.filter { now - $0.since >= 0.1 }
      guard !late.isEmpty else { return }
      waiting.removeAll { now - $0.since >= 0.1 }
      missed += late.count
      for wait in late { wait.continuation.resume() }
    }

    /// Waits for the next frame.
    func next() async {
      await withCheckedContinuation { waiting.append(($0, CACurrentMediaTime())) }
    }

    /// When the last display frames came (the link's callback), oldest first.
    private(set) var times: [CFTimeInterval] = []

    /// When the first display frame at or after `time` came: one already delivered, else the next (now, when the
    /// fallback ended the wait). A task waiting for the frame resumes later than the frame while the main thread lays
    /// out every frame (a panel opening); the link's callback does not wait behind it.
    func frame(after time: CFTimeInterval) async -> CFTimeInterval {
      if let seen = times.first(where: { $0 >= time }) { return seen }
      await next()
      return times.first { $0 >= time } ?? CACurrentMediaTime()
    }

    func stop() {
      link?.invalidate()
      fallback?.invalidate()
      let now = waiting
      waiting = []
      for wait in now { wait.continuation.resume() }
    }
  }
#endif
