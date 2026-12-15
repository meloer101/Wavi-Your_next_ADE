// `-WaviArchiveCheck <out.json>` (Debug builds only): 归档 and its restore from ⌘K 历史 (PRD F15), then 合并后自动归档.
// Worktree b (feat-b, one commit and an uncommitted wip.txt, session s-b) is archived as the git button's 归档 does
// (the confirmation answered yes), listed in ⌘K 历史, and restored from there; worktree m (feat-m, merged into main,
// session s-m) is archived once a PR is seen open, then merged. Writes the results as JSON and quits. The fixture is
// the profile's workspace.json: project `widget` (any id) at a git repository on main, its main worktree under an id
// other than `wm`, worktrees `wb` (feat-b) and `wm` (feat-m, base main), shell sessions `s-b` (titled `Session B`)
// and `s-m`.
import Foundation
import WaviKit

#if DEBUG
  @MainActor
  enum ArchiveCheck {
    struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ buttons: GitButtons, _ overlays: Overlays, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviArchiveCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          let results = await run(store, buttons, overlays)
          if case .ready(let daemon) = buttons.terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, _ buttons: GitButtons, _ overlays: Overlays) async -> [Result] {
      guard !store.isPreview, UserDefaults.standard.string(forKey: "WaviProfile") != nil else {
        return [Result(check: "archive", pass: false, detail: "launch with -WaviProfile and without -WaviPreview")]
      }
      for _ in 0..<100 where !store.loaded { await GitPanelCheck.settle() }
      guard let b = buttons.place("s-b") else {
        return [Result(check: "archive", pass: false, detail: "no s-b session in the profile")]
      }
      var asked: [String] = []
      GitAlerts.answer = { message in
        asked.append(message)
        return true
      }
      var selected: [String?] = []
      buttons.select = { selected.append($0) }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      func git(_ path: String, _ args: [String]) async -> String {
        await GitPanelCheck.git(path, args).trimmingCharacters(in: .whitespacesAndNewlines)
      }

      // 归档: confirmed, then the worktree is folded away with a snapshot ref.
      await buttons.archive(b)
      let mark = store.file.worktrees.first { $0.id == "wb" }?.archived
      check("归档 asks first", asked == ["归档 feat-b"], "\(asked)")
      check(
        "worktree wb is archived, s-b off the sidebar", mark != nil && store.shell.row("s-b") == nil,
        "\(String(describing: mark)) · result \(String(describing: buttons.result(b)))")
      let refs = await git(b.root, ["for-each-ref", "--format=%(refname)", "refs/wavi/archive/"])
      let ref = mark.flatMap { Archive.archiveRefName($0.id) } ?? "-"
      check("the snapshot ref exists", refs.split(separator: "\n").contains { $0 == ref }, "\(ref) in [\(refs)]")
      let saved = await GitPanelCheck.wait(seconds: 5) {
        let file = (AppProfile.dir as NSString).appendingPathComponent("workspace.json")
        return ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").contains("\"archived\"")
      }
      check("workspace.json keeps the archived marker", saved, AppProfile.dir)

      // ⌘K 历史 lists it.
      let history = store.file.historyEntries(lang: buttons.lang)
      check(
        "⌘K 历史 lists Session B",
        history.count == 1 && history.first?.target == .archived("wb") && history.first?.title == "Session B"
          && history.first?.detail.hasPrefix("widget · feat-b · ") == true && history.first?.section == .history,
        history.map { "\($0.title) — \($0.detail)" }.joined(separator: "; "))
      let ranked = PaletteMatch.rank(store.shell.paletteEntries() + history, "历史")
      check(
        "typing 历史 finds it first", ranked.first?.entry.target == .archived("wb"),
        ranked.prefix(3).map(\.entry.title).joined(separator: ", "))
      overlays.palette = true
      await GitPanelCheck.settle()
      overlays.palette = false

      // Restore: the worktree and its session come back with the uncommitted file.
      await buttons.restore("wb")
      let back = store.file.worktrees.first { $0.id == "wb" }
      let wip = FileManager.default.fileExists(atPath: (b.path as NSString).appendingPathComponent("wip.txt"))
      let branch = await git(b.path, ["rev-parse", "--abbrev-ref", "HEAD"])
      check(
        "restore brings wb and s-b back", back != nil && back?.archived == nil && store.shell.row("s-b") != nil,
        "\(String(describing: back?.archived))")
      check("restore shows s-b", selected.last == "s-b", "\(selected)")
      check("the folder is back on feat-b with wip.txt", wip && branch == "feat-b", "\(branch) wip \(wip)")
      check("历史 is empty again", store.file.historyEntries(lang: buttons.lang).isEmpty, "")

      // 合并后自动归档 (setting on here only): a PR seen open, then merged, arms worktree m (merged into main).
      guard let m = buttons.place("s-m") else {
        check("合并后自动归档", false, "no s-m session in the profile")
        return results
      }
      let auto = AutoArchiver(buttons: buttons, isOn: { true })
      auto.see(b.path, number: 9, state: .merged)
      check("a PR merged before this window does not arm", auto.armed[b.path] == nil, "")
      auto.see(m.path, number: 7, state: .open)
      auto.see(m.path, number: 7, state: .merged)
      check("PR #7 open then merged arms m", auto.armed[m.path] == .pr, "\(auto.armed)")
      await auto.evaluate(m.path)
      let autoMark = store.file.worktrees.first { $0.id == "wm" }?.archived
      check(
        "m is archived automatically", autoMark != nil && auto.armed[m.path] == nil,
        "\(String(describing: autoMark)) · state \(String(describing: buttons.state(m)?.primary))")
      return results
    }
  }
#endif
