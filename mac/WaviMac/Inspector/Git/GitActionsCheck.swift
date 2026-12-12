// Debug builds only: `-WaviGitActionsCheck <out.json>` with `-WaviProfile <dir>` and `-WaviInspector git` checks the
// Git 图谱's worktree pills, its 切换到会话 and the pane header's 拉取 on a throwaway repository, then quits (0 when
// every check passed). The profile's workspace.json has one project: the main checkout on `main` with session s-main
// (shown), a linked worktree on `feature` with sessions s-feat1 (its tab) and s-feat2. The repository's `origin` is a
// bare repository next to it that has a branch `fetched` the repository has not fetched yet. It checks: (1) both
// worktrees' HEADs carry a pill with their sessions, each glyph the live status of the worktree's most urgent session,
// and a session turning 等你处理 changes its worktree's pill; (2) the feature row's 切换到会话 · feature (the context
// menu's item, run as the menu runs it) shows s-feat2 in the window and the graph follows its worktree; (3) 拉取 shows
// its progress, then the graph has origin/fetched; (4) a fetch that fails leaves the 拉取失败 line.
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum GitActionsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// What the live graph view has from its environment: the window's status store and its inspector actions.
    private static var status: StatusStore?
    private static var select: (@MainActor (String) -> Void)?

    /// Called by GitGraphView when it appears.
    static func attach(status: StatusStore, select: @escaping @MainActor (String) -> Void) {
      self.status = status
      self.select = select
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ graphs: GitGraphStore, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviGitActionsCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          let results = await run(store, graphs, profiled: defaults.string(forKey: "WaviProfile") != nil)
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ graphs: GitGraphStore, profiled: Bool) async -> [Result] {
      guard profiled, !store.isPreview else {
        return [Result(check: "git actions", pass: false, detail: "launch with -WaviProfile and without -WaviPreview")]
      }
      for _ in 0..<100 where !store.loaded { await GitPanelCheck.settle() }
      guard let root = store.activeSession.flatMap(store.worktree(of:))?.path,
        let feature = store.session("s-feat1").flatMap({ store.worktree(of: $0.id) })?.path
      else {
        return [Result(check: "git actions", pass: false, detail: "no s-main / s-feat1 sessions in the profile")]
      }
      guard await GitPanelCheck.wait(seconds: 20, { graphs.state(root).graph.data != nil && status != nil }),
        let status, let select
      else {
        return [
          Result(
            check: "git actions", pass: false,
            detail: "the graph did not load (open with -WaviInspector git): \(graphs.state(root).graph)")
        ]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func head(_ path: String) async -> String {
        await GitPanelCheck.git(path, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      func pill(_ root: String, _ hash: String) -> GraphPill? {
        graphs.state(root).graph.data?.pills[hash]?.first { $0.kind == .worktree }
      }
      func glyph(_ pill: GraphPill?) -> SessionStatus? { pill?.urgentSession(status).map { status.live($0).glyph } }

      // (1) Both worktrees' pills, their sessions and status.
      let mainHead = await head(root)
      let featureHead = await head(feature)
      let mainPill = pill(root, mainHead)
      let featurePill = pill(root, featureHead)
      let before = featurePill?.urgentSession(status)
      let now = Date().timeIntervalSince1970 * 1000
      status.track(
        "s-feat2",
        state: SessionState(
          kind: .agent(.claude), now: now,
          options: SessionState.Options(status: .needsYou, lastActivityAt: now, phase: .ready)),
        fallback: "")
      let after = featurePill?.urgentSession(status)
      check(
        "each worktree's HEAD has a pill with its sessions and its most urgent session's live status",
        mainPill?.name == "main" && mainPill?.sessions == ["s-main"]
          && glyph(mainPill) == status.live("s-main").glyph && featurePill?.name == "feature"
          && featurePill?.sessions == ["s-feat1", "s-feat2"] && before == "s-feat1" && after == "s-feat2"
          && glyph(featurePill) == .waiting,
        "main pill \(String(describing: mainPill)) glyph \(String(describing: glyph(mainPill))); feature pill "
          + "\(String(describing: featurePill)), urgent \(before ?? "-") → \(after ?? "-"), glyph "
          + "\(String(describing: glyph(featurePill)))")

      // (2) 切换到会话 from the feature branch's row.
      let items = GraphMenu.items(pills: graphs.state(root).graph.data?.pills[featureHead] ?? [], status: status)
      let first = items.first
      if let commit = graphs.state(root).graph.data?.commits.first(where: { $0.hash == featureHead }), let first {
        GraphMenu.perform(first.action, commit: commit, select: select)
      }
      let shown = await GitPanelCheck.wait(seconds: 5) { store.activeSession == "s-feat2" }
      let followed = await GitPanelCheck.wait(seconds: 20) { graphs.state(feature).graph.data != nil }
      check(
        "切换到会话 · feature shows the feature worktree's most urgent session, and the graph follows it",
        first?.action == .session("s-feat2") && first?.title == "切换到会话 · feature" && shown && followed,
        "menu \(items.map(\.title)), shown \(store.activeSession ?? "-"), feature graph loaded \(followed)")

      // (3) 拉取: progress while git fetch runs, then the fetched remote branch.
      let fetched =
        await GitPanelCheck.git(feature, ["ls-remote", "origin", "refs/heads/fetched"])
        .split(separator: "\t").first.map(String.init) ?? ""
      let hadRef = graphs.state(feature).graph.data?.refs.contains { $0.name == "origin/fetched" } ?? true
      let fetch = Task { await graphs.fetch(feature) }
      var sawProgress = false
      let start = Date()
      while Date().timeIntervalSince(start) < 30 {
        if graphs.state(feature).fetching { sawProgress = true }
        if sawProgress && !graphs.state(feature).fetching { break }
        try? await Task.sleep(for: .milliseconds(5))
      }
      await fetch.value
      let gained = await GitPanelCheck.wait(seconds: 10) {
        graphs.state(feature).graph.data?.refs.contains { $0.name == "origin/fetched" && $0.kind == .remote } == true
          && graphs.state(feature).graph.data?.index[fetched] != nil
      }
      check(
        "拉取 shows its progress while git fetch runs, then the graph has the fetched remote branch and its commit",
        !fetched.isEmpty && !hadRef && sawProgress && !graphs.state(feature).fetching
          && graphs.state(feature).fetchError == nil && gained,
        "origin/fetched \(fetched.prefix(8)) before \(hadRef), progress seen \(sawProgress), error "
          + "\(graphs.state(feature).fetchError ?? "none"), graph has it \(gained)")

      // (4) A remote that is gone: the 拉取失败 line.
      let missing = URL(fileURLWithPath: feature).deletingLastPathComponent().appendingPathComponent("missing.git").path
      _ = await GitPanelCheck.git(feature, ["remote", "add", "gone", missing])
      await graphs.fetch(feature)
      let error = graphs.state(feature).fetchError ?? ""
      check(
        "a fetch that fails ends the progress and keeps git's message for the 拉取失败 line",
        !graphs.state(feature).fetching && !error.isEmpty,
        "error: \(error.components(separatedBy: "\n").first ?? "")")
      return results
    }
  }
#endif
