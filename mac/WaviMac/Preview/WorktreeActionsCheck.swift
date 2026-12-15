// Debug builds only: `-WaviWorktreeActionsCheck <out.json>` with `-WaviProfile <dir>`, `-WaviInspector worktree` and
// `-WaviGhPath <dir>` (a fake gh that records its argv to <dir>/gh.log) checks the Worktree view's actions on a
// throwaway repository, through the model the view draws and the calls its rows and menus make (confirmations are
// answered by clicking the dialog's button), then quits (0 when every check passed). The repository sits next to
// the profile: `repo` (main, origin `git@github.com:acme/widget.git` served from the bare `hub/acme/widget.git` by a
// local ssh script), worktrees `a` (feat-a, session s-a, edits shared.txt), `b` (feat-b, session s-b — the shown one —
// edits shared.txt the other way), `h` (feat-h, session s-h), `c` (old-c, no session) and `d` (old-d, an untracked
// file) each with a commit of their own merged into main since (a branch with no commit of its own is not merged:
// GitWorktrees.isMergedInto), `e` (feat-e, one commit), `f` / `g` (feat-f / feat-g, one commit each). It checks: (1)
// the rows; (2) the radar reports a conflict between a and b on shared.txt; (3) a click on a's row shows s-a; (4) 推送
// lands feat-a in the bare origin; (5) 创建 PR calls gh with Electron's `pr create` arguments; (6) 删除 worktree… on h
// removes it from `git worktree list` and drops s-h and its record from workspace.json; (7) ⌘ click f, ⇧ click g picks
// both and 删除 removes both; (8) 全部清理 removes c only (d is dirty, e unmerged).
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum WorktreeActionsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private static var started = false

    /// Called by the live view once it has its model.
    static func startIfRequested(_ model: WorktreePanelModel, _ defaults: UserDefaults = .standard) {
      guard !started, let out = defaults.string(forKey: "WaviWorktreeActionsCheck") else { return }
      started = true
      let profile = defaults.string(forKey: "WaviProfile")
      let ghDir = defaults.string(forKey: "WaviGhPath")
      Task { @MainActor in
        let results = await run(model, profile: profile, ghDir: ghDir)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? encoder.encode(results).write(to: URL(fileURLWithPath: out))
        await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
      }
    }

    private static func run(_ model: WorktreePanelModel, profile: String?, ghDir: String?) async -> [Result] {
      let root = model.root
      let parent = URL(fileURLWithPath: root).deletingLastPathComponent().standardized
      guard let profile, let ghDir, let host = model.host,
        parent == URL(fileURLWithPath: profile).deletingLastPathComponent().standardized
      else {
        return [Result(check: "setup", pass: false, detail: "the project \(root) must sit next to -WaviProfile")]
      }
      let services = host.services
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func row(_ name: String) -> WorktreeRow? { model.drawn.all.first { $0.name == name } }
      func path(_ dir: String) -> String { parent.appendingPathComponent(dir).path }

      // (1) Every worktree is a row, in Electron's groups.
      let listed = await wait(seconds: 20) { model.drawn.all.count >= 9 && model.drawn.all.allSatisfy(\.info.detailed) }
      let groups = model.drawn
      check(
        "the view lists the nine worktrees in their groups",
        listed && groups.cleanable.map(\.name) == ["old-c"]
          && Set(groups.idle.map(\.name)) == ["old-d", "feat-e", "feat-f", "feat-g"],
        "working \(groups.working.map(\.name)), cleanable \(groups.cleanable.map(\.name)), idle \(groups.idle.map(\.name))"
      )

      // (2) The radar: a and b change shared.txt each their own way.
      let (pathA, pathB) = (path("a"), path("b"))
      let radar = await wait(seconds: 30) {
        services.radarMark(root: root, worktree: pathA)?.pairs.contains {
          $0.worktree == pathB && $0.conflicts.contains { $0.path == "shared.txt" }
        } == true
      }
      let mark = services.radarMark(root: root, worktree: pathA)
      check(
        "the conflict radar reports a and b overlapping on shared.txt", radar && mark?.tone == .conflict,
        "mark \(mark.map { "\($0.tone) \($0.label) · \($0.detail)" } ?? "none")")

      // (3) A click on a's row shows a's session.
      guard let rowA = row("feat-a") else { return results }
      let shownBefore = model.shownSession ?? ""
      let target = host.store.worktreeSessions(host.store.project(of: shownBefore)?.id ?? "")
        .first { $0.path == rowA.openPath }?.sessions.first
      model.select(rowA, expanded: false, target: target)
      let switched = await wait(seconds: 5) { model.shownSession == "s-a" }
      check(
        "a click on a row shows its session", switched && shownBefore == "s-b",
        "before \(shownBefore), after \(model.shownSession ?? "none")")

      // (4) 推送: feat-a, never pushed, lands in the bare origin.
      let title = model.agentTitle(rowA)
      let pushReady = await wait(seconds: 20) {
        guard let state = model.gitState(rowA, agentTitle: title) else { return false }
        return GitButton.stepOf(state, .push)?.blocker == nil
      }
      let pushStep = model.gitState(rowA, agentTitle: title).flatMap { GitButton.stepOf($0, .push) }
      await model.runGitStep(.push, row: rowA, agentTitle: title)
      let hub = path("hub/acme/widget.git")
      let local = await git(pathA, ["rev-parse", "feat-a"]).out
      let remote = await git(hub, ["rev-parse", "--verify", "--quiet", "refs/heads/feat-a"]).out
      check(
        "推送 lands the branch in the origin", pushReady && !local.isEmpty && local == remote,
        "step \(pushStep.map { "\($0.label) \($0.blocker ?? "")" } ?? "none"), notice \(model.notice ?? ""), "
          + "local \(local), origin \(remote)")

      // (5) 创建 PR: gh gets Electron's `pr create` (run.ts createPr, no writer: the session's title).
      let prReady = await wait(seconds: 20) {
        guard let state = model.gitState(rowA, agentTitle: title) else { return false }
        return GitButton.stepOf(state, .pr)?.blocker == nil
      }
      let prStep = model.gitState(rowA, agentTitle: title).flatMap { GitButton.stepOf($0, .pr) }
      await model.runGitStep(.pr, row: rowA, agentTitle: title)
      let log = (try? String(contentsOfFile: "\(ghDir)/gh.log", encoding: .utf8)) ?? ""
      let calls = log.split(separator: "\u{1e}").map { $0.split(separator: "\u{1f}", omittingEmptySubsequences: false) }
      let create = calls.first { $0.count > 1 && $0[0] == "pr" && $0[1] == "create" }.map { $0.map(String.init) }
      let expected = [
        "pr", "create", "--repo=github.com/acme/widget", "--head=feat-a", "--base=main", "--title=\(title ?? "")",
      ]
      check(
        "创建 PR calls gh pr create with the branch, its base and the session's title",
        prReady
          && create.map { Array($0.prefix(6)) == expected && $0.contains("--body=- a changes shared.txt") } == true,
        "step \(prStep.map { "\($0.label) \($0.blocker ?? "")" } ?? "none"), notice \(model.notice ?? ""), "
          + "gh \(create ?? [])")

      // (6) 删除 worktree… on h: confirmed, gone from git and from the workspace with its session.
      if let rowH = row("feat-h") {
        let deleting = Task { await model.delete(rowH) }
        let asked = await wait(seconds: 5) { model.confirmation != nil }
        let message = model.confirmation?.message ?? ""
        await confirm(model)
        await deleting.value
        let listing = await git(root, ["worktree", "list"]).out
        await host.store.flush()
        let file = (try? String(contentsOfFile: "\(profile)/workspace.json", encoding: .utf8)) ?? ""
        check(
          "删除 worktree… removes the worktree and its session from the workspace",
          asked && !listing.contains(path("h")) && !file.contains("s-h") && !file.contains(path("h"))
            && file.contains("s-a"),
          "asked \"\(message)\", notice \(model.notice ?? ""), worktree list has h: \(listing.contains(path("h"))), "
            + "workspace.json has s-h: \(file.contains("s-h")), has h: \(file.contains(path("h")))")
      } else {
        check("删除 worktree… removes the worktree and its session from the workspace", false, "no feat-h row")
      }
      model.refresh()
      _ = await wait(seconds: 10) { row("feat-h") == nil }

      // (7) ⌘ click f, ⇧ click g: both picked; 删除 removes both.
      if let rowF = row("feat-f"), let rowG = row("feat-g") {
        model.pick(rowF, range: false)
        model.pick(rowG, range: true)
        let picked = model.pickedRows.map(\.name)
        let deleting = Task { await model.deletePicked() }
        let asked = await wait(seconds: 5) { model.confirmation != nil }
        let message = model.confirmation?.message ?? ""
        await confirm(model)
        await deleting.value
        let listing = await git(root, ["worktree", "list"]).out
        check(
          "⌘ / ⇧ click picks two rows and 删除 removes both",
          picked == ["feat-f", "feat-g"] && asked && !listing.contains(path("f")) && !listing.contains(path("g")),
          "picked \(picked), asked \"\(message)\", notice \(model.notice ?? ""), list \(listing)")
      } else {
        check("⌘ / ⇧ click picks two rows and 删除 removes both", false, "no feat-f / feat-g row")
      }
      model.refresh()
      _ = await wait(seconds: 10) { row("feat-f") == nil && model.drawn.all.allSatisfy(\.info.detailed) }

      // (8) 全部清理: only what Electron's rule allows (c); d (untracked file) and e (unmerged) stay.
      let cleanable = model.drawn.cleanable
      let cleaning = Task { await model.cleanUp(cleanable) }
      let asked = await wait(seconds: 5) { model.confirmation != nil }
      let detail = model.confirmation?.detail ?? ""
      await confirm(model)
      _ = await cleaning.value
      let listing = await git(root, ["worktree", "list"]).out
      check(
        "全部清理 removes only the merged, clean worktree without a session",
        cleanable.map(\.name) == ["old-c"] && asked && !listing.contains(path("c")) && listing.contains(path("d"))
          && listing.contains(path("e")),
        "cleanable \(cleanable.map(\.name)), asked \"\(detail)\", notice \(model.notice ?? ""), list \(listing)")
      return results
    }

    /// Presses the dialog's destructive button once the sheet is on screen, as a click does, then waits for it to
    /// close (answering the model directly while the sheet still animates in tears AppKit's sheet down mid-animation).
    private static func confirm(_ model: WorktreePanelModel) async {
      let label = model.confirmation?.confirmLabel ?? ""
      func button() -> NSButton? {
        for window in NSApp.windows {
          guard let sheet = window.attachedSheet, sheet.isVisible, let view = sheet.contentView else { continue }
          if let found = buttons(in: view).first(where: { $0.title == label }) { return found }
        }
        return nil
      }
      guard await wait(seconds: 5, { button() != nil }), let found = button() else {
        model.answerPending(true)
        return
      }
      try? await Task.sleep(for: .milliseconds(500))
      found.performClick(nil)
      _ = await wait(seconds: 5) { model.confirmation == nil && !NSApp.windows.contains { $0.attachedSheet != nil } }
    }

    private static func buttons(in view: NSView) -> [NSButton] {
      (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }

    private static func git(_ cwd: String, _ args: [String]) async -> (code: Int32, out: String) {
      await Task.detached {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
      }.value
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
