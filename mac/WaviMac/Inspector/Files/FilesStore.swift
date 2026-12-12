// State of the 文件 view (src/renderer/panels/files/store.ts), kept per worktree root so switching sessions swaps the
// tree at once and switching back finds it as it was. Listings load lazily; WorktreeWatches events refresh what is
// loaded. Reads run off the main actor through WaviCore's WorktreeFileService; the view gets value snapshots.
import AppKit
import Observation
import WaviCore
import WaviKit

/// One root's state (store.ts `RootFiles`).
struct RootFiles: Equatable {
  /// Listings by folder ("" = the root); a folder missing here is not loaded.
  var children: [String: [DirEntry]] = [:]
  /// Folder listings that failed (gone, permission), by folder.
  var errors: [String: String] = [:]
  var expanded: Set<String> = []
  /// Folders closed in the filtered / changed-only tree (everything starts open there).
  var collapsed: Set<String> = []
  var status: GitStatusSnapshot?
  /// Every non-ignored file, fetched the first time the filter is used.
  var allFiles: [String]?
  var filter = ""
  var changedOnly = false
  var selected: String?
  /// The file shown in the read-only preview, or nil for the tree.
  var preview: String?
  /// The line the preview scrolls to and marks (a `path:line` link in a terminal), or nil.
  var previewLine: Int?
  /// Bumped per showPreview, so opening the same line again scrolls to it again.
  var previewRequest = 0
  /// One line about the last action that did not happen (插入路径到终端 refused while a menu is open), or nil.
  var notice: String?
  /// Bumped when the previewed file may have changed on disk, so the preview reloads.
  var previewRevision = 0
  /// A Markdown preview shows its source instead of the rendered file (FilePreview.tsx's toggle); each preview opens
  /// rendered.
  var previewSource = false
}

extension RootFiles {
  /// The tree shows the filter's matches or the changed files: folders there start open and close by `collapsed`.
  var filtered: Bool { changedOnly || !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// A preview as read: the content and the changed line ranges.
struct LoadedPreview: Equatable, Sendable {
  var path: String
  var preview: FilePreview
  var marks: [LineMarkRange]
}

/// Where the files come from: the worktree on disk, or the preview's drawn data (`-WaviPreview`, no file read).
enum FileSource: Sendable {
  case disk(WorktreeFileService)
  case preview

  func listDir(_ root: String, _ dir: String) async throws -> [DirEntry] {
    switch self {
    case .disk(let service): try await Task.detached { try service.listDir(root, dir: dir) }.value
    case .preview: FilesPreviewData.children[dir] ?? []
    }
  }

  func gitStatus(_ root: String) async -> GitStatusSnapshot? {
    switch self {
    case .disk(let service): await Task.detached { try? await service.gitStatus(root) }.value ?? nil
    case .preview: FilesPreviewData.status
    }
  }

  /// Every file of the worktree for the filter (store.ts `loadAllFiles`; a failed read lists nothing).
  func listFiles(_ root: String) async -> [String] {
    switch self {
    case .disk(let service):
      await Task.detached { try? await service.listFiles(root, protectedFolders: ProtectedFolders.list) }.value ?? []
    case .preview: FilesPreviewData.allFiles
    }
  }

  /// The file and, when it wants them (git letter M or A), its changed lines (FilePreview.tsx's effect).
  func read(_ root: String, _ path: String, marks wantsMarks: Bool) async throws -> LoadedPreview {
    switch self {
    case .disk(let service):
      return try await Task.detached {
        let preview = try service.readPreview(root, path: path)
        let marks = wantsMarks ? try await service.lineMarks(root, path: path) : []
        return LoadedPreview(path: path, preview: preview, marks: marks)
      }.value
    case .preview:
      return LoadedPreview(path: path, preview: FilesPreviewData.preview(path), marks: FilesPreviewData.marks(path))
    }
  }
}

@MainActor
@Observable
final class FilesStore {
  /// The workspace's files, kept for the app's life as the Electron store is.
  static let shared = FilesStore(
    source: .disk(
      WorktreeFileService(runner: GitRunner(lang: AppLang.lang))))
  /// The preview's drawn files.
  static let preview = FilesStore(source: .preview)

  private(set) var roots: [String: RootFiles] = [:]
  @ObservationIgnored let source: FileSource
  /// One status run at a time per root; a request while one runs schedules exactly one more after it.
  /// Leaving the preview hands the keyboard back to the tree, once it is shown again.
  @ObservationIgnored var returning = false
  @ObservationIgnored private var statusRuns: [String: (running: Bool, again: Bool)] = [:]
  @ObservationIgnored private var noticeTimers: [String: Task<Void, Never>] = [:]

  init(source: FileSource) {
    self.source = source
  }

  func files(_ root: String) -> RootFiles { roots[root] ?? RootFiles() }

  private func patch(_ root: String, _ change: (inout RootFiles) -> Void) {
    var current = roots[root] ?? RootFiles()
    change(&current)
    if roots[root] != current { roots[root] = current }
  }

  /// Loads (or reloads) one folder's listing.
  func loadDir(_ root: String, _ dir: String) async {
    do {
      let entries = try await source.listDir(root, dir)
      patch(root) {
        $0.children[dir] = entries
        $0.errors[dir] = nil
      }
    } catch {
      patch(root) {
        // A folder that vanished: forget it and everything loaded below it.
        if !dir.isEmpty {
          $0.children = $0.children.filter { $0.key != dir && !$0.key.hasPrefix(dir + "/") }
        }
        $0.errors[dir] = String(describing: error)
      }
    }
  }

  func refreshStatus(_ root: String) async {
    var run = statusRuns[root] ?? (false, false)
    if run.running {
      statusRuns[root]?.again = true
      return
    }
    run.running = true
    statusRuns[root] = run
    defer { statusRuns[root]?.running = false }
    repeat {
      statusRuns[root]?.again = false
      let status = await source.gitStatus(root)
      patch(root) { $0.status = status }
    } while statusRuns[root]?.again == true
  }

  /// The view (re)opens on a root: its top level and every listing already loaded, since nothing watched them while
  /// it was closed.
  func open(_ root: String) {
    let loaded = Array(files(root).children.keys)
    for dir in loaded.contains("") ? loaded : [""] + loaded { Task { await loadDir(root, dir) } }
    Task { await refreshStatus(root) }
  }

  func toggle(_ root: String, _ path: String) {
    let current = files(root)
    if current.filtered {
      patch(root) { if $0.collapsed.remove(path) == nil { $0.collapsed.insert(path) } }
      return
    }
    setExpanded(root, path, !current.expanded.contains(path))
  }

  func setExpanded(_ root: String, _ path: String, _ open: Bool) {
    let current = files(root)
    if current.expanded.contains(path) == open { return }
    patch(root) {
      if open { $0.expanded.insert(path) } else { $0.expanded.remove(path) }
    }
    if open && current.children[path] == nil { Task { await loadDir(root, path) } }
  }

  func loadAllFiles(_ root: String) async {
    let all = await source.listFiles(root)
    patch(root) { $0.allFiles = all }
  }

  func setFilter(_ root: String, _ filter: String) {
    patch(root) {
      $0.filter = filter
      $0.collapsed = []
    }
    if !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files(root).allFiles == nil {
      Task { await loadAllFiles(root) }
    }
  }

  func setChangedOnly(_ root: String, _ changedOnly: Bool) {
    patch(root) {
      $0.changedOnly = changedOnly
      $0.collapsed = []
    }
    if changedOnly { Task { await refreshStatus(root) } }
  }

  func select(_ root: String, _ path: String?) { patch(root) { $0.selected = path } }

  /// Shows `path` in the preview (at `line`, a Markdown file then as its source), or the tree again with nil.
  func showPreview(_ root: String, _ path: String?, line: Int? = nil) {
    patch(root) {
      $0.preview = path
      $0.previewLine = path == nil ? nil : line
      $0.previewRequest += 1
      $0.previewSource = path != nil && line != nil
      if let path { $0.selected = path }
    }
  }

  /// The notice under the view's header for six seconds (store.ts `setNotice`, NOTICE_MS); nil clears it.
  func setNotice(_ root: String, _ text: String?) {
    noticeTimers[root]?.cancel()
    noticeTimers[root] = nil
    patch(root) { $0.notice = text }
    guard text != nil else { return }
    noticeTimers[root] = Task { [weak self] in
      try? await Task.sleep(for: .seconds(6))
      guard !Task.isCancelled else { return }
      self?.setNotice(root, nil)
    }
  }

  func setPreviewSource(_ root: String, _ source: Bool) { patch(root) { $0.previewSource = source } }

  /// `path` as a file of the worktree (MarkdownView.tsx's `resolveLinks` before following a link), or nil.
  func existing(_ root: String, _ path: String) async -> String? {
    switch source {
    case .disk(let service):
      await Task.detached { () -> String? in
        let found = try? service.resolveFileLinks(root, paths: [path], protectedFolders: ProtectedFolders.list)
        return found?.first ?? nil
      }.value
    case .preview:
      FilesPreviewData.allFiles.contains(path) ? path : nil
    }
  }

  /// Opens every folder above `path`, so it shows in the tree.
  func reveal(_ root: String, _ path: String) {
    var dir = ""
    for part in path.split(separator: "/", omittingEmptySubsequences: false).dropLast() {
      dir = FileTreeModel.join(dir, String(part))
      setExpanded(root, dir, true)
    }
  }

  /// A WorktreeWatches event (store.ts `listenForChanges`): reload the changed folders that are loaded, reload the
  /// preview when its folder or git changed, and read the status again unless only ignored folders changed.
  func apply(_ root: String, _ change: WorktreeChange) {
    guard let current = roots[root] else { return }
    for dir in change.dirs where current.children[dir] != nil { Task { await loadDir(root, dir) } }
    if let preview = current.preview, change.git || change.dirs.contains(FileTreeModel.parent(preview)) {
      patch(root) { $0.previewRevision += 1 }
    }
    if !change.code && !change.git { return }
    if change.code && current.allFiles != nil { Task { await loadAllFiles(root) } }
    Task { await refreshStatus(root) }
  }

  // MARK: Actions (actions.ts)

  /// A double-click on a file (FileTree.tsx): an `.html` / `.htm` file of the worktree opens in its built-in browser
  /// page; any other file (or one the browser refuses) in the preview. The right-click menu's 预览 still shows the
  /// source.
  func activate(_ root: String, _ path: String) {
    if case .disk = source, BrowserRules.isHtmlFile(path),
      let url = BrowserPages.shared.htmlFileUrl(path, worktree: root)
    {
      BrowserPages.shared.open(url, worktree: root)
      return
    }
    showPreview(root, path)
  }

  /// The entry's absolute path, checked to stay inside the worktree.
  private func resolved(_ root: String, _ path: String) -> String? {
    guard case .disk = source, let real = try? WorktreeFileService.resolveRoot(root) else { return nil }
    return try? WorktreeFileService.resolveInside(real, path).abs
  }

  /// What dragging a row carries (FileTree.tsx `onDragStart`): the entry's file URL, so a terminal or another app gets
  /// its absolute path; nothing in the preview's drawn data.
  func dragItem(_ root: String, _ path: String) -> NSItemProvider {
    select(root, path)
    guard let abs = resolved(root, path) else { return NSItemProvider() }
    return NSItemProvider(object: URL(fileURLWithPath: abs) as NSURL)
  }

  /// An entry's action (actions.ts `runFileAction`); 插入路径到终端 goes into `session`, the session shown.
  func run(_ action: FileAction, _ root: String, _ row: (path: String, dir: Bool), session: String? = nil) {
    switch action {
    case .preview:
      if !row.dir { showPreview(root, row.path) }
    case .open:
      if let abs = resolved(root, row.path) { NSWorkspace.shared.open(URL(fileURLWithPath: abs)) }
    case .reveal:
      if let abs = resolved(root, row.path) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: abs)])
      }
    case .insert:
      setNotice(root, nil)
      guard let session else { return }
      if let reason = TerminalFileInput.insertPath(row.path, dir: row.dir, session: session) {
        setNotice(root, String(ui: "没有插入路径：\(reason)"))
      }
    case .copy:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(row.path, forType: .string)
    }
  }
}
