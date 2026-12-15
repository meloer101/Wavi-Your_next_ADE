// The toolbar's git split button (PRD F16 v1.257 / v1.261, Figma 139H / 139I / 139O): what it reads for the worktree
// of the session shown and what it is doing. The Electron app's src/renderer/git-actions/facts.ts (`gitPlace`,
// `gitPlanOf`, `readGit`, `useGitButton`), runs.ts (the running step, the result line, the diverged HEAD) and
// remembered.ts (the repository's last exit, the PR 撤销 closed). The chain itself is WaviKit's GitButton; git and gh
// run through the app's WorktreeServices (ShipService, PullRequestService) off the main actor; GitButtonRun.swift has
// the steps. The change list is read again on the worktree's file events and every few seconds while it is shown; the
// preflight when what it depends on changed (git/changes-model.ts `preflightKey`).
import AppKit
import Observation
import Synchronization
import WaviCore
import WaviKit

/// The worktree a git button acts on (facts.ts `GitPlace`): its record, project and sessions.
struct GitPlace: Equatable {
  let path: String
  let root: String
  let isMain: Bool
  let baseBranch: String?
  let branch: String
  /// Workspace records at that path (they archive together).
  let worktreeIds: [String]
  /// Every session of the worktree.
  let sessions: [String]
  /// The agent session that takes hand-offs and 审阅: the shown one when it is an agent, else the worktree's first.
  let agent: String?
  let agentKind: AgentKind?
  let agentUi: SessionUi?
  let agentTitle: String?
}

/// What 撤销 on a result line takes back (runs.ts `GitUndo`).
enum GitUndo: Equatable {
  case commit(String)
  /// 创建 PR still inside its undo time: nothing has been sent (v1.272).
  case cancelPr
  /// A created PR; `exit`: the repository's last exit before that click, restored with it.
  case closePr(number: Int, url: String, branch: String, head: String, deleteRemoteBranch: Bool, exit: ShipExitKind?)
}

/// The one line under the button (runs.ts `GitToast`, Figma 139O).
struct GitResult: Equatable {
  /// A fresh number per line, so a new one restarts its clock.
  let serial: Int
  let ok: Bool
  let text: String
  let detail: String?
  var undo: GitUndo?
  /// The step is still running: the line stays until the step says how it ended.
  var pending = false
}

@MainActor
@Observable
final class GitButtons {
  /// What was read last for a worktree path.
  struct Read {
    var changes: GitChanges
    var preflight: ShipPreflight?
    var preflightKey = ""
  }

  /// run.ts `TOAST_MS` / `UNDO_TOAST_MS`.
  static let resultSeconds = 4.0
  static let undoResultSeconds = 8.0
  /// The change list is read again this often while the worktree is shown (besides its file events).
  static let pollSeconds = 5.0

  private(set) var reads: [String: Read] = [:]
  private(set) var running: [String: GitStepId] = [:]
  private(set) var results: [String: GitResult] = [:]
  /// Where a 拉取 found the branch diverged, by worktree: the HEAD then (runs.ts `divergedAt`).
  private(set) var divergedAt: [String: String] = [:]
  /// A 推送 of the base that went through from a worktree (合并后自动归档's path ②).
  private(set) var basePushes: [String: (sha: String, at: Double)] = [:]
  /// The result line the pointer is over: it does not go.
  var held: String?

  @ObservationIgnored let services: WorktreeServices
  @ObservationIgnored let store: WorkspaceStore
  @ObservationIgnored let terminals: Terminals
  @ObservationIgnored let guis: GuiSessions
  @ObservationIgnored let chats: ChatStore
  @ObservationIgnored let writer: PrWriter
  /// The window's status store (each session's live status) and its way to show a session (nil: none is left); set by
  /// the window.
  @ObservationIgnored var status: StatusStore?
  @ObservationIgnored var select: (String?) -> Void = { _ in }
  /// The 创建 PR runs still inside their undo time, by worktree: what 撤销 calls.
  @ObservationIgnored var undoable: [String: () -> Void] = [:]
  @ObservationIgnored private var serial = 0
  @ObservationIgnored private var clocks: [String: Task<Void, Never>] = [:]
  /// The read under way per worktree: a caller that needs the state waits for it instead of reading nothing.
  @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
  #if DEBUG
    /// Whether a read of the worktree is under way (GitButtonCheck runs a step during one).
    func isReading(_ path: String) -> Bool { loading[path] != nil }
    /// Forgets what was read of the worktree, as before its first read after launch.
    func forgetRead(_ path: String) { reads[path] = nil }
  #endif
  /// The split button's and the right panel's AppKit views, to place the result line from (GitResultPlacement).
  @ObservationIgnored weak var buttonView: NSView?
  @ObservationIgnored weak var panelView: NSView?
  /// Counts the moves of those views: the result line is placed again.
  private(set) var layoutTick = 0
  /// 批准 (PRD F26): the claimed issues 自动领取 keeps (set by Automation.attach), what this window merged, the
  /// chain running per worktree path, and the issue a running 合并 closes.
  @ObservationIgnored var issueRecords: () -> [IssueRecord] = { [] }
  @ObservationIgnored var reportIssue: (OrderedJSON) async -> Void = { _ in }
  var approvedIssues: Set<String> = []
  var approving: [String: Int] = [:]
  @ObservationIgnored var closing: [String: Int] = [:]
  #if DEBUG
    /// The result line's frame in window coordinates (the checks read it).
    @ObservationIgnored var lineFrame: CGRect?
  #endif
  /// 合并后自动归档 (AutoArchive.swift); none in the preview.
  @ObservationIgnored private(set) var autoArchiver: AutoArchiver?
  /// The preview's drawn button and line (`-WaviGitPreview`).
  @ObservationIgnored var preview: (state: GitButtonState, result: GitResult?)?

  var lang: Lang { WorktreeGit.lang }

  init(services: WorktreeServices, store: WorkspaceStore, terminals: Terminals, guis: GuiSessions, chats: ChatStore) {
    self.services = services
    self.store = store
    self.terminals = terminals
    self.guis = guis
    self.chats = chats
    writer = PrWriter(
      prs: services.prs, settings: { GitButtons.prSettings }, isQuitting: { GitButtons.quitting.withLock { $0 } },
      searchPath: GitButtons.writerSearchPath)
    stopWritersAtQuit()
    #if DEBUG
      if store.isPreview { preview = GitButtonPreview.fromDefaults() }
    #endif
    if !store.isPreview { autoArchiver = AutoArchiver(buttons: self) }
  }

  /// Set at quit: a write asked for after that starts nothing (pr-writer.ts `isQuitting`).
  nonisolated private static let quitting = Mutex(false)

  /// At quit the commit-message / PR writers' agents are stopped (pr-writer.ts `cancelAllShipText` on before-quit):
  /// each is its own process group and would outlive the app. The quit waits a second at most.
  private func stopWritersAtQuit() {
    let writer = writer
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { _ in
      GitButtons.quitting.withLock { $0 = true }
      let done = DispatchSemaphore(value: 0)
      Task.detached {
        await writer.cancelAll()
        done.signal()
      }
      _ = done.wait(timeout: .now() + 1)
    }
  }

  /// 设置 · 自动化 · PR as stored (`pr.*`), the defaults until a pane sets them.
  nonisolated static var prSettings: AppSettings.Pr {
    var pr = AppSettings.defaults.pr
    let defaults = UserDefaults.standard
    if let writer = defaults.string(forKey: "pr.writer").flatMap(AppSettings.Writer.init(rawValue:)) {
      pr.writer = writer
    }
    if let model = defaults.string(forKey: "pr.writerClaudeModel") { pr.writerClaudeModel = model }
    if let model = defaults.string(forKey: "pr.writerCodexModel") { pr.writerCodexModel = model }
    return pr
  }

  /// Where the writer looks for claude / codex: the login shell's (nil); with `-WaviGhPath` (the checks) that folder
  /// only, so no real agent is started.
  nonisolated static var writerSearchPath: (@Sendable () async -> String)? {
    #if DEBUG
      if let path = UserDefaults.standard.string(forKey: "WaviGhPath"), path.hasPrefix("/") { return { path } }
    #endif
    return nil
  }

  // MARK: - where a session's button acts

  /// The worktree of session `id` with its project and sessions (facts.ts `gitPlace`); nil when there is none or it is
  /// archived. The preview's is drawn.
  func place(_ id: String) -> GitPlace? {
    if store.isPreview {
      guard let group = store.shell.group(of: id) ?? store.shell.groups.first else { return nil }
      let folder = group.folder ?? "/Users/preview/code/\(group.name)"
      let tabs = store.shell.worktree(of: id).tabs.map(\.id)
      return GitPlace(
        path: folder, root: folder, isMain: false, baseBranch: "main", branch: "jacoy/cookie", worktreeIds: [],
        sessions: tabs, agent: id, agentKind: .agent(.claude), agentUi: .gui, agentTitle: store.shell.row(id)?.title)
    }
    guard let worktree = store.worktree(of: id), worktree.archived == nil,
      let project = store.file.projects.first(where: { $0.id == worktree.projectId })
    else { return nil }
    let ids = store.file.worktrees.filter { $0.projectId == worktree.projectId && $0.path == worktree.path }.map(\.id)
    let sessions = store.file.sessions.filter { ids.contains($0.worktreeId) }
    let shown = sessions.first { $0.id == id && $0.kind != .shell }
    let agent = shown ?? sessions.first { $0.kind != .shell }
    return GitPlace(
      path: worktree.path, root: project.rootPath, isMain: worktree.isMain, baseBranch: worktree.baseBranch,
      branch: worktree.branch, worktreeIds: ids, sessions: sessions.map(\.id), agent: agent?.id,
      agentKind: agent?.kind, agentUi: agent?.ui, agentTitle: agent?.title)
  }

  /// The agent's name as the hand-offs and labels say it (merge/model.ts `agentLabel`).
  static func agentLabel(_ kind: AgentKind?) -> String? { kind?.agent?.spec.label }

  // MARK: - the button's state

  /// The button of `place` as drawn (facts.ts `gitPlanOf`): 批准 #N in the primary's place while a claimed issue
  /// waits (or its chain runs); nil while its change list is unread (or it is no git worktree).
  func state(_ place: GitPlace) -> GitButtonState? {
    if let preview { return preview.state }
    guard let state = rawState(place) else { return nil }
    let issue = approving[place.path] ?? waitingIssue(place)?.record.number
    return GitButton.withApproval(state, issue: issue, lang: lang)
  }

  /// The button's own state, without 批准: what its steps run from.
  func rawState(_ place: GitPlace) -> GitButtonState? {
    guard let read = reads[place.path] else { return nil }
    let pr = services.prStatus(place.path)
    let changes = read.changes
    let list = GitChangeList(
      branch: changes.branch, base: changes.base, ahead: changes.ahead, uncommitted: changes.uncommitted,
      untrackedOmitted: changes.untrackedOmitted, head: changes.head, baseRef: changes.baseRef)
    let radar = services.radarMark(root: place.root, worktree: place.path)
    let input = GitButton.inputFrom(
      preflight: read.preflight, remembered: Self.remembered(place.root), prStatus: pr, changes: list,
      isMain: place.isMain, projectRoot: place.root, gh: services.ghState, agent: Self.agentLabel(place.agentKind),
      sessions: place.sessions.map { status(of: $0) },
      radarConflicts: radar.map { $0.selfWorktree.baseConflicts.map(\.path) },
      ticked: Self.ticked(changes).count)
    let facts = GitButton.withoutUndonePr(input, undone: Self.undonePr(place.path), status: pr).facts
    return GitButton.state(facts, divergedAt: divergedAt[place.path], lang: lang)
  }

  /// A session's live status (idle until the status store has heard of it).
  func status(of id: String) -> AgentStatus { status?.state(id)?.status ?? .idle }

  /// The 未提交 paths 提交 takes (changes-model.ts `tickedPaths`): every file the list can commit (no ticks yet in the
  /// native Git view).
  static func ticked(_ changes: GitChanges) -> [String] {
    changes.uncommitted.filter { $0.nested != true }.map(\.path)
  }

  func result(_ place: GitPlace) -> GitResult? {
    if let preview { return preview.result }
    return results[place.path]
  }

  // MARK: - reading

  /// Follows the worktree of `place` while its button is shown: its change list on every file event (at most once a
  /// second) and every few seconds, its preflight when that changed, and the PR poll for it.
  func follow(_ place: GitPlace, watches: WorktreeWatches) async {
    guard preview == nil else { return }
    var token: WorktreeWatches.Token?
    var pending: Task<Void, Never>?
    token = watches.subscribe(place.path) { [weak self] _ in
      guard pending == nil else { return }
      pending = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(1))
        pending = nil
        await self?.reload(place)
      }
    }
    Task { [prs = services.prs] in await prs.refreshWorktree(place.path) }
    while !Task.isCancelled {
      await reload(place)
      try? await Task.sleep(for: .seconds(Self.pollSeconds))
    }
    pending?.cancel()
    token?.stop()
  }

  /// Reads the change list again, then the preflight when what it depends on moved (or `force`). Null changes (not a
  /// git worktree) leave the button unread.
  func reload(_ place: GitPlace, force: Bool = false) async {
    let path = place.path
    guard preview == nil else { return }
    // One read per worktree at a time. A caller arriving during one waits for it (a step run right after launch or a
    // file change read nothing and said 不是 git 仓库); a forced one then reads again, since that read may predate
    // what it needs.
    if let running = loading[path] {
      await running.value
      guard force else { return }
      // Another read that started after this one waited covers it; the finished one may still be listed (its owner
      // has not resumed yet), and then this forced read runs its own.
      if let again = loading[path], again != running {
        await again.value
        return
      }
    }
    let job = Task { await read(place, force: force) }
    loading[path] = job
    await job.value
    if loading[path] == job { loading[path] = nil }
  }

  private func read(_ place: GitPlace, force: Bool) async {
    let path = place.path
    let base = place.baseBranch
    let read = await Task.detached { () -> GitChanges?? in
      try? await GitGraphService(runner: WorktreeGit.runner).changes(path, base: base)
    }.value
    guard let read, let changes = read else {
      reads[path] = nil
      return
    }
    let status = services.prStatus(path)
    let live = PullRequests.livePr(status)
    let key = [
      services.ghState.rawValue, changes.base ?? "", "\(changes.ahead)", "\(changes.behind)",
      "\(changes.uncommitted.count)", "\(live?.number ?? 0)", live?.state.rawValue ?? "", status?.local?.head ?? "",
      live?.details?.headOid ?? "", changes.head ?? "", running[path] == nil ? "" : "running",
    ].joined(separator: ":")
    var entry = reads[path] ?? Read(changes: changes)
    entry.changes = changes
    let ask = force || entry.preflight == nil || entry.preflightKey != key
    entry.preflightKey = key
    reads[path] = entry
    // A poll that worked shows the PR 撤销 closed open again (reopened on GitHub): the marker goes (facts.ts).
    if let undone = Self.undonePr(path), status?.error == nil, live?.number == undone {
      Self.rememberUndonePr(path, nil)
    }
    guard ask else { return }
    let ship = services.ship
    let raw = JSONValue.object(["root": .string(place.root), "worktree": .string(path)])
    let preflight = await ship.shipPreflight(raw)
    reads[path]?.preflight = preflight
  }

  /// The worktree's state may have moved without a file changing: read it all again (run.ts `refresh`).
  func refresh(_ place: GitPlace) async {
    await services.prs.refreshWorktree(place.path)
    await reload(place, force: true)
  }

  // MARK: - runs and results (runs.ts)

  /// Claims the worktree for one step; false while another runs.
  func start(_ path: String, _ step: GitStepId) -> Bool {
    guard running[path] == nil else { return false }
    running[path] = step
    dismiss(path)
    return true
  }

  func end(_ path: String) { running[path] = nil }

  func noteLayout() { layoutTick &+= 1 }

  func setDiverged(_ path: String, head: String?) { divergedAt[path] = head }

  func noteBasePush(_ path: String, sha: String) { basePushes[path] = (sha, Date().timeIntervalSince1970 * 1000) }

  /// Shows the result line under the button; it goes after 4 s (8 s with 撤销), not while pending or held.
  func show(_ path: String, ok: Bool, text: String, detail: String? = nil, undo: GitUndo? = nil, pending: Bool = false)
  {
    serial += 1
    results[path] = GitResult(serial: serial, ok: ok, text: text, detail: detail, undo: undo, pending: pending)
    startClock(path)
  }

  func dismiss(_ path: String) {
    results[path] = nil
    clocks.removeValue(forKey: path)?.cancel()
  }

  /// The pointer left the line: its clock starts again.
  func release(_ path: String) {
    if held == path { held = nil }
    startClock(path)
  }

  private func startClock(_ path: String) {
    clocks.removeValue(forKey: path)?.cancel()
    guard let result = results[path], !result.pending, held != path else { return }
    let seconds = result.undo == nil ? Self.resultSeconds : Self.undoResultSeconds
    clocks[path] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled, let self, self.results[path]?.serial == result.serial, self.held != path else { return }
      self.results[path] = nil
    }
  }

  // MARK: - remembered (remembered.ts)

  static func remembered(_ root: String) -> ShipExitKind? {
    UserDefaults.standard.string(forKey: "wavi.ship-exit:\(root)").flatMap(ShipExitKind.init(rawValue:))
  }

  static func remember(_ root: String, _ kind: ShipExitKind?) {
    UserDefaults.standard.set(kind?.rawValue, forKey: "wavi.ship-exit:\(root)")
  }

  static func undonePr(_ worktree: String) -> Int? {
    let number = UserDefaults.standard.integer(forKey: "wavi.pr-undone:\(worktree)")
    return number > 0 ? number : nil
  }

  static func rememberUndonePr(_ worktree: String, _ number: Int?) {
    UserDefaults.standard.set(number, forKey: "wavi.pr-undone:\(worktree)")
  }
}
