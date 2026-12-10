// Debug builds only: `-WaviFilesPanelCheck <out.json>` with `-WaviProfile <dir>` and `-WaviInspector files` checks the
// right panel's 文件 view on real data, then quits (0 when every check passed). The profile's workspace.json has one
// project whose main checkout is a throwaway git repository with a terminal session as its active one; the repository
// has `src/app.ts` committed and changed (line 2 changed, line 4 added), `notes.txt` untracked, `drafts/` an untracked
// folder, `staged.txt` added to the index, `gone.txt` deleted, `build/` ignored, `logo.bin` binary and `big.txt` over
// 1 MB. The check compares what the view draws with the file system and with `git status --porcelain`, opens folders
// and previews through the store the rows and keys drive, filters the tree by name, by path and to the changed files
// against `git ls-files` / `git status`, then creates and changes files while the view shows them.
#if DEBUG
  import AppKit
  import WaviCore
  import WaviKit

  @MainActor
  enum FilesPanelCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    /// The tree's rows as last drawn.
    static var drawnRows: [FileTreeRow] = []
    /// The preview as last drawn: its file, its lines and its kind (text, binary, too-large, missing, error).
    static var drawnPreview: (path: String, lines: [PreviewLine], kind: String) = ("", [], "")
    /// The rendered Markdown file as last drawn, or ("", []) while none is.
    static var drawnMarkdown: (path: String, blocks: [MarkdownBlock]) = ("", [])

    /// How long a change on disk may take to show: the watch's 250 ms debounce (WorktreeFiles.watchDebounceMs, the
    /// Electron app's WATCH_DEBOUNCE_MS), FSEvents' 50 ms and the reads after it, with room for a loaded machine.
    private static let refreshLimitMs = 2000

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ terminals: Terminals, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviFilesPanelCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          let results = await run(store, profiled: defaults.string(forKey: "WaviProfile") != nil)
          if case .ready(let daemon) = terminals.phase { await daemon.connection.shutdown(killSessions: true) }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          exit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func run(_ store: WorkspaceStore, profiled: Bool) async -> [Result] {
      guard profiled, !store.isPreview else {
        return [Result(check: "files", pass: false, detail: "launch with -WaviProfile <dir> and without -WaviPreview")]
      }
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      _ = await wait(ms: 15000) { store.loaded }
      guard let id = store.activeSession, let root = store.worktree(of: id)?.path else {
        return [Result(check: "files", pass: false, detail: "no active session with a worktree")]
      }
      let files = FilesStore.shared
      let drawn = await wait(ms: 10000) { !drawnRows.isEmpty && files.files(root).status != nil }
      guard drawn else {
        return [Result(check: "files", pass: false, detail: "the view drew no rows (is -WaviInspector files set?)")]
      }

      // 1. The top level is the folder's entries minus .git, folders first, by name.
      let top = drawnRows.filter { $0.depth == 0 }.map { DirEntry(name: $0.name, dir: $0.dir) }
      let expectedTop = listing(root, "")
      check(
        "the top level lists the folder's entries (without .git), folders first", top == expectedTop,
        "drawn \(names(top)), file system \(names(expectedTop))")

      // 2. Opening a folder (what a click on it and → do) lists its entries one level in.
      files.toggle(root, "src")
      _ = await wait(ms: 3000) { drawnRows.contains { $0.path.hasPrefix("src/") } }
      let inSrc = drawnRows.filter { $0.depth == 1 && $0.path.hasPrefix("src/") }.map {
        DirEntry(name: $0.name, dir: $0.dir)
      }
      let expectedSrc = listing(root, "src")
      let srcRow = drawnRows.first { $0.path == "src" }
      check(
        "opening a folder lists its entries under it", inSrc == expectedSrc && srcRow?.expanded == true,
        "drawn \(names(inSrc)), file system \(names(expectedSrc)), src open \(srcRow?.expanded ?? false)")
      files.toggle(root, "drafts")
      _ = await wait(ms: 3000) { drawnRows.contains { $0.path.hasPrefix("drafts/") } }

      // 4. Every drawn row's mark is what `git status --porcelain` says.
      let porcelain = gitStatus(root)
      var wrong: [String] = []
      for row in drawnRows {
        let expected = expectedMark(row, porcelain)
        if row.mark?.rawValue != expected {
          wrong.append("\(row.path): \(row.mark?.rawValue ?? "-") ≠ \(expected ?? "-")")
        }
      }
      let marked = drawnRows.compactMap { row in row.mark.map { "\(row.path) \($0.rawValue)" } }
      let ignored = drawnRows.first { $0.path == "build" }?.ignored == true
      check(
        "the git letters match git status --porcelain (folders with changes •), ignored entries dimmed",
        wrong.isEmpty && !marked.isEmpty && ignored,
        "porcelain \(porcelain.map { "\($0.xy) \($0.path)" }), drawn \(marked), wrong \(wrong), build ignored \(ignored)"
      )

      await filterChecks(files, root, porcelain, check)
      await highlightChecks(files, root, check)
      await markdownChecks(files, root, check)

      // Dragging a row carries the entry's file URL (a terminal or another app gets its absolute path).
      let provider = files.dragItem(root, "src/app.ts")
      let types = provider.registeredTypeIdentifiers
      let dragged: URL? = await withCheckedContinuation { done in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
      }
      let expectedURL = URL(fileURLWithPath: root + "/src/app.ts").resolvingSymlinksInPath()
      check(
        "dragging a row carries the entry's file URL",
        types.contains("public.file-url") && dragged?.resolvingSymlinksInPath() == expectedURL,
        "types \(types), url \(dragged?.path ?? "-")")

      // 3. Previewing a file (double-click, ⏎) shows its content exactly, with the changed lines marked.
      let app = "src/app.ts"
      let appText = (try? String(contentsOfFile: root + "/" + app, encoding: .utf8)) ?? ""
      let shown = await preview(files, root, app, kind: "text")
      let text = drawnPreview.lines.map(\.text).joined(separator: "\n") + "\n"
      let marks = drawnPreview.lines.compactMap { line in line.mark.map { "\(line.number) \($0.rawValue)" } }
      check(
        "previewing a file shows its content exactly, its changed lines marked",
        shown && text == appText && marks == ["2 mod", "4 add"],
        "kind \(drawnPreview.kind), same text \(text == appText) (\(drawnPreview.lines.count) lines), marks \(marks)")
      let notes = await preview(files, root, "notes.txt", kind: "text")
      let allAdded = notes && !drawnPreview.lines.isEmpty && drawnPreview.lines.allSatisfy { $0.mark == .add }
      let binary = await preview(files, root, "logo.bin", kind: "binary")
      let large = await preview(files, root, "big.txt", kind: "too-large")
      check(
        "an untracked file is all added lines; a binary file and one over 1 MB say so",
        allAdded && binary && large, "untracked \(allAdded), binary \(binary), over 1 MB \(large)")

      // 5. A file made on disk shows up; a change to the previewed file shows in the preview.
      files.showPreview(root, nil)
      let start = Date()
      FileManager.default.createFile(atPath: root + "/fresh.txt", contents: Data("new\n".utf8))
      let appeared = await wait(ms: refreshLimitMs) {
        drawnRows.contains { $0.path == "fresh.txt" && $0.mark == .untracked }
      }
      let appearedMs = Int(Date().timeIntervalSince(start) * 1000)
      check(
        "a file created while the view shows the folder appears, untracked, within \(refreshLimitMs) ms", appeared,
        "fresh.txt drawn \(drawnRows.contains { $0.path == "fresh.txt" }) after \(appearedMs) ms, mark "
          + "\(drawnRows.first { $0.path == "fresh.txt" }?.mark?.rawValue ?? "-")")

      _ = await preview(files, root, app, kind: "text")
      let changed = appText + "line five from the check\n"
      let edited = Date()
      try? Data(changed.utf8).write(to: URL(fileURLWithPath: root + "/" + app))
      let updated = await wait(ms: refreshLimitMs) {
        drawnPreview.path == app && drawnPreview.lines.map(\.text).joined(separator: "\n") + "\n" == changed
      }
      let updatedMs = Int(Date().timeIntervalSince(edited) * 1000)
      let lastMark = drawnPreview.lines.last?.mark
      check(
        "a change to the previewed file shows in the preview within \(refreshLimitMs) ms", updated,
        "after \(updatedMs) ms: \(drawnPreview.lines.count) lines, last \"\(drawnPreview.lines.last?.text ?? "")\" "
          + "marked \(lastMark?.rawValue ?? "-")")
      files.showPreview(root, nil)
      return results
    }

    // MARK: Filter (FilesView.tsx's filter row)

    /// The filter narrows the tree to the files whose name (or path, with a "/") contains the query, with their folders
    /// open above them; 有改动 shows only what `git status` lists; clearing either brings the tree back as it was.
    private static func filterChecks(
      _ files: FilesStore, _ root: String, _ porcelain: [(xy: String, path: String)],
      _ check: (String, Bool, String) -> Void
    ) async {
      let tree = drawnRows.map(\.path)
      let listed = gitLines(root, ["ls-files", "--cached", "--others", "--exclude-standard"])
      /// The drawn leaves (files, or folders drawn without children) and whether every drawn folder sits above one.
      func shape() -> (leaves: Set<String>, foldersAbove: Bool) {
        let leaves = drawnRows.filter { row in !row.dir || !drawnRows.contains { $0.path.hasPrefix(row.path + "/") } }
        let paths = Set(leaves.map(\.path))
        // A folder drawn empty is a listed path itself ("drafts/", an untracked folder).
        let above = drawnRows.filter(\.dir).allSatisfy { dir in
          paths.contains(dir.path) || paths.contains { $0.hasPrefix(dir.path + "/") }
        }
        return (paths, above)
      }

      for query in ["UTIL", "src/l", "app"] {
        files.setFilter(root, query)
        let needle = query.lowercased()
        let expected = Set(
          listed.filter { path in
            (needle.contains("/") ? path : FileTreeModel.baseName(path)).lowercased().contains(needle)
          })
        _ = await wait(ms: 5000) { Set(shape().leaves) == expected }
        let drawn = shape()
        check(
          "the filter \"\(query)\" narrows the tree to the matching files, their folders open above them",
          drawn.leaves == expected && drawn.foldersAbove && !expected.isEmpty,
          "drawn \(drawn.leaves.sorted()), expected \(expected.sorted()), folders above \(drawn.foldersAbove)")
      }

      // A folder closes inside the filtered tree, and the filter's text survives it.
      files.setFilter(root, "app")
      _ = await wait(ms: 3000) { drawnRows.contains { $0.path == "src/app.ts" } }
      files.toggle(root, "src")
      let closed = await wait(ms: 3000) { !drawnRows.contains { $0.path.hasPrefix("src/") } }
      let srcClosed = drawnRows.first { $0.path == "src" }?.expanded == false
      files.setFilter(root, "")
      let cleared = await wait(ms: 3000) { drawnRows.map(\.path) == tree }
      check(
        "a folder closes in the filtered tree; clearing the filter brings back the tree as it was",
        closed && srcClosed && cleared,
        "src closed \(closed && srcClosed), cleared \(cleared): \(drawnRows.count) rows, before \(tree.count)")

      files.setChangedOnly(root, true)
      let changed = Set(porcelain.map(\.path).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
      _ = await wait(ms: 5000) { shape().leaves == changed }
      let onlyChanged = shape()
      let lettersMatch = drawnRows.allSatisfy { row in row.mark?.rawValue == expectedMark(row, porcelain) }
      files.setChangedOnly(root, false)
      let back = await wait(ms: 3000) { drawnRows.map(\.path) == tree }
      check(
        "有改动 shows only the paths git status lists, with their letters; turning it off restores the tree",
        onlyChanged.leaves == changed && onlyChanged.foldersAbove && lettersMatch && back,
        "drawn \(onlyChanged.leaves.sorted()), git status \(changed.sorted()), letters \(lettersMatch), back \(back)")
    }

    // MARK: Highlight (preview-model.ts, gui/highlight.ts)

    /// The first highlight makes the one JSContext (measured: time and the app's footprint around it); a 2000-line file
    /// is then timed warm. A Swift and a TypeScript file preview in colour: tokens of several scopes, runs of different
    /// colours; a file over the preview's limit stays plain.
    private static func highlightChecks(
      _ files: FilesStore, _ root: String, _ check: (String, Bool, String) -> Void
    ) async {
      let long = (try? String(contentsOfFile: root + "/code/long.ts", encoding: .utf8)) ?? ""
      let lineCount = long.split(separator: "\n", omittingEmptySubsequences: false).count - 1
      let before = footprint()
      var start = Date()
      let cold = await CodeHighlighter.shared.lines(long, language: "typescript", max: Highlight.maxPreviewChars)
      let coldMs = Int(Date().timeIntervalSince(start) * 1000)
      let after = footprint()
      start = Date()
      let warm = await CodeHighlighter.shared.lines(long, language: "typescript", max: Highlight.maxPreviewChars)
      let warmMs = Int(Date().timeIntervalSince(start) * 1000)
      check(
        "a \(lineCount)-line TypeScript file highlights (first call makes the JSContext), the same lines both times",
        lineCount == 2000 && cold != nil && cold == warm,
        "first \(coldMs) ms, warm \(warmMs) ms; phys_footprint \(before / 1_048_576) MB → \(after / 1_048_576) MB "
          + "(+\((after - before) / 1_048_576) MB) around the first call; \(cold?.count ?? 0) lines")

      for path in ["code/Row.swift", "src/lib/util.ts"] {
        let shown = await preview(files, root, path, kind: "text")
        let roles = Set(drawnPreview.lines.flatMap { $0.tokens ?? [] }.compactMap { Highlight.role($0.kind) })
        let colours = drawnPreview.lines.map { line -> Int in
          Set(line.colored?.runs.map { $0.foregroundColor.map { "\($0)" } ?? "plain" } ?? []).count
        }
        check(
          "\(path)'s preview is coloured: tokens of several scopes, runs of different colours on one line",
          shown && roles.count >= 3 && (colours.max() ?? 0) >= 2,
          "roles \(roles.map(\.rawValue).sorted()), most colours on a line \(colours.max() ?? 0), "
            + "lines \(drawnPreview.lines.count)")
      }
      let plain = await preview(files, root, "code/wide.ts", kind: "text")
      let uncoloured = drawnPreview.lines.allSatisfy { $0.tokens == nil }
      check(
        "a file over \(Highlight.maxPreviewChars) characters previews plain", plain && uncoloured,
        "shown \(plain), lines \(drawnPreview.lines.count), all plain \(uncoloured)")
      files.showPreview(root, nil)
    }

    // MARK: Markdown (MarkdownView.tsx)

    /// README.md opens rendered: headings with their anchors, list items with their markers, the quote, the code block
    /// exactly, the table, the rule, an underlined link; the toggle shows the source, line for line.
    private static func markdownChecks(
      _ files: FilesStore, _ root: String, _ check: (String, Bool, String) -> Void
    ) async {
      let path = "README.md"
      let text = (try? String(contentsOfFile: root + "/" + path, encoding: .utf8)) ?? ""
      files.select(root, path)
      files.showPreview(root, path)
      let rendered = await wait(ms: 5000) { drawnMarkdown.path == path }
      let blocks = drawnMarkdown.blocks
      let headings = blocks.compactMap { block -> String? in
        guard case .heading(let level, let slug) = block.kind else { return nil }
        return "h\(level) \(slug)"
      }
      let markers = blocks.filter { $0.listDepth > 0 }.map {
        "\($0.listDepth)\($0.marker ?? "") \(String($0.text.characters))"
      }
      let code = blocks.compactMap { block -> String? in
        guard case .code(let language, let text) = block.kind else { return nil }
        return "\(language ?? "-"):\(text)"
      }
      let tables = blocks.compactMap { block -> String? in
        guard case .table(let rows, let header) = block.kind else { return nil }
        return "\(rows.count)x\(rows.first?.count ?? 0) header \(header) "
          + rows.map { $0.map { String($0.characters) }.joined(separator: "|") }.joined(separator: "/")
      }
      let quoted = blocks.filter { $0.quote > 0 }.map { String($0.text.characters) }
      let rules = blocks.filter { $0.kind == .rule }.count
      let link = blocks.contains { block in block.text.runs.contains { $0.link != nil && $0.underlineStyle != nil } }
      let expectedMarkers = ["1• first", "2• nested", "1• second", "11. one", "12. two"]
      check(
        "README.md renders as Markdown: headings, list items, quote, code block, table, rule and link",
        rendered && headings == ["h1 readme", "h2 usage"] && markers == expectedMarkers
          && code == ["swift:let x = 1\nprint(x)"] && tables == ["3x2 header 1 Name|Value/a|1/b|2"]
          && quoted == ["quoted line"] && rules == 1 && link,
        "rendered \(rendered); headings \(headings); list \(markers); code \(code); tables \(tables); "
          + "quote \(quoted); rules \(rules); link \(link)")

      files.setPreviewSource(root, true)
      let source = await wait(ms: 3000) {
        drawnMarkdown.path.isEmpty && drawnPreview.path == path
          && drawnPreview.lines.map(\.text).joined(separator: "\n") + "\n" == text
      }
      files.setPreviewSource(root, false)
      let back = await wait(ms: 3000) { drawnMarkdown.path == path }
      check(
        "the toggle shows README.md's source line for line, and the rendered file again", source && back,
        "source \(source) (\(drawnPreview.lines.count) lines), rendered again \(back)")
      files.showPreview(root, nil)
    }

    /// The app's phys_footprint (what Activity Monitor calls Memory), in bytes.
    private static func footprint() -> Int {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
      let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    // MARK: Helpers

    private static func gitLines(_ root: String, _ args: [String]) -> [String] {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root] + args
      let pipe = Pipe()
      process.standardOutput = pipe
      try? process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private static func preview(_ files: FilesStore, _ root: String, _ path: String, kind: String) async -> Bool {
      files.select(root, path)
      files.showPreview(root, path)
      return await wait(ms: 5000) { drawnPreview.path == path && drawnPreview.kind == kind }
    }

    /// The folder's entries as the file system has them, sorted as JavaScript's `localeCompare(…, 'en', { numeric: true })` sorts them, folders first.
    private static func listing(_ root: String, _ dir: String) -> [DirEntry] {
      let folder = dir.isEmpty ? root : root + "/" + dir
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
      let entries = names.filter { $0 != ".git" }.map { name -> DirEntry in
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: folder + "/" + name, isDirectory: &isDir)
        return DirEntry(name: name, dir: isDir.boolValue)
      }
      return entries.sorted { a, b in
        a.dir != b.dir
          ? a.dir
          : a.name.compare(b.name, options: [.caseInsensitive, .numeric], locale: Locale(identifier: "en"))
            == .orderedAscending
      }
    }

    private static func names(_ entries: [DirEntry]) -> String {
      entries.map { $0.dir ? $0.name + "/" : $0.name }.joined(separator: " ")
    }

    private static func gitStatus(_ root: String) -> [(xy: String, path: String)] {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root, "status", "--porcelain"]
      let pipe = Pipe()
      process.standardOutput = pipe
      try? process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self).split(separator: "\n").map { line in
        (String(line.prefix(2)), String(line.dropFirst(3)))
      }
    }

    /// The mark a row should carry: a file's letter (?? untracked, A added, D deleted, else modified), an untracked
    /// folder's U, or • on a folder with changes below it.
    private static func expectedMark(_ row: FileTreeRow, _ porcelain: [(xy: String, path: String)]) -> String? {
      func letter(_ xy: String) -> String {
        if xy == "??" { return "U" }
        if xy.contains("A") { return "A" }
        if xy.contains("D") { return "D" }
        return "M"
      }
      if let exact = porcelain.first(where: { $0.path == row.path || $0.path == row.path + "/" }) {
        return letter(exact.xy)
      }
      if let folder = porcelain.first(where: { $0.path.hasSuffix("/") && row.path.hasPrefix($0.path) }) {
        return letter(folder.xy)
      }
      return row.dir && porcelain.contains { $0.path.hasPrefix(row.path + "/") } ? "•" : nil
    }

    private static func wait(ms: Int, _ done: () -> Bool) async -> Bool {
      for _ in 0..<(ms / 50) {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(50))
      }
      return done()
    }
  }
#endif
