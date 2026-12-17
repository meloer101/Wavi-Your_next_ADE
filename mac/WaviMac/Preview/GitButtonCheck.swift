// `-WaviGitButtonCheck <out.json>` (Debug builds only): the toolbar's git button (PRD F16, Figma 139H / 139I / 139O)
// on a throwaway repository with a bare origin and a fake gh (`-WaviGhPath`). Worktree a (feat-a, two uncommitted
// files, sessions s-a shell and s-ac claude) runs 提交 → 撤销 → 提交 → 审阅 → 推送 → 创建 PR → 合并 → 同步 (origin/main
// moved, the main checkout dirty) through GitButtons, as a click does (the first 提交 while a read of the worktree is under way); worktree x (feat-x) is a
// rebase stopped on a conflict. Confirmations are answered yes and 审阅's text is noted, not sent (no agent starts).
// Writes the results as JSON and quits.
import AppKit
import WaviKit

#if DEBUG
  @MainActor
  enum GitButtonCheck {
    struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ buttons: GitButtons, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviGitButtonCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          let results = await run(store, buttons, gh: defaults.string(forKey: "WaviGhPath"))
          if case .ready(let daemon) = buttons.terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ buttons: GitButtons, gh: String?) async -> [Result] {
      guard let gh, !store.isPreview else {
        return [Result(check: "git button", pass: false, detail: "launch with -WaviProfile and -WaviGhPath")]
      }
      for _ in 0..<100 where !store.loaded { await GitPanelCheck.settle() }
      guard let a = buttons.place("s-a"), let x = buttons.place("s-x") else {
        return [Result(check: "git button", pass: false, detail: "no s-a / s-x sessions in the profile")]
      }
      GitAlerts.answer = { _ in true }
      AgentInput.dryRun = true
      PrPage.opened = []
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func git(_ path: String, _ args: [String]) async -> String {
        await GitPanelCheck.git(path, args).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      func state(_ place: GitPlace) async -> GitButtonState? {
        await buttons.reload(place, force: true)
        return buttons.state(place)
      }
      let ghReady = await GitPanelCheck.wait(seconds: 20) { buttons.services.ghState == .ready }
      check("gh is the fake, signed in", ghReady, "\(buttons.services.ghState)")
      // The window's own selection would show the agent's session; the check keeps the one shown.
      var selected: [String?] = []
      buttons.select = { selected.append($0) }

      // 139H: 提交 first, every step in the menu in its groups.
      let first = await state(a)
      check(
        "primary is 提交 with 2 files", first?.primary.id == .commit && first?.primary.label == "提交",
        "\(String(describing: first?.primary))")
      let menu = first.map(GitMenu.items) ?? []
      let ids = menu.map { $0.map(\.id) }
      check(
        "menu groups (139H)",
        ids.count == 3 && ids[0].first == .commit && ids[0].contains(.push) && ids[0].contains(.review)
          && ids[1].contains(.update) && ids[1].contains(.merge) && ids[1].contains(.pr) && ids[1].contains(.mergePr)
          && ids[2] == [.archive],
        "\(ids.map { $0.map(\.rawValue) })")
      let rows = menu.flatMap { $0 }
      check(
        "menu: primary shows ⇧⌘M, greyed rows say why",
        rows.first?.primary == true && rows.filter(\.primary).count == 1
          && rows.allSatisfy { $0.enabled || !($0.reason ?? "").isEmpty },
        rows.map { "\($0.label)\($0.enabled ? "" : " (\($0.reason ?? "-"))")" }.joined(separator: ", "))

      // 提交: the result sentence (139O) with 撤销. Run while a read of the worktree is under way (a file change's, the
      // poll's): the step waits for it and reads again, so it says its own result, never 不是 git 仓库.
      let before = await git(a.path, ["rev-parse", "HEAD"])
      // Nothing read of it yet, as right after launch: the step has only the read under way to go on.
      buttons.forgetRead(a.path)
      let reading = Task { await buttons.reload(a, force: true) }
      // The read's task runs up to its first suspension before this one resumes (both on the main actor, in order).
      await Task.yield()
      let inFlight = buttons.isReading(a.path)
      await buttons.run(.commit, a)
      await reading.value
      let committed = await git(a.path, ["rev-parse", "HEAD"])
      let line = buttons.result(a)
      check(
        "a git step run while a read is under way shows the step's result",
        inFlight && line?.ok == true && line?.text == "已提交 2 个文件",
        "read in flight \(inFlight), result \(String(describing: line?.text))")
      let clean = await git(a.path, ["status", "--porcelain"])
      check(
        "提交 commits both files", committed != before && clean.isEmpty,
        "\(before.prefix(7)) → \(committed.prefix(7))")
      check(
        "result line 已提交 2 个文件 with 撤销 (139O)",
        line?.ok == true && line?.text == "已提交 2 个文件" && line?.undo == .commit(committed),
        "\(String(describing: line))")
      // The line sits under the toolbar, clear of the right panel (open with -WaviInspector).
      _ = await GitPanelCheck.wait(seconds: 5) { buttons.lineFrame != nil }
      let lineFrame = buttons.lineFrame ?? .zero
      let window = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
      let buttonFrame = GitAnchors.button(in: window).map { $0.convert($0.bounds, to: nil) } ?? .zero
      let panelFrame = GitAnchors.panel(in: window).map { $0.convert($0.bounds, to: nil) }
      let trailing = min(buttonFrame.maxX, (panelFrame?.minX ?? .infinity) - GitResultPlacement.gap)
      // Its top on the toolbar's bottom edge, where the ⌄ menu opens: clear of the button's glass.
      let toolbarBottom = window?.contentLayoutRect.maxY ?? 0
      check(
        "result line under the toolbar, clear of the right panel",
        lineFrame != .zero && panelFrame != nil && abs(lineFrame.maxY - toolbarBottom) < 1
          && abs(lineFrame.maxX - trailing) < 1 && !(panelFrame.map(lineFrame.intersects) ?? true),
        "line \(lineFrame) · toolbar bottom \(toolbarBottom) · panel \(String(describing: panelFrame))")
      if let undo = line?.undo { await buttons.takeBack(a, undo) }
      let back = await git(a.path, ["rev-parse", "HEAD"])
      let uncommitted = await git(a.path, ["status", "--porcelain"])
      check(
        "撤销 takes the commit back",
        back == before && uncommitted.split(separator: "\n").count == 2 && buttons.result(a)?.text == "已撤销提交",
        "\(String(describing: buttons.result(a)?.text))")
      await buttons.run(.commit, a)
      let head = await git(a.path, ["rev-parse", "HEAD"])
      check("提交 again", head != before, "\(head.prefix(7))")

      // 审阅: the agent's review command, sent to the worktree's agent session (v1.261).
      AgentInput.written = []
      await buttons.run(.review, a)
      let review = a.agentKind.map { GitButton.reviewText(kind: $0, ui: a.agentUi, base: "main", lang: buttons.lang) }
      check(
        "审阅 sends the review command to s-ac",
        review != nil && AgentInput.written.contains { $0.session == "s-ac" && $0.data == review }
          && selected.last == "s-ac",
        "\(AgentInput.written.map { "\($0.session): \($0.data)" })")

      // 推送: the branch reaches the bare origin.
      await buttons.run(.push, a)
      let remote = await git(a.root, ["ls-remote", "origin", "refs/heads/feat-a"])
      check(
        "推送 pushes feat-a", remote.hasPrefix(head) && buttons.result(a)?.ok == true,
        "\(remote.prefix(7)) · \(String(describing: buttons.result(a)?.text))")

      // 创建 PR: gh pr create after the undo time.
      await buttons.run(.pr, a)
      let log = (try? String(contentsOfFile: gh + "/gh.log", encoding: .utf8)) ?? ""
      let create = log.split(separator: "\u{1e}").first { $0.hasPrefix("pr\u{1f}create\u{1f}") } ?? ""
      check(
        "创建 PR runs gh pr create on feat-a",
        create.contains("--head=feat-a") && create.contains("--base=main")
          && buttons.result(a)?.text == "已创建 PR #7",
        "\(create.replacingOccurrences(of: "\u{1f}", with: " ")) · \(String(describing: buttons.result(a)?.text))")

      check(
        "创建 PR opens the new PR's page", PrPage.opened == ["https://github.com/acme/widget/pull/7"],
        "\(PrPage.opened ?? [])")

      // 合并: a squash of feat-a onto main in the project's checkout.
      await buttons.run(.merge, a)
      let merged = await git(a.root, ["log", "-1", "--format=%s", "main"])
      let mainFiles = await git(a.root, ["ls-tree", "--name-only", "main"])
      check(
        "合并 squashes feat-a into main",
        mainFiles.contains("a1.txt") && buttons.result(a)?.text == "已合并到 main",
        "\(merged) · \(String(describing: buttons.result(a)))")

      // 同步 when origin/main moved and the local main cannot follow (its checkout has an uncommitted change): the
      // step aligns with origin/main and its done line says so, not main.
      _ = await git(a.root, ["push", "-q", "origin", "main"])
      let side = a.root + "-upstream"
      _ = await git(a.root, ["worktree", "add", "-q", "--detach", side, "refs/remotes/origin/main"])
      try? "upstream\n".write(toFile: side + "/shared.txt", atomically: true, encoding: .utf8)
      _ = await git(side, ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qam", "upstream"])
      let upstream = await git(side, ["rev-parse", "HEAD"])
      _ = await git(side, ["push", "-q", "origin", "HEAD:refs/heads/main"])
      _ = await git(a.root, ["worktree", "remove", "--force", side])
      try? "dirty\n".write(toFile: a.root + "/shared.txt", atomically: true, encoding: .utf8)
      await buttons.run(.update, a)
      let synced = await git(a.path, ["merge-base", upstream, "HEAD"]) == upstream
      check(
        "同步 names origin/main when the local main could not catch up",
        buttons.result(a)?.text == "已从 origin/main 更新" && synced,
        "\(String(describing: buttons.result(a))) · feat-a has the upstream commit: \(synced)")
      _ = await git(a.root, ["checkout", "--", "shared.txt"])

      // 139I: a stopped rebase puts 解决冲突 first, the conflict group on top.
      let conflict = await state(x)
      let conflictIds = conflict.map(GitMenu.items)?.first?.map(\.id) ?? []
      check(
        "conflict: 解决冲突 first with the alert mark (139I)",
        conflict?.primary.id == .resolve && conflict?.primary.alert == true
          && conflict.map { GitMenu.title($0.primary.step) } == "解决冲突"
          && GitMenu.symbol(.resolve, alert: true) == "exclamationmark.triangle.fill",
        "\(String(describing: conflict?.primary))")
      check(
        "conflict group: 让 … 解决冲突 / 继续 / 中止", conflictIds == [.resolve, .continue, .abort],
        "\(conflictIds.map(\.rawValue))")
      return results
    }
  }
#endif
