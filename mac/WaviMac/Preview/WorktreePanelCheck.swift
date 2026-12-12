// Debug builds only: `-WaviWorktreePanelCheck <out.json>` with `-WaviProfile <dir>` and `-WaviInspector worktree`
// checks the right panel's Worktree view on a throwaway repository, through the model the view draws and the calls
// its buttons make, then quits (0 when every check passed). The profile's workspace.json has one project whose main
// checkout is on `main` and a linked worktree on `feat` (`branch.feat.base=main`) with one commit, one modified and one
// untracked file; the shown session is in the feat worktree. The repository must sit next to the profile (same parent
// folder): the check commits there and refuses any other. It checks: (1) both worktrees are rows; (2) feat's changed
// files are exactly what `git status --porcelain` lists; (3) a file written into the worktree shows within the
// Electron refresh time (250 ms watch debounce + 1000 ms throttle + the read: 3 s); (4) 合并到 main… then 合并 (the
// sheet's precheck, then ShipService.shipToMain) leaves feat's change on main as one squash commit and the sheet says
// 已合并到 main; (5) a conflicting commit on both sides makes the sheet list the conflicted file and offer no 合并.
#if DEBUG
  import AppKit
  import WaviKit

  @MainActor
  enum WorktreePanelCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    private static var started = false

    /// Called by the live view once it has its model.
    static func startIfRequested(_ model: WorktreePanelModel, _ defaults: UserDefaults = .standard) {
      guard !started, let out = defaults.string(forKey: "WaviWorktreePanelCheck") else { return }
      started = true
      let profile = defaults.string(forKey: "WaviProfile")
      Task { @MainActor in
        let results = await run(model, profile: profile)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? encoder.encode(results).write(to: URL(fileURLWithPath: out))
        await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
      }
    }

    private static func run(_ model: WorktreePanelModel, profile: String?) async -> [Result] {
      let root = model.root
      guard let profile,
        URL(fileURLWithPath: root).deletingLastPathComponent().standardized
          == URL(fileURLWithPath: profile).deletingLastPathComponent().standardized
      else {
        return [Result(check: "setup", pass: false, detail: "the project \(root) must sit next to -WaviProfile")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }

      // (1) Both worktrees are rows.
      let listed = await wait(seconds: 15) { model.drawn.all.count >= 2 }
      let names = model.drawn.all.map(\.name)
      check(
        "the view lists both worktrees", listed && names.contains("main") && names.contains("feat"),
        "rows \(names), places \(model.drawn.all.map(\.place)), metas \(model.drawn.all.map(\.meta))")
      guard let feat = model.drawn.all.first(where: { $0.name == "feat" }) else { return results }
      let path = feat.info.path

      // (2) The shown session's worktree is the selected one; its files are git status's.
      var porcelain = await statusPaths(path)
      let read = await wait(seconds: 10) { model.changes?.path == path && !(model.changes?.files.isEmpty ?? true) }
      var shown = Set(model.changes?.files.map(\.path) ?? [])
      check(
        "feat's changed files are exactly what git status --porcelain lists", read && shown == porcelain,
        "view \(shown.sorted()), git \(porcelain.sorted())")

      // (3) A file written now shows within the refresh time.
      let start = Date()
      FileManager.default.createFile(atPath: "\(path)/written-by-check.txt", contents: Data("hi\n".utf8))
      let updated = await wait(seconds: 6) {
        model.changes?.files.contains { $0.path == "written-by-check.txt" } == true
      }
      let ms = Int(Date().timeIntervalSince(start) * 1000)
      porcelain = await statusPaths(path)
      shown = Set(model.changes?.files.map(\.path) ?? [])
      check(
        "a file written into the worktree shows within 3 s", updated && ms <= 3000 && shown == porcelain,
        "after \(ms) ms; view \(shown.sorted()), git \(porcelain.sorted())")

      // (4) 合并到 main… → the sheet's check → 合并.
      let featSubject = await git(path, ["log", "-1", "--format=%s", "feat"]).out
      model.openMerge(feat)
      guard let sheet = model.merge else {
        check("合并到 main… opens the sheet", false, "no sheet")
        return results
      }
      let ready = await wait(seconds: 10) { sheet.ready != nil }
      let lines = sheet.ready.map(MergeLines.checkLines)?.map(\.text) ?? []
      check(
        "the sheet's precheck offers 合并", ready && sheet.mergeable,
        "phase \(sheet.phase), lines \(lines)")
      await sheet.merge()
      var doneLines: [String] = []
      if case .done(_, let shownLines) = sheet.phase { doneLines = shownLines.map { "\($0.text) \($0.meta ?? "")" } }
      let mainLog = await git(root, ["log", "main", "--format=%B"]).out
      let diff = await git(root, ["diff", "--stat", "main", "feat", "--"]).out
      check(
        "合并 merges feat into main and the sheet says so",
        doneLines.first?.hasPrefix(String(ui: "已合并到 \("main")")) == true && mainLog.contains(featSubject)
          && diff.isEmpty,
        "sheet \(doneLines), failure \(sheet.failure ?? "none"), main log has \"\(featSubject)\": "
          + "\(mainLog.contains(featSubject)), diff main..feat \"\(diff)\"")
      model.closeMerge()

      // (5) Both sides change the same line: the sheet shows the conflict.
      _ = await git(root, ["checkout", "-q", "main"])
      try? "main side\n".write(toFile: "\(root)/conflict.txt", atomically: true, encoding: .utf8)
      _ = await git(root, ["add", "conflict.txt"])
      _ = await git(root, ["commit", "-q", "-m", "main changes conflict.txt"])
      try? "feat side\n".write(toFile: "\(path)/conflict.txt", atomically: true, encoding: .utf8)
      _ = await git(path, ["add", "conflict.txt"])
      _ = await git(path, ["commit", "-q", "-m", "feat changes conflict.txt"])
      try? await Task.sleep(for: .seconds(1))
      let fresh = model.drawn.all.first { $0.name == "feat" } ?? feat
      model.openMerge(fresh)
      if let conflictSheet = model.merge {
        let checked = await wait(seconds: 10) { conflictSheet.ready != nil }
        let conflicts = conflictSheet.conflicts.map(\.path)
        let texts = conflictSheet.ready.map(MergeLines.checkLines)?.map(\.text) ?? []
        check(
          "a conflicting change shows the conflict state",
          checked && conflicts.contains("conflict.txt")
            && !conflictSheet.mergeable,
          "conflicts \(conflicts), lines \(texts)")
        model.closeMerge()
      } else {
        check("a conflicting change shows the conflict state", false, "no sheet")
      }
      return results
    }

    /// The paths `git status --porcelain` lists (a rename's new path), as the view writes them.
    private static func statusPaths(_ cwd: String) async -> Set<String> {
      let out = await git(cwd, ["status", "--porcelain"]).out
      var paths = Set<String>()
      for line in out.split(separator: "\n") where line.count > 3 {
        var path = String(line.dropFirst(3))
        if let arrow = path.range(of: " -> ") { path = String(path[arrow.upperBound...]) }
        paths.insert(path)
      }
      return paths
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
