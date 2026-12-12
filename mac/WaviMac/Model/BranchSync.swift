// Keeps each worktree record's branch in step with git (renderer/state/branch-sync.ts, PRD §3.3): the sidebar's PR
// line, the overview's cards and the PR poll read it. One `git worktree list` per project without per-worktree
// details, on start, when a project or worktree record is added, when the app comes to the front and when git's
// worktree or branch files change (WorktreeListWatcher). A detached checkout keeps its record's last branch.
import AppKit
import WaviCore
import WaviKit

@MainActor
final class BranchSync {
  private let store: WorkspaceStore
  private let service = GitWorktreeService(runner: WorktreeGit.runner)
  private var watchers: [String: WorktreeListWatcher] = [:]
  /// Each followed root's worktree paths when it was last listed for them.
  private var listed: [String: String] = [:]
  private var running: Set<String> = []
  private var again: Set<String> = []
  private var following = false

  init(store: WorkspaceStore) {
    self.store = store
  }

  /// For as long as the app runs.
  func follow() {
    guard !following, !store.isPreview else { return }
    following = true
    observe()
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshAll() }
    }
  }

  private func observe() {
    withObservationTracking {
      _ = store.loaded
      _ = store.shell
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    sync()
  }

  /// Follows the projects whose records changed: watches a new root and lists it.
  private func sync() {
    guard store.loaded else { return }
    let file = store.file
    let roots = Set(file.projects.map(\.rootPath))
    for root in listed.keys where !roots.contains(root) {
      watchers.removeValue(forKey: root)?.stop()
      listed[root] = nil
    }
    for project in file.projects {
      let paths = file.worktrees.filter { $0.projectId == project.id }.map(\.path).joined(separator: "\n")
      guard listed[project.rootPath] != paths else { continue }
      let first = listed[project.rootPath] == nil
      listed[project.rootPath] = paths
      if first { watch(project.rootPath) }
      refresh(project.rootPath)
    }
  }

  private func watch(_ root: String) {
    let changed: @Sendable (String) -> Void = { [weak self] _ in
      Task { @MainActor in self?.refresh(root) }
    }
    Task { [weak self] in
      let watcher = try? await WorktreeListWatcher(root: root, runner: WorktreeGit.runner, onChange: changed)
      guard let self, self.listed[root] != nil else {
        watcher?.stop()
        return
      }
      // A root removed and added again while this was starting has an older watcher: stop it.
      self.watchers[root]?.stop()
      self.watchers[root] = watcher
    }
  }

  private func refreshAll() {
    for root in listed.keys { refresh(root) }
  }

  /// One listing at a time per root; a request meanwhile lists once more after it.
  private func refresh(_ root: String) {
    guard !running.contains(root) else {
      again.insert(root)
      return
    }
    guard let project = store.file.projects.first(where: { $0.rootPath == root }) else { return }
    running.insert(root)
    let known = store.file.worktrees.filter { $0.projectId == project.id }.map(\.path)
    let service = service
    Task { [weak self] in
      let listing = try? await service.listWorktrees(root, knownPaths: known, only: [])
      guard let self else { return }
      self.running.remove(root)
      if let listing { self.apply(root, listing) }
      if self.again.remove(root) != nil { self.refresh(root) }
    }
  }

  /// The branch each record git lists is on now, or is rebasing (worktree/model.ts `branchesOf`).
  private func apply(_ root: String, _ listing: GitWorktreeListing) {
    guard let project = store.file.projects.first(where: { $0.rootPath == root }) else { return }
    var branches: [String: String] = [:]
    for record in store.file.worktrees where record.projectId == project.id {
      let real = listing.realPaths[record.path] ?? record.path
      guard let info = listing.worktrees.first(where: { $0.realPath == real || $0.path == record.path }),
        let branch = info.branch ?? info.rebasing
      else { continue }
      branches[record.id] = branch
    }
    store.syncWorktreeBranches(branches)
  }
}
