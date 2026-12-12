// The app's one set of git and GitHub services for the right panel (the Electron app's main process holds one of each:
// src/main/ship.ts, src/main/pull-requests.ts, src/main/conflict-radar.ts). Made once by WaviMacApp and passed through
// the environment. It keeps the conflict radar's and the PR poll's watch lists in step with the workspace, as the
// renderer's bridges do (src/renderer/conflict-radar/store.ts `startConflictRadarBridge`,
// src/renderer/pull-requests/store.ts `startPullRequestBridge`), and mirrors what they send back: the radar's report
// per project root, the PR status per worktree and whether gh is usable. GitHub is reached only through `gh`.
import AppKit
import Observation
import Synchronization
import WaviCore
import WaviKit

/// The Worktree view's git: the app's language and runner.
enum WorktreeGit {
  static var lang: Lang { AppLang.lang }
  static let runner = GitRunner(lang: lang)
}

@MainActor
@Observable
final class WorktreeServices {
  /// The one window's name with the radar and the PR poll.
  static let watcher = "main"

  nonisolated let gh: GhClient
  nonisolated let prs: PullRequestService
  nonisolated let ship: ShipService
  nonisolated let radar: ConflictRadar
  nonisolated let archive: ArchiveService

  /// The radar's last report per project root (`useRadar.byRoot`).
  private(set) var reports: [String: RadarReport] = [:]
  /// The PR poll's last status per worktree path (`usePullRequests.byWorktree`).
  private(set) var prStatuses: [String: PrStatus] = [:]
  private(set) var ghState: GhState = .checking

  private enum Event: Sendable {
    case report(RadarReport)
    case status(PrStatus)
    case gh(GhState)
  }

  /// The workspace's project roots (their resolved paths too): the only roots the services accept.
  private final class Roots: Sendable {
    let set = Mutex<Set<String>>([])
  }

  private nonisolated let roots: Roots
  private nonisolated let events: AsyncStream<Event>.Continuation
  @ObservationIgnored private let stream: AsyncStream<Event>
  @ObservationIgnored private var sentRadar = ""
  @ObservationIgnored private var sentPrs = ""
  @ObservationIgnored private var following = false

  /// `ghSearchPath`: where gh is looked for instead of the login shell's PATH (the checks' fake gh); nil: the login
  /// shell's.
  init(ghSearchPath: String? = nil) {
    let lang = WorktreeGit.lang
    let runner = WorktreeGit.runner
    let roots = Roots()
    self.roots = roots
    let (stream, events) = AsyncStream<Event>.makeStream()
    self.stream = stream
    self.events = events
    let isProjectRoot: @Sendable (String) -> Bool = { root in
      let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
      return roots.set.withLock { $0.contains(root) || $0.contains(real) }
    }
    let gh =
      ghSearchPath.map { path in
        GhClient(lang: lang, loginPath: { path }, onState: { events.yield(.gh($0)) })
      } ?? GhClient(lang: lang, onState: { events.yield(.gh($0)) })
    self.gh = gh
    // Every 创建 PR comes from a click, which approves its first push (run.ts `pushApproved: true`).
    let prs = PullRequestService(
      gh: gh, runner: runner, lang: lang, isProjectRoot: isProjectRoot, confirm: { _ in false },
      onStatus: { _, status in events.yield(.status(status)) })
    self.prs = prs
    ship = ShipService(prs: prs, lang: lang, isProjectRoot: isProjectRoot)
    radar = ConflictRadar(
      runner: runner, isProjectRoot: isProjectRoot, onReport: { _, report in events.yield(.report(report)) })
    archive = ArchiveService(runner: runner, lang: lang, isProjectRoot: isProjectRoot)
  }

  /// The app's services; with `-WaviGhPath <dir>` (debug builds) gh is looked for there first.
  static func atLaunch() -> WorktreeServices {
    #if DEBUG
      if let path = UserDefaults.standard.string(forKey: "WaviGhPath"), path.hasPrefix("/") {
        return WorktreeServices(ghSearchPath: path)
      }
    #endif
    return WorktreeServices()
  }

  /// The preview's PRs (141I), as if gh had answered.
  func showPreview(_ statuses: [PrStatus]) {
    ghState = .ready
    for status in statuses { prStatuses[status.worktree] = status }
  }

  #if DEBUG
    /// A radar report as the radar would send it (SessionMetaCheck: the overlay's mark and 让 agent rebase).
    func showRadar(_ report: RadarReport) { reports[report.root] = report }
  #endif

  /// Whether gh is ready: statuses are shown only then (`usePrStatus`).
  func prStatus(_ worktree: String) -> PrStatus? { ghState == .ready ? prStatuses[worktree] : nil }

  /// The radar's mark for a workspace worktree path of the project at `root` (`markFor`): the others named by branch.
  func radarMark(root: String, worktree: String) -> RadarMark? {
    guard let report = reports[root] else { return nil }
    return ConflictRadarRules.mark(
      report, worktree: worktree,
      nameOf: { path in
        report.worktrees.first { $0.worktree == path }?.branch ?? (path as NSString).lastPathComponent
      }, lang: WorktreeGit.lang)
  }

  // MARK: - following the workspace

  /// For as long as the app runs: the services' roots and watch lists follow the workspace, reports and statuses come
  /// back, and window focus asks the radar and the PR poll again.
  func follow(_ store: WorkspaceStore) async {
    guard !following else { return }
    following = true
    observe(store)
    let center = NotificationCenter.default
    let radar = radar
    let prs = prs
    let active = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
      _ in
      Task {
        await radar.onFocus()
        await prs.setFocused(true)
      }
    }
    let resigned = center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) {
      _ in
      Task { await prs.setFocused(false) }
    }
    Task { [gh] in await gh.detect() }
    for await event in stream {
      switch event {
      case .report(let report): reports[report.root] = report
      case .status(let status): prStatuses[status.worktree] = status
      case .gh(let state): ghState = state
      }
    }
    center.removeObserver(active)
    center.removeObserver(resigned)
  }

  private func observe(_ store: WorkspaceStore) {
    withObservationTracking {
      _ = store.loaded
      _ = store.shell
    } onChange: { [weak self, weak store] in
      Task { @MainActor in
        guard let self, let store else { return }
        self.observe(store)
      }
    }
    sync(store)
  }

  /// Sends the watch lists when they changed (the bridges' `sync`).
  private func sync(_ store: WorkspaceStore) {
    guard store.loaded, !store.isPreview else { return }
    let file = store.file
    var set = Set<String>()
    for project in file.projects {
      set.insert(project.rootPath)
      set.insert(URL(fileURLWithPath: project.rootPath).resolvingSymlinksInPath().path)
    }
    roots.set.withLock { $0 = set }
    let rootOf = Dictionary(file.projects.map { ($0.id, $0.rootPath) }, uniquingKeysWith: { a, _ in a })
    // radarTargets: the worktrees with sessions, not archived; the stamp is their sessions' latest turn end.
    var stamps: [String: Double] = [:]
    for session in file.sessions {
      stamps[session.worktreeId] = max(stamps[session.worktreeId] ?? 0, session.finishedAt ?? 0)
    }
    var radarTargets: [JSONValue] = []
    var prTargets: [JSONValue] = []
    for worktree in file.worktrees where worktree.archived == nil {
      guard let root = rootOf[worktree.projectId] else { continue }
      prTargets.append(.object(["root": .string(root), "worktree": .string(worktree.path)]))
      if let stamp = stamps[worktree.id] {
        radarTargets.append(
          .object(["root": .string(root), "worktree": .string(worktree.path), "stamp": .number(stamp)]))
      }
    }
    let radarKey = "\(radarTargets)"
    if radarKey != sentRadar {
      sentRadar = radarKey
      let raw = JSONValue.array(radarTargets)
      Task { [radar] in await radar.watchTargets(watcher: Self.watcher, raw: raw) }
    }
    let prKey = "\(prTargets)"
    if prKey != sentPrs {
      sentPrs = prKey
      let raw = JSONValue.array(prTargets)
      Task { [prs] in await prs.watchTargets(Self.watcher, raw) }
    }
  }
}
