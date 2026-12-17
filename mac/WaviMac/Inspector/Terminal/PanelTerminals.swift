// The right panel's 终端 shells (PRD F17; src/renderer/panels/terminal/store.ts + actions.ts): plain shells in a
// worktree, one per tab, shared by every session of the worktree. They are no workspace sessions (no sidebar row, no
// status) and are not saved in the workspace: they run in the pty daemon under `panel-<worktreeId>-<n>`
// (PanelTerminalId), so after a relaunch the view takes in the ones still running (they reattach with their screen).
// A shell starts like a terminal session (AgentHooks.prepare(.shell…): the agent shims, so an agent started in it by
// hand reports) and gets the worktree's TR_PORT. Its tab goes when its process ends; closing a tab kills its shell; when a worktree leaves the
// workspace (removed, archived, its project removed) its shells end, and at launch the ones of a worktree no longer
// there are ended.
import Foundation
import Observation
import WaviCore
import WaviKit

/// Where a worktree's panel shells run: its id (in their PTY ids) and folder (their cwd).
struct PanelWorktree: Hashable {
  var id: String
  var path: String
}

@MainActor
@Observable
final class PanelTerminals {
  struct Tabs: Equatable {
    /// PTY ids, in the order they were opened (by number).
    var ids: [String] = []
    /// The tab shown; nil only when there are none.
    var active: String?
  }

  private(set) var worktrees: [String: Tabs] = [:]
  /// The shell's own terminal title (OSC 0 / 2), by id; a tab without one shows the shell's name.
  private(set) var titles: [String: String] = [:]
  /// What each tab's terminal starts in the daemon (or attaches to), once its launch is prepared.
  private(set) var requests: [String: HostSpawnRequest] = [:]
  /// The tab the user last picked or opened: it takes the keyboard; one shown when the view opens does not.
  private(set) var focused: String?
  /// The windows whose 终端 view shows each shell: a shell's view is drawn in one window at a time, the one that
  /// showed it last (ROADMAP N6 G2).
  private(set) var hosts = WindowHosts()

  /// Highest number handed out per worktree this run, so a closed tab's id (its process may still be ending) is not
  /// reused.
  @ObservationIgnored private var issued: [String: Int] = [:]
  /// Every panel id the daemon held when the app connected (ended ones too): their numbers are not handed out again.
  @ObservationIgnored private var heldIds: [String] = []
  /// Running shells the daemon held when the app connected that no view has taken in or ended yet.
  @ObservationIgnored private var adoptable: Set<String> = []
  @ObservationIgnored private var preparing: Set<String> = []
  @ObservationIgnored private weak var terminals: Terminals?
  @ObservationIgnored private var daemon: DaemonTerminals?
  /// The workspace whose worktrees the shells follow (WaviMacApp sets it).
  @ObservationIgnored var workspace: WorkspaceStore? {
    didSet { followWorkspace() }
  }

  /// The login shell's name, a tab's title until the shell sets one.
  static let shellName = (PlainLaunch.loginShell as NSString).lastPathComponent

  // MARK: - Reading

  func tabs(_ worktreeId: String) -> Tabs { worktrees[worktreeId] ?? Tabs() }

  func title(_ id: String) -> String { titles[id] ?? Self.shellName }

  /// Whether the window draws the shell (another window's 终端 view showed it after this one: it is drawn there).
  func draws(_ id: String, window: String) -> Bool { hosts.draws(id, window: window) }

  /// A window's 终端 view shows the shell (nil: none), in place of `previous`.
  func host(_ id: String?, window: String, previous: String? = nil) {
    var next = hosts
    if let previous, previous != id { next.unhost(previous, window: window) }
    if let id { next.host(id, window: window) }
    if next != hosts { hosts = next }
  }

  /// A window went (its views may go without `onDisappear`): the shells it showed are drawn where they were shown
  /// before.
  func forget(window: String) {
    var next = hosts
    next.forget(window: window)
    if next != hosts { hosts = next }
  }

  /// A window's 终端 view went: the shell it showed is drawn where it was shown before, if anywhere.
  func unhost(_ id: String?, window: String) {
    guard let id else { return }
    var next = hosts
    next.unhost(id, window: window)
    if next != hosts { hosts = next }
  }

  /// The worktree the panel works on: the shown session's; with `-WaviPreview` the group's folder stands for it.
  func worktree(for context: InspectorContext) -> PanelWorktree? {
    if context.preview { return PanelWorktree(id: "preview", path: context.worktreePath ?? NSHomeDirectory()) }
    guard let worktree = workspace?.worktree(of: context.sessionId), worktree.archived == nil else { return nil }
    return PanelWorktree(id: worktree.id, path: worktree.path)
  }

  // MARK: - The daemon

  /// The app connected to the pty daemon: the panel shells it holds are taken in by their worktree's view; ended ones
  /// are dropped (nothing shows them again).
  func connected(_ terminals: Terminals, _ daemon: DaemonTerminals) {
    self.terminals = terminals
    self.daemon = daemon
    let held = daemon.held.filter { $0.pipe != true && PanelTerminalId.isPanel($0.id) }
    heldIds = held.map(\.id)
    adoptable = Set(held.filter { $0.exit == nil }.map(\.id))
    for info in held where info.exit != nil { terminals.close(info.id) }
    endGoneWorktrees()
  }

  /// What became of a terminal's process (Terminals routes every terminal's here): a panel shell that ended takes its
  /// tab with it.
  func lifecycle(_ id: String, _ event: DaemonTerminals.Lifecycle) {
    guard PanelTerminalId.isPanel(id) else { return }
    switch event {
    case .exited, .attached(exited: true, _): end(id)
    default: break
    }
  }

  // MARK: - Tabs

  /// The view opened for the worktree: its tabs are the shells it has, with the ones the daemon still runs taken in;
  /// with none at all a first shell opens.
  func show(_ worktree: PanelWorktree) {
    guard daemon != nil else { return }
    let live = adoptable.filter { PanelTerminalId.parse($0)?.worktreeId == worktree.id }
    adoptable.subtract(live)
    var tabs = tabs(worktree.id)
    let fresh = live.filter { !tabs.ids.contains($0) }
    if !fresh.isEmpty {
      tabs.ids = (tabs.ids + fresh).sorted(by: Self.byNumber)
      tabs.active = tabs.active ?? tabs.ids.first
      worktrees[worktree.id] = tabs
    }
    if tabs.ids.isEmpty {
      _ = open(worktree)
      return
    }
    for id in tabs.ids { prepare(id, cwd: worktree.path) }
  }

  /// A new shell in the worktree, shown at once (and given the keyboard when the user opened it).
  @discardableResult
  func open(_ worktree: PanelWorktree, focus: Bool = false) -> String {
    let number = max(
      PanelTerminalId.nextNumber(tabs(worktree.id).ids + heldIds, worktreeId: worktree.id),
      (issued[worktree.id] ?? 0) + 1)
    issued[worktree.id] = number
    let id = PanelTerminalId.make(worktree.id, number)
    var tabs = tabs(worktree.id)
    tabs.ids.append(id)
    tabs.active = id
    worktrees[worktree.id] = tabs
    if focus { focused = id }
    prepare(id, cwd: worktree.path)
    return id
  }

  func select(_ id: String) {
    guard let worktreeId = PanelTerminalId.parse(id)?.worktreeId, var tabs = worktrees[worktreeId],
      tabs.ids.contains(id)
    else { return }
    focused = id
    guard tabs.active != id else { return }
    tabs.active = id
    worktrees[worktreeId] = tabs
  }

  /// Closes the tab: its shell is killed and its screen dropped.
  func close(_ id: String) { end(id) }

  // MARK: - Internals

  private static func byNumber(_ a: String, _ b: String) -> Bool {
    (PanelTerminalId.parse(a)?.n ?? 0) < (PanelTerminalId.parse(b)?.n ?? 0)
  }

  /// Prepares the shell's launch (the agent shims) once per run.
  private func prepare(_ id: String, cwd: String) {
    guard requests[id] == nil, !preparing.contains(id), let terminals else { return }
    preparing.insert(id)
    Task {
      let launch = await terminals.hooks.prepare(.shell, id, cwd)
      // The worktree's TR_PORT, as every terminal of it gets (PRD F4).
      let env = launch.env.merging(await workspace?.portEnv(cwd) ?? [:]) { $1 }
      preparing.remove(id)
      // Closed while it was being prepared.
      guard let worktreeId = PanelTerminalId.parse(id)?.worktreeId, tabs(worktreeId).ids.contains(id),
        let program = launch.argv.first
      else { return }
      requests[id] = HostSpawnRequest(
        id: id, cwd: cwd, agent: AgentKind.shell.rawValue, command: program, args: Array(launch.argv.dropFirst()),
        env: env.isEmpty ? nil : env, baseEnv: AppEnvironment.current(), cols: 80, rows: 24)
    }
  }

  /// Ends a shell (shown or not) and forgets its tab; the tab after it (else before it) is shown.
  private func end(_ id: String) {
    adoptable.remove(id)
    requests[id] = nil
    titles[id] = nil
    if focused == id { focused = nil }
    terminals?.close(id)
    guard let worktreeId = PanelTerminalId.parse(id)?.worktreeId, var tabs = worktrees[worktreeId],
      let at = tabs.ids.firstIndex(of: id)
    else { return }
    tabs.ids.remove(at: at)
    if tabs.active == id { tabs.active = at < tabs.ids.count ? tabs.ids[at] : tabs.ids.last }
    worktrees[worktreeId] = tabs.ids.isEmpty ? nil : tabs
  }

  /// A panel shell's own title (OSC 0 / 2), routed here by Terminals.
  func setTitle(_ id: String, _ title: String) {
    guard let worktreeId = PanelTerminalId.parse(id)?.worktreeId, tabs(worktreeId).ids.contains(id) else { return }
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard titles[id] != (trimmed.isEmpty ? nil : trimmed) else { return }
    titles[id] = trimmed.isEmpty ? nil : trimmed
  }

  /// Follows the workspace's worktrees for as long as the app runs.
  private func followWorkspace() {
    guard let workspace else { return }
    withObservationTracking {
      _ = workspace.loaded
      _ = workspace.file
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.endGoneWorktrees()
        self?.followWorkspace()
      }
    }
    endGoneWorktrees()
  }

  /// The shells of worktrees no longer in the workspace (or archived) end, the ones no view has taken in too.
  private func endGoneWorktrees() {
    guard daemon != nil, let workspace, workspace.loaded, !workspace.isPreview else { return }
    let kept = Set(workspace.file.worktrees.filter { $0.archived == nil }.map(\.id))
    let gone = (worktrees.values.flatMap(\.ids) + adoptable).filter { id in
      PanelTerminalId.parse(id).map { !kept.contains($0.worktreeId) } ?? false
    }
    for id in gone { end(id) }
  }
}
