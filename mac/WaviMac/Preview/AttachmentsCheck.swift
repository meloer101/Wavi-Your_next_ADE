// Debug builds only: `-WaviAttachmentsCheck <out.json>` (with `-WaviProfile <dir>`) checks ROADMAP N4 P8 on a git
// repository it makes, then quits (0 when every check passed). Nothing reaches a process: what would be written to a
// terminal is noted (TerminalFileInput.dryRun), and the terminals the links are read from are views with no process
// that the sample text is fed to.
// - the paperclip / paste / drop text for every agent Wavi supports and a shell, with bracketed paste on and off
//   (spaces and CJK in paths, a folder), pictures pasted as PNG / TIFF / JPEG saved where the TS saves them, a picture
//   with text pasting as text, a file of macOS's drag folder copied first, a GUI session's composer taking them;
// - 插入路径到终端 (`@path `, a folder with its slash, CJK), refused over a confirmation with the view's notice, ⌘⇧I;
// - URLs and paths found in terminal lines (CJK lines, a line wrapped onto two rows, a right-panel shell), only files of
//   the worktree; where each opens (browser, preview at the line, the system) and the link menus;
// - a double-click on an `.html` file opens the built-in browser; the right panel's view is kept per session and saved.
// `-WaviAttachmentsShots <dir>`: 143A (the drop outline over a terminal) and 143E (the preview at line 19), light and
// dark.
#if DEBUG
  import AppKit
  import SwiftUI
  import WaviCore
  import WaviKit

  @MainActor
  enum AttachmentsCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(
      _ store: WorkspaceStore, _ chats: ChatStore, _ defaults: UserDefaults = .standard
    ) {
      guard let path = defaults.string(forKey: "WaviAttachmentsCheck") else { return }
      let shots = defaults.string(forKey: "WaviAttachmentsShots")
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        Task { @MainActor in
          var results = await live(store, chats, shots: shots)
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }

    private static func wait(seconds: Double, _ done: () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if done() { return true }
        try? await Task.sleep(for: .milliseconds(100))
      }
      return done()
    }

    private static func git(_ dir: String, _ args: [String]) {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", dir] + args
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try? process.run()
      process.waitUntilExit()
    }

    private static let tabs = """
      // Tabs of a worktree's sessions.
      // Sessions in one worktree sit in one row of tabs.

      export interface Tab {
        id: string
        title: string
      }

      // The order they were opened in.

      import type { Session } from './types'

      export function tabOrder(ids: string[]) {
        return [...ids].sort()
      }

      export function tabsFor(
        sessions: Session[],
        worktreeId: string
      ) {
        return sessions.filter(
          (s) => s.worktree === undefined
        )
      }

      """

    /// A picture of `size` as PNG, TIFF and JPEG data.
    private static func picture() -> (png: Data, tiff: Data, jpeg: Data) {
      let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
        NSColor.systemOrange.setFill()
        rect.fill()
        return true
      }
      let tiff = image.tiffRepresentation ?? Data()
      let rep = NSBitmapImageRep(data: tiff)
      return (
        rep?.representation(using: .png, properties: [:]) ?? Data(), tiff,
        rep?.representation(using: .jpeg, properties: [:]) ?? Data()
      )
    }

    private static func live(_ store: WorkspaceStore, _ chats: ChatStore, shots: String?) async -> [Result] {
      var results: [Result] = []
      func check(_ name: String, _ pass: Bool, _ detail: String) {
        results.append(Result(check: name, pass: pass, detail: detail))
      }
      guard await wait(seconds: 10, { store.loaded }) else {
        check("the workspace loads", false, "")
        return results
      }
      TerminalFileInput.dryRun = true
      defer {
        TerminalFileInput.dryRun = false
        dropCheckTerminals()
      }
      let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("wavi-attach-\(UUID().uuidString.prefix(8))").path
      let repo = base + "/repo"
      let manager = FileManager.default
      try? manager.createDirectory(atPath: repo + "/src/renderer", withIntermediateDirectories: true)
      try? manager.createDirectory(atPath: repo + "/docs", withIntermediateDirectories: true)
      try? manager.createDirectory(atPath: base + "/My Folder", withIntermediateDirectories: true)
      try? Data(tabs.utf8).write(to: URL(fileURLWithPath: repo + "/src/renderer/tabs.ts"))
      try? Data("# 说明\n".utf8).write(to: URL(fileURLWithPath: repo + "/docs/说明.md"))
      try? Data("<!doctype html><title>page</title>".utf8).write(to: URL(fileURLWithPath: repo + "/page.html"))
      try? Data().write(to: URL(fileURLWithPath: base + "/截屏 2026 1.png"))
      try? Data("x".utf8).write(to: URL(fileURLWithPath: base + "/说明.md"))
      git(repo, ["init", "-q", "-b", "main"])
      git(repo, ["add", "-A"])
      git(repo, ["-c", "user.name=w", "-c", "user.email=w@w", "commit", "-q", "-m", "start"])
      var made: [String] = []
      defer {
        try? manager.removeItem(atPath: base)
        for path in made { try? manager.removeItem(atPath: path) }
      }
      guard let project = store.addProject(repo),
        let worktreeId = store.file.worktrees.first(where: { $0.projectId == project && $0.isMain })?.id
      else {
        check("a repository becomes a project", false, repo)
        return results
      }
      defer { store.removeProject(project) }

      // MARK: Paths into every agent

      let kinds: [AgentKind] = CliAgent.allCases.map { .agent($0) } + [.shell]
      var sessions: [AgentKind: String] = [:]
      for kind in kinds {
        let ui: SessionUi? = kind == .shell ? nil : .cli
        if let id = store.create(NewSessionRequest(project: project, plan: .current, agent: kind, ui: ui, task: nil)) {
          sessions[kind] = id
        }
      }
      let gui = store.createGui(
        NewSessionRequest(project: project, plan: .current, agent: .agent(.claude), ui: .gui, task: nil))
      guard sessions.count == kinds.count, let gui, let claude = sessions[.agent(.claude)],
        let codex = sessions[.agent(.codex)], let gemini = sessions[.agent(.gemini)], let shell = sessions[.shell]
      else {
        check("a session of every agent and a GUI session are made", false, "\(sessions.count) of \(kinds.count)")
        return results
      }
      let picked = [base + "/My Folder", base + "/截屏 2026 1.png", base + "/说明.md"]
      let words = [base + "/My\\ Folder", base + "/截屏\\ 2026\\ 1.png", base + "/说明.md"]
      let start = "\u{1b}[200~"
      let end = "\u{1b}[201~"
      var wrong: [String] = []
      for kind in kinds {
        guard let id = sessions[kind] else { continue }
        _ = makeCheckTerminal(id, columns: 80, rows: 6, text: "\u{1b}[?2004h> ")
        TerminalFileInput.written = []
        TerminalFileInput.add(id, picked)
        let expected =
          switch kind {
          case .agent(.claude): start + words.joined(separator: " ") + " " + end
          case .agent(.codex): words.map { start + $0 + end }.joined(separator: " ") + " "
          default: start + words.joined(separator: " ") + end + " "
          }
        let got = TerminalFileInput.written.last
        if got?.session != id || got?.data != expected {
          wrong.append("\(kind.rawValue): \(got?.data.debugDescription ?? "nothing")")
        }
      }
      check(
        "the paperclip / drop puts escaped paths in for every agent: Claude one paste, Codex one paste each, others one",
        wrong.isEmpty, wrong.isEmpty ? "\(kinds.count) agents and a shell" : wrong.joined(separator: "; "))
      _ = makeCheckTerminal(shell, columns: 80, rows: 6, text: "$ ")
      TerminalFileInput.written = []
      TerminalFileInput.add(shell, picked)
      check(
        "a shell without bracketed paste gets one plain line",
        TerminalFileInput.written.last?.data == words.joined(separator: " ") + " ",
        TerminalFileInput.written.last?.data.debugDescription ?? "nothing")
      // A plain terminal running Codex started by hand (its hooks report it, session-io.ts `agentIn`): the paths go in
      // the way Codex reads them, one paste each; once it exits, the shell's one paste again.
      _ = makeCheckTerminal(shell, columns: 80, rows: 6, text: "\u{1b}[?2004h> ")
      UsageModel.shared.receive(shell, agent: .codex, .context(ContextUsage(percent: 10)))
      TerminalFileInput.written = []
      TerminalFileInput.add(shell, picked)
      let byHandCodex = TerminalFileInput.written.last?.data
      UsageModel.shared.receive(shell, agent: .codex, .agentExit)
      TerminalFileInput.add(shell, picked)
      let afterExit = TerminalFileInput.written.last?.data
      check(
        "a terminal's Codex started by hand gets Codex's paste per path; after it exits, the shell's one paste",
        byHandCodex == words.map { start + $0 + end }.joined(separator: " ") + " "
          && afterExit == start + words.joined(separator: " ") + end + " ",
        "while running \(byHandCodex.debugDescription), after exit \(afterExit.debugDescription)")
      TerminalFileInput.add(gui, picked)
      let attached = chats.session(gui).draft.attachments.map(\.path)
      check("a GUI session's composer takes them as attachments", attached == picked, "\(attached)")

      // MARK: Paste and drop

      let pasteboard = NSPasteboard(name: NSPasteboard.Name("wavi-attachments-check-\(UUID().uuidString)"))
      defer { pasteboard.releaseGlobally() }
      let data = picture()
      pasteboard.clearContents()
      pasteboard.writeObjects(picked.map { URL(fileURLWithPath: $0) as NSURL })
      let files = TerminalFileInput.pastedPaths(pasteboard)
      check("⌘V of Finder files pastes their paths", files == picked, "\(String(describing: files))")
      func pasted(_ type: NSPasteboard.PasteboardType, _ bytes: Data, text: String? = nil) -> [String]? {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(bytes, forType: type)
        if let text { item.setString(text, forType: .string) }
        pasteboard.writeObjects([item])
        let out = TerminalFileInput.pastedPaths(pasteboard)
        made += out ?? []
        return out
      }
      let folder = PastedImages.folder.path
      func savedAs(_ out: [String]?, _ ext: String) -> Bool {
        guard let path = out?.first, out?.count == 1 else { return false }
        let name = (path as NSString).lastPathComponent
        return (path as NSString).deletingLastPathComponent == folder && name.hasPrefix("paste-")
          && name.hasSuffix("." + ext) && manager.fileExists(atPath: path)
      }
      let png = pasted(.png, data.png)
      let tiff = pasted(.tiff, data.tiff)
      let jpeg = pasted(NSPasteboard.PasteboardType("public.jpeg"), data.jpeg)
      let withText = pasted(.png, data.png, text: "copied text")
      check(
        "a pasted picture is saved as paste-<ms>-<hex>.<ext> in the attachments folder (PNG, TIFF as PNG, JPEG)",
        savedAs(png, "png") && savedAs(tiff, "png") && savedAs(jpeg, "jpg"),
        "png \(String(describing: png)), tiff \(String(describing: tiff)), jpeg \(String(describing: jpeg))")
      check("a picture copied with its text pastes as text", withText == nil, "\(String(describing: withText))")
      TerminalFileInput.written = []
      TerminalFileInput.add(claude, png ?? [])
      check(
        "the saved picture's path goes into Claude's input line",
        TerminalFileInput.written.last?.data == start + (png?.first ?? "?") + " " + end,
        TerminalFileInput.written.last?.data.debugDescription ?? "nothing")
      let dragDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("TemporaryItems/NSIRD_waviAttachmentsCheck_\(UUID().uuidString.prefix(6))").path
      try? manager.createDirectory(atPath: dragDir, withIntermediateDirectories: true)
      try? data.png.write(to: URL(fileURLWithPath: dragDir + "/Screenshot.png"))
      defer { try? manager.removeItem(atPath: dragDir) }
      pasteboard.clearContents()
      pasteboard.writeObjects([
        URL(fileURLWithPath: base + "/My Folder") as NSURL, URL(fileURLWithPath: dragDir + "/Screenshot.png") as NSURL,
      ])
      let dropped = await TerminalFileInput.droppedPaths(pasteboard)
      if let copy = dropped.last { made.append((copy as NSString).deletingLastPathComponent) }
      check(
        "a dropped folder goes in as it is; a file of macOS's drag folder is copied to attachments/drop-…/ first",
        dropped.count == 2 && dropped[0] == base + "/My Folder" && dropped[1].hasPrefix(folder + "/drop-")
          && dropped[1].hasSuffix("/Screenshot.png") && manager.fileExists(atPath: dropped[1]),
        "\(dropped)")
      TerminalFileInput.written = []
      let took = TerminalFileInput.drop(pasteboard, into: claude)
      let atOnce = TerminalFileInput.written.count
      let landed = await wait(seconds: 5) { !TerminalFileInput.written.isEmpty }
      let droppedIn = TerminalFileInput.written.last?.data ?? ""
      if let copy = droppedIn.components(separatedBy: " ").first(where: { $0.contains("/drop-") }) {
        made.append((copy as NSString).deletingLastPathComponent)
      }
      check(
        "a drop returns at once and its paths go in once the copy, made off the main thread, is done",
        took && atOnce == 0 && landed && droppedIn.contains("/drop-") && droppedIn.contains("My\\ Folder"),
        "returned \(took), written at once \(atOnce), then \(droppedIn.debugDescription)")

      // MARK: Sweeping old attachments

      let old = Date().addingTimeInterval(-8 * 24 * 3600)
      let oldDrop = folder + "/drop-1-check" + UUID().uuidString.prefix(6)
      let newDrop = folder + "/drop-2-check" + UUID().uuidString.prefix(6)
      let oldPaste = folder + "/paste-1-check\(UUID().uuidString.prefix(6)).png"
      for dir in [oldDrop, newDrop] {
        try? manager.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.png.write(to: URL(fileURLWithPath: dir + "/Screenshot.png"))
      }
      try? data.png.write(to: URL(fileURLWithPath: oldPaste))
      for path in [oldDrop, oldPaste] { try? manager.setAttributes([.modificationDate: old], ofItemAtPath: path) }
      made.append(newDrop)
      PastedImages.sweep()
      check(
        "at launch dropped files' folders and pastes older than a week are removed; newer ones stay",
        !manager.fileExists(atPath: oldDrop) && !manager.fileExists(atPath: oldPaste)
          && manager.fileExists(atPath: newDrop + "/Screenshot.png"),
        "old drop \(manager.fileExists(atPath: oldDrop)), old paste \(manager.fileExists(atPath: oldPaste)), "
          + "new drop \(manager.fileExists(atPath: newDrop))")

      // MARK: 插入路径到终端

      let files0 = FilesStore.shared
      TerminalFileInput.written = []
      files0.run(.insert, repo, ("src/renderer", true), session: claude)
      files0.run(.insert, repo, ("docs/说明.md", false), session: codex)
      let inserted = TerminalFileInput.written.map(\.data)
      check(
        "插入路径到终端 types @path (a folder with its slash, CJK as it is) into the session",
        inserted == [start + "@src/renderer/ " + end, start + "@docs/说明.md " + end], "\(inserted)")
      _ = makeCheckTerminal(
        gemini, columns: 60, rows: 6, text: "Quick safety check\r\n❯ 1. Yes, I trust this folder\r\n  2. No, exit")
      TerminalFileInput.written = []
      files0.run(.insert, repo, ("src/renderer/tabs.ts", false), session: gemini)
      let notice = files0.files(repo).notice
      check(
        "over a confirmation nothing is typed and the 文件 view says why",
        TerminalFileInput.written.isEmpty && notice == "没有插入路径：终端里有确认框，请先在终端中处理",
        "notice \(notice ?? "none"), written \(TerminalFileInput.written.count)")
      files0.setNotice(repo, nil)
      // A plain terminal running Claude Code started by hand (its hooks report it, session-io.ts `agentIn`): the
      // agent's choice menu refuses the insert; once that agent exits, the same screen is a shell's text and it goes in.
      _ = makeCheckTerminal(
        shell, columns: 60, rows: 6, text: "Do you want to proceed?\r\n❯ 1. Yes\r\n  2. No\r\n Esc to cancel")
      UsageModel.shared.receive(shell, agent: .claude, .context(ContextUsage(percent: 10)))
      TerminalFileInput.written = []
      files0.run(.insert, repo, ("src/renderer/tabs.ts", false), session: shell)
      let byHand = files0.files(repo).notice
      let byHandWritten = TerminalFileInput.written.count
      files0.setNotice(repo, nil)
      UsageModel.shared.receive(shell, agent: .claude, .agentExit)
      files0.run(.insert, repo, ("src/renderer/tabs.ts", false), session: shell)
      check(
        "a terminal's agent started by hand counts: its choice menu refuses the insert, and after it exits the path goes in",
        byHand == "没有插入路径：终端里有选择框，请先在终端中处理" && byHandWritten == 0 && TerminalFileInput.written.count == 1
          && files0.files(repo).notice == nil,
        "while running: notice \(byHand ?? "none"), written \(byHandWritten); after exit: written "
          + "\(TerminalFileInput.written.count), notice \(files0.files(repo).notice ?? "none")")
      files0.setNotice(repo, nil)
      files0.run(.insert, repo, ("src/renderer/tabs.ts", false), session: gui)
      check(
        "a GUI session's composer gets the @path text", chats.session(gui).draft.text == "@src/renderer/tabs.ts ",
        chats.session(gui).draft.text.debugDescription)
      check(
        "⌘⇧I is 插入路径到终端", FileAction.forKey(KeyEquivalent("i"), characters: "i", [.command, .shift]) == .insert, "")

      // MARK: Links in terminal lines

      let sample = [
        "VITE v6.3.1  ready in 412 ms",
        "  ➜  Local:   http://localhost:5173/",
        "src/renderer/tabs.ts:19:5  'worktreeId' is defined but never used",
        "修改了src/renderer/tabs.ts中的函数，见 docs/说明.md：完成",
        "missing/file.ts and page.html",
        "链接：https://example.com/路径 结束",
      ]
      _ = makeCheckTerminal(claude, columns: 60, rows: 12, text: sample.joined(separator: "\r\n"))
      func linksAt(_ id: String, _ row: Int) async -> [String] {
        await terminalLinks(id, row: row)?.links.map { found in
          switch found.link.target {
          case .url(let url): "\(found.text) → url \(url)"
          case .file(let path, let line, let column):
            "\(found.text) → file \(path)\(line.map { ":\($0)" } ?? "")\(column.map { ":\($0)" } ?? "")"
          }
        } ?? ["no view"]
      }
      let row1 = await linksAt(claude, 1)
      check(
        "a plain-text URL is a link", row1 == ["http://localhost:5173/ → url http://localhost:5173/"], "\(row1)")
      let wrapped2 = await linksAt(claude, 2)
      let wrapped3 = await linksAt(claude, 3)
      let joined = await terminalLinks(claude, row: 3)?.text ?? ""
      check(
        "path:line:col is a link to the file at its line, on both rows of a wrapped line",
        wrapped2 == ["src/renderer/tabs.ts:19:5 → file src/renderer/tabs.ts:19:5"] && wrapped3 == wrapped2
          && joined.hasPrefix(sample[2]),
        "\(wrapped2) / \(wrapped3)")
      let cjk = await linksAt(claude, 4)
      check(
        "in a CJK line the path glued to prose and a CJK file name are links",
        cjk == ["src/renderer/tabs.ts → file src/renderer/tabs.ts", "docs/说明.md → file docs/说明.md"], "\(cjk)")
      let missing = await linksAt(claude, 5)
      check(
        "a path that is no file of the worktree is no link", missing == ["page.html → file page.html"], "\(missing)")
      let cjkUrl = await linksAt(claude, 6)
      check(
        "a URL ends where CJK text starts", cjkUrl == ["https://example.com/ → url https://example.com/"], "\(cjkUrl)")
      _ = makeCheckTerminal(
        claude, columns: 20, rows: 4,
        text: "start\r\nsee https://example.com/\(String(repeating: "a", count: 36))/b\r\nok\r\nok2")
      let above = await linksAt(claude, 0)
      check(
        "a wrapped URL that starts above the screen is read from its start in the scrollback",
        above == [
          "https://example.com/\(String(repeating: "a", count: 36))/b → url "
            + "https://example.com/\(String(repeating: "a", count: 36))/b"
        ],
        "\(above)")
      _ = makeCheckTerminal(claude, columns: 10, rows: 4, text: "123 docs/说明.md")
      let cjkWrap = await linksAt(claude, 0)
      let cjkText = await terminalLinks(claude, row: 1)?.text ?? ""
      _ = terminalHover(claude, row: 1, col: 0)
      _ = await wait(seconds: 5) { terminalHover(claude)?.link != nil }
      let cjkHover = terminalHover(claude)
      check(
        "a CJK character that did not fit at a row's end leaves no space in the line: the path is one link, "
          + "underlined on both rows",
        cjkWrap == ["docs/说明.md → file docs/说明.md"] && cjkText.hasPrefix("123 docs/说明.md")
          && cjkHover?.underline == [[0, 4, 6], [1, 0, 7]],
        "\(cjkWrap), text \(cjkText.debugDescription), hover \(String(describing: cjkHover))")

      // MARK: The pointer over links

      _ = makeCheckTerminal(claude, columns: 60, rows: 6, text: "see src/renderer/tabs.ts and docs/说明.md")
      let before = terminalHover(claude, row: 0, col: 10)
      let moved = terminalHover(claude, row: 0, col: 31)
      _ = await wait(seconds: 5) { terminalHover(claude)?.link != nil }
      let settled = terminalHover(claude)
      check(
        "when the worktree's files are checked, the link under the pointer where it is now is underlined, "
          + "not where it was",
        before?.link == nil && moved?.link == nil && settled?.link == "docs/说明.md"
          && settled?.underline == [[0, 29, 12]],
        "before \(String(describing: before)), moved \(String(describing: moved)), "
          + "settled \(String(describing: settled))")
      for col in 0..<40 { _ = terminalHover(claude, row: 0, col: col) }
      let still = terminalHover(claude, row: 0, col: 31)
      check(
        "moving over the same line reads it from the buffer once", still?.reads == 1 && still?.link == "docs/说明.md",
        "\(String(describing: still))")
      let streamed = terminalHover(claude, output: "\r\nWorking (3s)\r\nWorking (4s)")
      check(
        "output that leaves the hovered line as it is keeps its underline",
        streamed?.link == "docs/说明.md" && streamed?.underline == [[0, 29, 12]], "\(String(describing: streamed))")
      let rewritten = terminalHover(claude, output: "\u{1b}[1;1H\u{1b}[2Kplain text")
      check(
        "output that rewrites the hovered line takes its underline away",
        rewritten?.link == nil && rewritten?.underline.isEmpty == true, "\(String(describing: rewritten))")

      _ = makeCheckTerminal(
        claude, columns: 60, rows: 6, text: "\u{1b}[?1000h\u{1b}[?1006hsee src/renderer/tabs.ts and docs/说明.md")
      let plain = terminalHover(claude, row: 0, col: 31)
      _ = terminalHover(claude, row: 0, col: 31, command: true)
      _ = await wait(seconds: 5) { terminalHover(claude, command: true)?.link != nil }
      let held = terminalHover(claude, command: true)
      let released = terminalHover(claude)
      check(
        "with mouse reporting on (a TUI took the mouse) a link shows only while ⌘ is held, with the ⌘-click hint",
        plain?.link == nil && plain?.reads == 0 && held?.link == "docs/说明.md" && held?.hint == "⌘ 单击预览"
          && held?.underline == [[0, 29, 12]] && released?.link == nil && released?.underline.isEmpty == true,
        "plain \(String(describing: plain)), held \(String(describing: held)), released \(String(describing: released))"
      )

      let panel = PanelTerminalId.make(worktreeId, 1)
      _ = makeCheckTerminal(panel, columns: 80, rows: 4, text: "$ npx eslint\r\n" + sample[2])
      let panelLinks = await linksAt(panel, 1)
      check(
        "the right panel's shell finds links against its worktree",
        panelLinks == ["src/renderer/tabs.ts:19:5 → file src/renderer/tabs.ts:19:5"], "\(panelLinks)")

      // MARK: Where links open

      let tabsLink = TerminalLink.Target.file(path: "src/renderer/tabs.ts", line: 19, column: 5)
      let url = TerminalLink.Target.url("http://localhost:5173/")
      let html = TerminalLink.Target.file(path: "page.html", line: nil, column: nil)
      let destinations = [
        TerminalLinkActions.destination(url, terminal: claude, external: false),
        TerminalLinkActions.destination(url, terminal: claude, external: true),
        TerminalLinkActions.destination(tabsLink, terminal: claude, external: false),
        TerminalLinkActions.destination(tabsLink, terminal: claude, external: true),
        TerminalLinkActions.destination(html, terminal: panel, external: false),
      ]
      let fileUrl = BrowserRules.fileUrl(worktreeId: BrowserRules.worktreeKey(repo), relativePath: "page.html")
      check(
        "a click opens a URL in the built-in browser, a file in the preview at its line, an .html file in the browser; "
          + "⌘-click outside Wavi",
        destinations == [
          .browser("http://localhost:5173/"), .system("http://localhost:5173/"),
          .preview(path: "src/renderer/tabs.ts", line: 19), .system("src/renderer/tabs.ts"), .browser(fileUrl),
        ],
        "\(destinations)")
      InspectorPanels.shared.reset()
      TerminalLinkActions.open(tabsLink, terminal: claude, external: false)
      let previewed = files0.files(repo)
      let request = InspectorPanels.shared.request
      check(
        "clicking path:19 shows the session's 文件 view previewing the file at line 19",
        previewed.preview == "src/renderer/tabs.ts" && previewed.previewLine == 19 && request?.view == .files
          && request?.session == claude,
        "preview \(previewed.preview ?? "none"):\(previewed.previewLine.map(String.init) ?? "-"), "
          + "request \(String(describing: request))")
      TerminalLinkActions.open(tabsLink, terminal: panel, external: false)
      check(
        "from the right panel's shell the session on screen stays",
        InspectorPanels.shared.request?.session == nil && InspectorPanels.shared.request?.view == .files,
        "\(String(describing: InspectorPanels.shared.request))")
      TerminalLinkActions.open(url, terminal: claude, external: false)
      let page = BrowserPages.shared.currentUrl(repo)
      check(
        "clicking the URL loads it in the worktree's page and shows the session's 浏览器 view",
        page == "http://localhost:5173/" && BrowserPages.shared.showRequest?.session == claude,
        "page \(page), request \(String(describing: BrowserPages.shared.showRequest))")
      let fileMenu = TerminalLinkActions.menu(tabsLink, terminal: claude).items.map(\.title)
      let urlMenu = TerminalLinkActions.menu(url, terminal: claude).items.map(\.title)
      check(
        "a path's right-click menu (143D) and a URL's",
        fileMenu == ["预览", "用默认编辑器打开", "在 Finder 中显示", "", "复制路径"]
          && urlMenu == ["在内置浏览器打开", "用系统浏览器打开", "复制链接"],
        "\(fileMenu) / \(urlMenu)")
      let hints = [
        TerminalLinkActions.hint(url), TerminalLinkActions.hint(tabsLink), TerminalLinkActions.hint(html),
        TerminalLinkActions.hint(url, mouseReporting: true), TerminalLinkActions.hint(tabsLink, mouseReporting: true),
      ]
      check(
        "the hover hint is one line of what a click does (143C); with mouse reporting on it names the ⌘-click",
        hints == [
          "单击在内置浏览器打开 · ⌘ 单击用系统浏览器打开", "单击预览 · ⌘ 单击用默认编辑器打开", "单击在内置浏览器打开 · ⌘ 单击用默认编辑器打开",
          "⌘ 单击在内置浏览器打开", "⌘ 单击预览",
        ],
        "\(hints)")
      let clicks = [(false, false), (false, true), (true, false), (true, true)].map {
        TerminalLinkActions.click(mouseReporting: $0.0, command: $0.1)
      }
      check(
        "a click opens in the app, ⌘ outside it; with mouse reporting on a plain click is the program's and ⌘ opens in "
          + "the app",
        clicks == [false, true, nil, false], "\(clicks)")

      // MARK: The 文件 view's double-click

      files0.activate(repo, "page.html")
      let opened = BrowserPages.shared.currentUrl(repo)
      files0.activate(repo, "docs/说明.md")
      check(
        "double-clicking an .html file opens it in the built-in browser; another file in the preview",
        opened == fileUrl && files0.files(repo).preview == "docs/说明.md" && files0.files(repo).previewLine == nil,
        "browser \(opened), preview \(files0.files(repo).preview ?? "none")")

      // MARK: The right panel per session

      let panels = InspectorPanels.shared
      panels.reset()
      panels.set(claude, .git)
      panels.set(codex, .files)
      panels.set(gemini, .browser)
      panels.set(gemini, nil)
      let kept = [panels.view(claude), panels.view(codex), panels.view(gemini)]
      check(
        "each session keeps its own view (switching sessions brings it back); ⇧⌘B opens the last one shown",
        kept == [.git, .files, nil] && panels.last == .browser, "\(kept), last \(panels.last)")
      try? await Task.sleep(for: .milliseconds(600))
      let reread = WorkspaceStore(profile: AppProfile.dir)
      await reread.load()
      let saved = reread.file.restoredRightPanels
      check(
        "the views are saved in the workspace and read back",
        saved[claude] == .git && saved[codex] == .files && saved[gemini] == nil
          && reread.file.lastRightPanel == .browser,
        "\(saved.entries.map { "\($0.key)=\($0.value.rawValue)" }), last \(String(describing: reread.file.lastRightPanel))"
      )
      let early = InspectorPanels()
      let unread = WorkspaceStore(profile: AppProfile.dir)
      early.store = unread
      early.set(claude, .git)
      check(
        "a view chosen before the workspace is read (-WaviInspector) saves nothing over the saved choices",
        !unread.loaded && unread.file.lastRightPanel == nil && unread.file.rightPanelBySession.entries.isEmpty,
        "last \(String(describing: unread.file.lastRightPanel)), \(unread.file.rightPanelBySession.entries.count) saved"
      )
      panels.reset()

      if let shots {
        await shoot(shots, repo: repo, session: claude)
      }
      return results
    }

    // MARK: Shots

    private static func shoot(_ dir: String, repo: String, session: String) async {
      let sample = [
        "\u{1b}[1m>_ OpenAI Codex\u{1b}[0m (v0.166.0)", "",
        "\u{1b}[2mmodel:     gpt-5.5 high   /model to change\u{1b}[0m", "",
        "› 给侧栏的会话加标签页：同一个 worktree 里的会话放在一排标签里", "",
        "• Edited src/renderer/tabs.ts (+42 -6)", "",
        "\u{1b}[34m◦ Working (1m 12s • esc to interrupt)\u{1b}[0m",
      ]
      FilesStore.shared.showPreview(repo, "src/renderer/tabs.ts", line: 19)
      for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let insets = EdgeInsets(top: 12, leading: 20, bottom: 16, trailing: 20)
        let drop = ZStack {
          Color(nsColor: .sessionColumn)
          CheckTerminal(id: "shot-\(suffix)", text: sample.joined(separator: "\r\n")).padding(insets)
          TerminalDropOutline(textInsets: insets)
        }
        await snap(
          drop, NSSize(width: 1140, height: 820), appearance,
          (dir as NSString).appendingPathComponent("143A-\(suffix).png"))
        let preview = FilePreviewView(
          store: .shared, root: repo, path: "src/renderer/tabs.ts", letter: nil, revision: 0, source: false, line: 19,
          request: FilesStore.shared.files(repo).previewRequest, session: session
        )
        .padding(12)
        .background(.background)
        await snap(
          preview, NSSize(width: 320, height: 420), appearance,
          (dir as NSString).appendingPathComponent("143E-\(suffix).png"))
      }
    }

    private static func snap(
      _ view: some View, _ size: NSSize, _ appearance: NSAppearance.Name, _ path: String
    ) async {
      let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
      let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: appearance)
      window.contentView = host
      window.orderBack(nil)
      host.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(1200))
      host.layoutSubtreeIfNeeded()
      guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
      host.cacheDisplay(in: host.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
      window.close()
    }
  }

  /// A terminal with no process showing `text`, for the shots.
  private struct CheckTerminal: NSViewRepresentable {
    let id: String
    let text: String

    func makeNSView(context: Context) -> NSView { makeCheckTerminal(id, columns: 100, rows: 40, text: text) }
    func updateNSView(_ view: NSView, context: Context) {}
  }
#endif
