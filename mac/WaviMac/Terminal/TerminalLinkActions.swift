// Links clicked in a terminal (PRD F17; src/renderer/state/link-actions.ts, terminal/links.ts): a plain-text URL opens
// in the built-in browser (the page of the terminal's worktree), a path of a file in the worktree in the 文件 view's
// preview at its line (an `.html` file in the built-in browser); ⌘-click opens them in the system browser or the
// default editor. A right-click opens the link's menu (Figma 143D). The session terminal shows its session first; a
// shell of the right panel already follows the shown session's worktree. A session shown in a secondary window has no
// right panel: there both open outside Wavi, as ⌘-click does. Which runs of text are links is WaviKit's TerminalLinks;
// the engine (TerminalSurface) finds them under the pointer and calls here.
import AppKit
import WaviCore
import WaviKit

/// A link found in a terminal line, where it is (UTF-16 offsets into the line) and what it opens.
struct TerminalLink: Equatable {
  enum Target: Equatable {
    /// The URL as printed (checked again by `openableUrl` when it is opened).
    case url(String)
    /// A file of the terminal's worktree, relative to it, and the line and column printed after it.
    case file(path: String, line: Int?, column: Int?)
  }

  var start: Int
  var end: Int
  var target: Target
}

/// Where a link goes when it is opened (the check reads it).
enum TerminalLinkOpen: Equatable {
  /// The built-in browser, at this address, on the worktree's page.
  case browser(String)
  /// The 文件 view's preview of this file, at this line.
  case preview(path: String, line: Int?)
  /// The system browser or the default editor.
  case system(String)
  case nothing
}

@MainActor
enum TerminalLinkActions {
  /// The folder of the terminal's worktree: a session's, or the one a right-panel shell names in its id.
  static func worktree(of terminal: String) -> String? {
    guard let store = TerminalFileInput.store else { return nil }
    if let ref = PanelTerminalId.parse(terminal) {
      return store.file.worktrees.first { $0.id == ref.worktreeId && $0.archived == nil }?.path
    }
    return store.worktree(of: terminal)?.path
  }

  /// The URLs and the path candidates of one line; the candidates still need `resolve`.
  static func find(_ line: String) -> (urls: [TerminalLink], candidates: [TerminalLinks.PathCandidate]) {
    let urls = TerminalLinks.urls(in: line).map { TerminalLink(start: $0.start, end: $0.end, target: .url($0.text)) }
    let candidates = TerminalLinks.pathCandidates(in: line).filter { candidate in
      // A URL's text is the URL's link.
      !urls.contains { candidate.start < $0.end && $0.start < candidate.end }
    }
    return (urls, candidates)
  }

  /// The candidates that are files of the terminal's worktree, as links (`resolvedCandidates`); off the main actor.
  static func resolve(_ candidates: [TerminalLinks.PathCandidate], terminal: String) async -> [TerminalLink] {
    guard !candidates.isEmpty, let root = worktree(of: terminal) else { return [] }
    let paths = candidates.map(\.path)
    let service = WorktreeFileService(runner: GitRunner(lang: AppLang.lang))
    let resolved = await Task.detached {
      return
        (try? service.resolveFileLinks(root, paths: paths, protectedFolders: ProtectedFolders.list))
        ?? paths.map { _ in nil }
    }.value
    return TerminalLinks.resolved(candidates, resolved).map {
      TerminalLink(
        start: $0.candidate.start, end: $0.candidate.end,
        target: .file(path: $0.path, line: $0.candidate.line, column: $0.candidate.column))
    }
  }

  /// The hover hint: what a click does, one line (Figma 143C; the TS's `linkHint` puts the address above it). With
  /// mouse reporting on (a TUI that takes the mouse) only a ⌘-click opens a link, in the app.
  static func hint(_ target: TerminalLink.Target, mouseReporting: Bool = false) -> String {
    let browser: Bool
    switch target {
    case .url: browser = true
    case .file(let path, _, _): browser = BrowserRules.isHtmlFile(path)
    }
    if mouseReporting { return browser ? String(ui: "⌘ 单击在内置浏览器打开") : String(ui: "⌘ 单击预览") }
    switch target {
    case .url: return String(ui: "单击在内置浏览器打开 · ⌘ 单击用系统浏览器打开")
    case .file:
      return browser ? String(ui: "单击在内置浏览器打开 · ⌘ 单击用默认编辑器打开") : String(ui: "单击预览 · ⌘ 单击用默认编辑器打开")
    }
  }

  /// What a click on a link does: nil, nothing (the click is the program's); otherwise whether it opens outside Wavi.
  /// Plain in the app and ⌘ outside it; with mouse reporting on, plain clicks are the program's and ⌘ opens in the app
  /// (as iTerm2 and Ghostty; the TS opens on a plain click there too).
  static func click(mouseReporting: Bool, command: Bool) -> Bool? {
    mouseReporting ? (command ? false : nil) : command
  }

  /// Whether the terminal is a session shown in a secondary window (`inSecondaryWindow`).
  private static func inSecondaryWindow(_ terminal: String) -> Bool {
    guard let windows = TerminalFileInput.windows, !PanelTerminalId.isPanel(terminal) else { return false }
    return windows.keys.contains { key in
      key != AppWindows.main && windows.layout(key).map { $0.shown($0.active()).contains(terminal) } == true
    }
  }

  /// Where opening `target` goes (`openLink` / `openFile`), without opening it.
  static func destination(_ target: TerminalLink.Target, terminal: String, external: Bool) -> TerminalLinkOpen {
    let root = worktree(of: terminal)
    let outside = external || root == nil || inSecondaryWindow(terminal)
    switch target {
    case .url(let text):
      guard let url = TerminalLinks.openableUrl(text) else { return .nothing }
      return outside ? .system(url) : .browser(url)
    case .file(let path, let line, _):
      guard let root else { return .nothing }
      if outside { return .system(path) }
      if BrowserRules.isHtmlFile(path), let url = BrowserPages.shared.htmlFileUrl(path, worktree: root) {
        return .browser(url)
      }
      return .preview(path: path, line: line)
    }
  }

  /// Opens a link (a click: plain in the app, ⌘ outside it).
  static func open(_ target: TerminalLink.Target, terminal: String, external: Bool) {
    run(destination(target, terminal: terminal, external: external), terminal: terminal)
  }

  private static func run(_ destination: TerminalLinkOpen, terminal: String) {
    let session = PanelTerminalId.isPanel(terminal) ? nil : terminal
    let root = worktree(of: terminal)
    switch destination {
    case .browser(let url):
      guard let root else { return }
      BrowserPages.shared.open(url, worktree: root, session: session)
    case .preview(let path, let line):
      guard let root else { return }
      FilesStore.shared.showPreview(root, path, line: line)
      InspectorPanels.shared.show(.files, session: session)
    case .system(let target):
      if let root, !target.contains("://") {
        FilesStore.shared.run(.open, root, (target, false))
      } else if let url = URL(string: target) {
        NSWorkspace.shared.open(url)
      }
    case .nothing:
      break
    }
  }

  /// The right-click menu of a link (Figma 143D; `openFileLinkMenu`, `openLinkMenu`).
  static func menu(_ target: TerminalLink.Target, terminal: String) -> NSMenu {
    let menu = NSMenu()
    func item(_ title: String, _ action: @escaping () -> Void) {
      menu.addItem(ActionItem(title, key: "", run: action))
    }
    switch target {
    case .url(let text):
      guard let url = TerminalLinks.openableUrl(text) else { return menu }
      item(String(ui: "在内置浏览器打开")) { open(target, terminal: terminal, external: false) }
      item(String(ui: "用系统浏览器打开")) { open(target, terminal: terminal, external: true) }
      item(String(ui: "复制链接")) { copy(url) }
    case .file(let path, let line, _):
      guard let root = worktree(of: terminal) else { return menu }
      item(String(ui: "预览")) {
        if inSecondaryWindow(terminal) {
          FilesStore.shared.run(.open, root, (path, false))
        } else {
          run(.preview(path: path, line: line), terminal: terminal)
        }
      }
      item(String(ui: "用默认编辑器打开")) { FilesStore.shared.run(.open, root, (path, false)) }
      item(String(ui: "在 Finder 中显示")) { FilesStore.shared.run(.reveal, root, (path, false)) }
      menu.addItem(.separator())
      item(String(ui: "复制路径")) { FilesStore.shared.run(.copy, root, (path, false)) }
    }
    return menu
  }

  private static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
