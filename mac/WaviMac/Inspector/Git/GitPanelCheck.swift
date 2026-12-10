// Debug builds only: `-WaviGitPanelCheck <out.json>` with `-WaviProfile <dir>` and `-WaviInspector git` checks the
// right panel's Git 图谱 on a real repository, then quits (0 when every check passed). The profile's workspace.json
// has one project whose active session is in the repository's main checkout; the repository has commits on `main`, a
// linked worktree on another branch, a branch `side` checked out nowhere and a remote-tracking ref (set up with plain
// git by the caller). The check compares the graph's rows with `git log` run here with the revisions Electron's
// logPage passes (src/main/git-graph.ts), switches the scope as the pop-up does, commits in the repository while the
// app runs and waits for the row without pressing anything, then presses 刷新.
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum GitPanelCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// The watch, else the 4 s ref check (GitGraphStore.pollMs), plus a reload.
    static let liveLimitMs = 5000

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ graphs: GitGraphStore, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviGitPanelCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          let results = await run(store, graphs, profiled: defaults.string(forKey: "WaviProfile") != nil)
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ graphs: GitGraphStore, profiled: Bool) async -> [Result] {
      guard profiled, !store.isPreview else {
        return [Result(check: "git panel", pass: false, detail: "launch with -WaviProfile and without -WaviPreview")]
      }
      for _ in 0..<100 where !store.loaded { await settle() }
      guard let root = store.activeSession.flatMap(store.worktree(of:))?.path else {
        return [Result(check: "git panel", pass: false, detail: "no active session with a worktree")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func rows() -> [String] { graphs.state(root).graph.data?.commits.map(\.hash) ?? [] }

      guard await wait(seconds: 20, { graphs.state(root).graph.data != nil }) else {
        return [
          Result(
            check: "git panel", pass: false,
            detail: "the graph did not load (open with -WaviInspector git): \(graphs.state(root).graph)")
        ]
      }

      // (1) 全部分支: every branch, tag and remote-tracking branch plus each worktree's HEAD, as logPage logs them.
      let heads = await worktreeHeads(root)
      let all = await log(root, ["--branches", "--tags", "--remotes"] + heads)
      let side = await git(root, ["rev-parse", "--verify", "--quiet", "side"]).trimmingCharacters(
        in: .whitespacesAndNewlines)
      check(
        "全部分支: the rows are git log of every branch, tag, remote branch and worktree HEAD, in order",
        !all.isEmpty && rows() == all && all.contains(side),
        "rows \(rows().count), git log \(all.count), first mismatch \(mismatch(rows(), all)), side \(side.prefix(8))")

      // (2) 仅 worktree: only what the worktrees' HEADs reach; `side` is checked out nowhere.
      var loads = graphs.state(root).loads
      graphs.setScope(root, .worktrees)
      _ = await wait(seconds: 10) { graphs.state(root).loads > loads && graphs.state(root).graph.data != nil }
      let worktrees = await log(root, heads)
      check(
        "仅 worktree: the rows are git log of the worktrees' HEADs only, without the branch no worktree has",
        !worktrees.isEmpty && rows() == worktrees && !rows().contains(side) && worktrees.count < all.count,
        "heads \(heads.count), rows \(rows().count), git log \(worktrees.count), first mismatch "
          + "\(mismatch(rows(), worktrees)), side shown \(rows().contains(side))")
      loads = graphs.state(root).loads
      graphs.setScope(root, .all)
      _ = await wait(seconds: 10) { graphs.state(root).loads > loads && graphs.state(root).graph.data != nil }

      // (3) A commit made while the app runs shows up without 刷新.
      _ = await git(
        root,
        [
          "-c", "user.name=Wavi Check", "-c", "user.email=check@example.invalid", "commit", "--allow-empty", "-q", "-m",
          "check: a commit made while the app runs",
        ])
      let made = await git(root, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
      let start = Date()
      let seen = await wait(seconds: 10) { rows().contains(made) }
      let ms = Int(Date().timeIntervalSince(start) * 1000)
      let after = await log(root, ["--branches", "--tags", "--remotes"] + (await worktreeHeads(root)))
      check(
        "a new commit shows within \(liveLimitMs) ms without 刷新 (the .git watch, else the 4 s ref check)",
        seen && ms <= liveLimitMs && rows() == after,
        "\(made.prefix(8)) shown \(seen) after \(ms) ms, rows equal git log \(rows() == after)")

      // (4) 刷新 reloads from the top (the header button's action).
      loads = graphs.state(root).loads
      Task { await graphs.refresh(root) }
      let reloaded = await wait(seconds: 10) { graphs.state(root).loads > loads }
      check(
        "刷新 reloads the graph", reloaded && rows() == after,
        "loads \(loads) → \(graphs.state(root).loads), rows equal git log \(rows() == after)")

      // (5) The drawn lanes join up from row to row (this repository's graph and the preview's).
      let gaps = graphs.state(root).graph.data.map(loose) ?? [-1]
      let previewGaps = loose(GitGraphPreview.data)
      check(
        "every lane line ends at a node or at another line, across rows", gaps.isEmpty && previewGaps.isEmpty,
        "loose ends: repository rows \(gaps), preview rows \(previewGaps)")
      return results
    }

    // MARK: Helpers

    /// Rows with a line end that meets neither a node nor another line (the graph's top and bottom edges excepted).
    private static func loose(_ data: GraphData) -> [Int] {
      let h = GraphLines.rowHeight
      var ends: [(row: Int, point: CGPoint, segment: Int)] = []
      var nodes: [(CGPoint, tip: Bool)] = []
      for (i, row) in data.rows.enumerated() {
        let y = CGFloat(i) * h
        nodes.append((CGPoint(x: GraphLines.laneX(row.col), y: y + GraphLines.mid), GraphLines.isTip(row)))
        let segments = GraphLines.segments(
          prev: i > 0 ? data.rows[i - 1] : nil, row: row, next: i + 1 < data.rows.count ? data.rows[i + 1] : nil)
        for segment in segments {
          let id = ends.count
          ends.append((i, CGPoint(x: segment.from.x, y: segment.from.y + y), id))
          ends.append((i, CGPoint(x: segment.to.x, y: segment.to.y + y), id))
        }
      }
      func near(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat) -> Bool { abs(a.x - b.x) <= d && abs(a.y - b.y) <= d }
      var rows: Set<Int> = []
      let bottom = CGFloat(data.rows.count) * h
      for end in ends {
        if end.point.y <= 0 || end.point.y >= bottom { continue }
        let atNode = nodes.contains { node in
          near(end.point, node.0, 0.01)
            || (node.tip && abs(hypot(end.point.x - node.0.x, end.point.y - node.0.y) - GraphLines.nodeRadius) < 0.01)
        }
        let joined = ends.contains { $0.segment != end.segment && near($0.point, end.point, 0.01) }
        if !atNode && !joined { rows.insert(end.row) }
      }
      return rows.sorted()
    }

    /// Each worktree's HEAD in `git worktree list` order, without repeats.
    private static func worktreeHeads(_ root: String) async -> [String] {
      var heads: [String] = []
      for line in (await git(root, ["worktree", "list", "--porcelain"])).split(separator: "\n")
      where line.hasPrefix("HEAD ") {
        let head = String(line.dropFirst(5))
        if !heads.contains(head) { heads.append(head) }
      }
      return heads
    }

    /// The hashes of `git log` with logPage's flags over `revs`.
    private static func log(_ root: String, _ revs: [String]) async -> [String] {
      (await git(root, ["log", "--no-show-signature", "--topo-order", "--format=%H"] + revs + ["--"]))
        .split(separator: "\n").map(String.init)
    }

    private static func git(_ cwd: String, _ args: [String]) async -> String {
      await Task.detached {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + args
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
      }.value
    }

    private static func mismatch(_ a: [String], _ b: [String]) -> String {
      guard let i = zip(a, b).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset else {
        return a.count == b.count ? "none" : "length"
      }
      return "row \(i): \(a[i].prefix(8)) vs \(b[i].prefix(8))"
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    private static func wait(seconds: Double, _ done: @MainActor () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        await settle()
      }
      return done()
    }
  }
#endif
