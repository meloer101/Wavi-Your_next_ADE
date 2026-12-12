// The Worktree view's state for one project (src/renderer/panels/worktree/store.ts and WorktreeView.tsx's effects):
// the last git listing, the row the user picked, the selected worktree's changed files and the open merge sheet. Git
// runs off the main actor (Task.detached); the view gets values. It refreshes as the Electron view does: when git's
// worktree / branch files change (WorktreeListWatcher, debounced 500 ms, git-worktrees.ts WATCH_DEBOUNCE_MS), when the
// app becomes active, every 20 s while the window is visible (WorktreeView.tsx POLL_MS), and 400 ms after sessions
// change (SESSION_REFRESH_DELAY_MS), only the worktrees concerned. The changed files reload on the shared file watch's
// events (250 ms, worktree-files.ts WATCH_DEBOUNCE_MS) at most once a second, trailing (git/store.ts
// CHANGES_THROTTLE_MS).
import AppKit
import Observation
import WaviCore
import WaviKit

@MainActor
@Observable
final class WorktreePanelModel {
  /// The selected worktree's uncommitted files (GitGraphService.changes), as read last.
  struct Changes: Equatable {
    var path: String
    var files: [GitFileChange]
    /// Untracked files past what git lists.
    var omitted: Int
    var failed: Bool
  }

  /// WorktreeView.tsx POLL_MS: catches what no event reports, only while the window is visible.
  static let pollSeconds = 20.0
  /// WorktreeView.tsx SESSION_REFRESH_DELAY_MS: session changes come in bursts; list once they settle.
  static let sessionRefreshMs = 400
  /// git/store.ts CHANGES_THROTTLE_MS: the change list reloads at most this often while files keep changing.
  static let changesThrottleMs = 1000

  let root: String
  /// The listing has come back at least once.
  private(set) var loaded = false
  /// nil once loaded: the project is no git repository (or reading it failed, `failed`).
  private(set) var listing: GitWorktreeListing?
  private(set) var failed = false
  /// Resolved path of the row the user clicked (nil: follow the shown session; `WorktreeRows.collapsed`: none open).
  var picked: String?
  private(set) var changes: Changes?
  /// The merge sheet, while it is open.
  var merge: MergeSheetModel?
  /// The one-line notice over the rows: refusals and results (store.ts `notice`).
  var notice: String?
  /// A delete or cleanup is running.
  var busy = false
  /// Rows picked with ⇧ / ⌘ click (resolved paths, in drawn order) for deleting several at once (PRD v1.216).
  var selection: [String] = []
  /// Where a ⇧ click starts: the row last clicked in this view.
  @ObservationIgnored var anchor: String?
  /// The confirmation waiting for an answer.
  var confirmation: WorktreeConfirm?
  @ObservationIgnored var pendingAnswer: CheckedContinuation<Bool, Never>?
  /// The selected worktree's whole change list as read last (the git button's input).
  private(set) var gitChanges: (path: String, changes: GitChanges)?
  /// The selected worktree's ship preflight as read last.
  var preflight: (path: String, value: ShipPreflight)?
  @ObservationIgnored var preflightKey = ""
  /// A push / PR step is running.
  var stepRunning = false

  /// The project's workspace worktree paths (the listing resolves them).
  @ObservationIgnored var knownPaths: [String] = []
  /// The rows as last drawn; a session change names worktree ids, which they map to rows.
  @ObservationIgnored var drawn = WorktreeGroups()
  /// The session the window shows (its title names a merge of its worktree).
  @ObservationIgnored var shownSession: String?
  /// What the view's actions reach: the app's services and the window (set by the view).
  @ObservationIgnored var host: WorktreeHost?

  private struct Pending {
    var only: Set<String>?
  }

  @ObservationIgnored private var listingRunning = false
  @ObservationIgnored private var next: Pending?
  @ObservationIgnored private var listWatcher: WorktreeListWatcher?
  @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var sessionKeys: [String: String]?
  @ObservationIgnored private var sessionTimer: Task<Void, Never>?
  @ObservationIgnored private var watches: WorktreeWatches?
  @ObservationIgnored private var changeToken: WorktreeWatches.Token?
  @ObservationIgnored private(set) var changesPath: String?
  @ObservationIgnored private var changesBase: String?
  @ObservationIgnored private var changesTimer: Task<Void, Never>?
  @ObservationIgnored private var changesRunning = false
  @ObservationIgnored private var changesAgain = false
  @ObservationIgnored private var forcePreflight = false

  init(root: String) {
    self.root = root
  }

  // MARK: - lifetime

  /// Watches and polls until the calling task is cancelled (the view's `.task`), then stops everything.
  func run(_ watches: WorktreeWatches) async {
    self.watches = watches
    refresh()
    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    let root = root
    listWatcher = try? await WorktreeListWatcher(root: root, runner: WorktreeGit.runner) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    while !Task.isCancelled {
      try? await Task.sleep(for: .seconds(Self.pollSeconds))
      if Task.isCancelled { break }
      if Self.windowVisible { refresh() }
    }
    stop()
  }

  private func stop() {
    listWatcher?.stop()
    listWatcher = nil
    if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    activeObserver = nil
    sessionTimer?.cancel()
    changesTimer?.cancel()
    changeToken?.stop()
    changeToken = nil
  }

  private static var windowVisible: Bool {
    NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
  }

  // MARK: - the listing

  /// Lists the project's worktrees again: one listing at a time, with at most one more queued (requests that arrive
  /// meanwhile are folded into it). `only` (resolved paths) limits the details to those worktrees.
  func refresh(only: [String]? = nil) {
    let wanted = only.map(Set.init)
    if let pending = next {
      next = Pending(only: pending.only.flatMap { old in wanted.map { old.union($0) } })
    } else {
      next = Pending(only: wanted)
    }
    guard !listingRunning else { return }
    listingRunning = true
    Task {
      while let pending = next {
        next = nil
        await listOnce(pending.only)
      }
      listingRunning = false
    }
  }

  private func listOnce(_ only: Set<String>?) async {
    let (root, known) = (root, knownPaths)
    let result = await Task.detached { () -> Result<GitWorktreeListing?, Error> in
      do {
        let service = GitWorktreeService(runner: WorktreeGit.runner)
        return .success(try await service.listWorktrees(root, knownPaths: known, only: only.map(Array.init)))
      } catch {
        return .failure(error)
      }
    }.value
    switch result {
    case .success(let next):
      listing = next.map { WorktreeRows.merge(listing, $0) }
      failed = false
    case .failure:
      failed = true
    }
    loaded = true
  }

  /// Sessions opened, closed or changed state (an agent finishing a turn commits): those worktrees are listed again
  /// once the changes settle. `keys`: per workspace worktree id, its sessions and their states.
  func sessionsChanged(_ keys: [String: String]) {
    let before = sessionKeys
    sessionKeys = keys
    guard let before, loaded else { return }
    let ids = Set(before.keys).union(keys.keys).filter { before[$0] != keys[$0] }
    if ids.isEmpty { return }
    sessionTimer?.cancel()
    sessionTimer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Self.sessionRefreshMs))
      guard !Task.isCancelled, let self else { return }
      let rows = self.drawn.all
      let paths = ids.map { id in rows.first { $0.worktreeIds.contains(id) }?.key }
      // A worktree the listing does not know yet (a session in a new folder): list everything.
      if paths.allSatisfy({ $0 != nil }) { self.refresh(only: paths.compactMap(\.self)) } else { self.refresh() }
    }
  }

  // MARK: - the selected worktree's changed files

  /// Shows the changed files of `path` (nil: none) and follows its file watch.
  func followChanges(of path: String?, base: String?) {
    guard path != changesPath || base != changesBase else { return }
    changeToken?.stop()
    changeToken = nil
    changesTimer?.cancel()
    changesTimer = nil
    changesPath = path
    changesBase = base
    if changes?.path != path { changes = nil }
    guard let path else { return }
    changeToken = watches?.subscribe(path) { [weak self] _ in self?.scheduleChanges() }
    loadChanges()
  }

  /// A reload within `changesThrottleMs` (watch events come every 250 ms while an agent writes).
  private func scheduleChanges() {
    guard changesTimer == nil else { return }
    changesTimer = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Self.changesThrottleMs))
      guard !Task.isCancelled, let self else { return }
      self.changesTimer = nil
      self.loadChanges()
    }
  }

  /// Reads the selected worktree's change list and preflight again now (after a git step).
  func reloadGit() {
    forcePreflight = true
    loadChanges()
  }

  /// One run at a time; a request while one runs schedules one more.
  private func loadChanges() {
    if changesRunning {
      changesAgain = true
      return
    }
    changesRunning = true
    Task {
      repeat {
        changesAgain = false
        guard let path = changesPath else { break }
        let base = changesBase
        let read = await Task.detached { () -> GitChanges?? in
          try? await GitGraphService(runner: WorktreeGit.runner).changes(path, base: base)
        }.value
        // The selection moved on meanwhile: its own load is queued (changesAgain).
        guard changesPath == path, changesBase == base else { continue }
        if let read, let read {
          changes = Changes(path: path, files: read.uncommitted, omitted: read.untrackedOmitted, failed: false)
          gitChanges = (path, read)
          loadPreflight(path, changes: read, force: forcePreflight)
          forcePreflight = false
        } else {
          changes = Changes(path: path, files: [], omitted: 0, failed: true)
        }
      } while changesAgain
      changesRunning = false
    }
  }

  // MARK: - actions

  /// 合并到 <base>…: opens the sheet; nothing is merged until its 合并 is pressed. The squash commit is titled after
  /// the worktree's agent session: the shown one when it is there, else its first (merge/model.ts `agentSessionFor`).
  func openMerge(_ row: WorktreeRow) {
    guard merge == nil, let ship = host?.services.ship else { return }
    let sheet = MergeSheetModel(root: root, worktreePath: row.info.path, title: agentTitle(row), ship: ship)
    merge = sheet
    sheet.check()
  }

  /// The worktree's agent session's title: the shown one when it is there, else its first (merge/model.ts
  /// `agentSessionFor`); nil without one.
  func agentTitle(_ row: WorktreeRow) -> String? {
    let agents = row.sessions.filter { $0.kind != .shell }
    return (agents.first { $0.id == shownSession } ?? agents.first)?.title ?? row.sessions.first?.title
  }

  /// 让 agent rebase's target (merge/model.ts `agentSessionFor`): the worktree's shown agent session, else its first.
  func rebaseTarget(_ row: WorktreeRow) -> WorktreeSession? {
    let agents = row.sessions.filter { $0.kind != .shell }
    return agents.first { $0.id == shownSession } ?? agents.first
  }

  /// conflict-radar/model.ts `rebasePrompt`: the radar's own worktree as the rebase instruction.
  static func rebasePrompt(_ mark: RadarMark, lang: Lang) -> String {
    let me = mark.selfWorktree
    return GitHandoff.rebaseInstruction(
      base: me.base, branch: me.branch, behind: me.behind, conflicts: me.baseConflicts.map(ConflictFile.conflict),
      uncommitted: me.uncommitted, lang: lang)
  }

  /// 让 agent rebase (conflict-radar/actions.ts `rebaseWithAgent`): shows the agent session and puts the instruction
  /// into its input line, unsent; when it cannot, the notice says why.
  func rebaseWithAgent(
    _ row: WorktreeRow, mark: RadarMark, gitButtons: GitButtons, select: @MainActor (String) -> Void
  ) async {
    guard let target = rebaseTarget(row) else { return }
    select(target.id)
    do {
      try await AgentInput.insert(
        Self.rebasePrompt(mark, lang: WorktreeGit.lang), session: target.id, gitButtons: gitButtons)
      focusTerminalView(target.id)
    } catch {
      let agent = target.kind.agent?.spec.label ?? "agent"
      notice = String(ui: "没能交给 \(agent)：\(error.localizedDescription)")
    }
  }

  func closeMerge() {
    merge = nil
    refresh()
  }
}
