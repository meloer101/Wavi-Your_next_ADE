// State of the right panel's Git 图谱 (PRD F17, port of src/renderer/panels/git/store.ts), kept per worktree root so
// switching sessions swaps it at once and switching back finds it as it was. The graph loads in pages (the lane layout
// continues from the previous page's state); the refs and worktrees signature, checked on `.git` changes and every
// few seconds while the graph shows, decides when to reload it, with as many commits as were loaded. Git and the
// layout run off the main actor; the views get value snapshots.
import AppKit
import Foundation
import Observation
import WaviCore
import WaviKit

/// Which branches the graph draws (the Electron app's GitLogScope).
enum GitScope: CaseIterable, Identifiable {
  case all
  case worktrees

  var id: Self { self }

  var title: LocalizedStringResource {
    switch self {
    case .all: "全部分支"
    case .worktrees: "仅 worktree"
    }
  }

  var log: GitLogScope {
    switch self {
    case .all: .all
    case .worktrees: .worktrees
    }
  }
}

/// A ref pill on a commit row (Figma 138H Ref): a worktree with a session (its status glyph and branch), a local or
/// remote branch, or a tag.
struct GraphPill: Hashable, Sendable {
  enum Kind: Hashable, Sendable { case worktree, local, remote, tag }

  var kind: Kind
  var name: String
  /// Worktree pills: the worktree's sessions, the tab shown last first; the glyph shows the most urgent one's live
  /// status and a click switches to it (GitView.tsx picks the most urgent session per worktree).
  var sessions: [String] = []
  /// Preview pills: a drawn status instead of a session's.
  var previewStatus: PreviewStatus?
  /// Worktree pills: the worktree's folder as git lists it (symlinks resolved).
  var path: String?

  enum PreviewStatus: Hashable, Sendable { case running, waiting }

  /// Which card the pill opens (graph-model.ts `pillCardKey`): a worktree pill, or a local branch checked out in a
  /// worktree, the worktree's card; any other local branch its own; remote branches and tags none (the pointer is
  /// then on the row).
  static func cardKey(_ pill: GraphPill, worktrees: [GitWorktreeEntry]) -> String? {
    switch pill.kind {
    case .worktree: return pill.path.map { "worktree:\($0)" }
    case .local:
      if let checkedOut = worktrees.first(where: { $0.branch == pill.name }) { return "worktree:\(checkedOut.path)" }
      return "branch:\(pill.name)"
    case .remote, .tag: return nil
    }
  }
}

/// The graph of one root as loaded so far.
struct GraphData: Equatable, Sendable {
  var commits: [GitCommit]
  var rows: [GraphRow]
  /// Row of each commit hash.
  var index: [String: Int]
  var lanes: LaneState
  /// Lane columns the text column is aligned to: the first page's widest row (a wider row later shifts only itself).
  var columns: Int
  var hasMore: Bool
  var pills: [String: [GraphPill]]
  /// Refs, worktrees, HEAD, real paths and signature of the first page.
  var refs: [GitGraphRef]
  var worktrees: [GitWorktreeEntry]
  var head: String?
  var realPaths: [String: String]
  var signature: String

  /// The first page, or `page` laid out after `previous`. `sessions` maps workspace worktree paths to their sessions,
  /// the tab shown last first.
  init(_ page: GitLogPage, after previous: GraphData? = nil, sessions: [String: [String]]) {
    let start = previous?.lanes ?? GitLanes.initialLaneState(trunk: page.trunk?.hash)
    let laid = GitLanes.layoutRows(
      page.commits.map { GraphCommitInput(hash: $0.hash, parents: $0.parents) }, state: start)
    commits = (previous?.commits ?? []) + page.commits
    rows = (previous?.rows ?? []) + laid.rows
    var index = previous?.index ?? [:]
    let offset = previous?.commits.count ?? 0
    for (i, commit) in page.commits.enumerated() { index[commit.hash] = offset + i }
    self.index = index
    lanes = laid.state
    columns = previous?.columns ?? max(1, laid.rows.prefix(GitLog.graphPageSize).map(\.width).max() ?? 1)
    hasMore = page.hasMore
    refs = previous?.refs ?? page.refs
    worktrees = previous?.worktrees ?? page.worktrees
    head = previous == nil ? page.head : previous?.head
    realPaths = previous?.realPaths ?? page.realPaths
    signature = previous?.signature ?? page.signature
    pills =
      previous?.pills ?? Self.buildPills(refs: refs, worktrees: worktrees, sessions: sessions, realPaths: realPaths)
  }

  /// The pills again for other sessions (a session opened or closed while the graph shows).
  mutating func repill(_ sessions: [String: [String]]) {
    pills = Self.buildPills(refs: refs, worktrees: worktrees, sessions: sessions, realPaths: realPaths)
  }

  /// Drawn data (the preview).
  init(commits: [GitCommit], trunk: String?, pills: [String: [GraphPill]]) {
    let laid = GitLanes.layoutRows(
      commits.map { GraphCommitInput(hash: $0.hash, parents: $0.parents) },
      state: GitLanes.initialLaneState(trunk: trunk))
    self.commits = commits
    rows = laid.rows
    index = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($1.hash, $0) })
    lanes = laid.state
    columns = max(1, laid.rows.map(\.width).max() ?? 1)
    hasMore = false
    self.pills = pills
    refs = []
    worktrees = []
    head = commits.first?.hash
    realPaths = [:]
    signature = ""
  }

  /// Pills per commit, in Figma order: worktrees with a session, local branches, remote branches, tags. A branch
  /// checked out in a worktree that has a session shows once, as that worktree's pill (graph-model.ts `buildPills`).
  /// `sessions` is keyed by workspace path; git names worktrees by their real path (`realPaths`, GitView.tsx).
  static func buildPills(
    refs: [GitGraphRef], worktrees: [GitWorktreeEntry], sessions: [String: [String]], realPaths: [String: String]
  ) -> [String: [GraphPill]] {
    var byReal: [String: [String]] = [:]
    for (path, ids) in sessions where !ids.isEmpty { byReal[realPaths[path] ?? path] = ids }
    var pills: [String: [GraphPill]] = [:]
    var shownAsWorktree: Set<String> = []
    for worktree in worktrees {
      guard let head = worktree.head, let ids = byReal[worktree.path] else { continue }
      if let branch = worktree.branch { shownAsWorktree.insert(branch) }
      let name = worktree.branch ?? (worktree.path as NSString).lastPathComponent
      pills[head, default: []].append(GraphPill(kind: .worktree, name: name, sessions: ids, path: worktree.path))
    }
    let order: [GitRefKind: Int] = [.local: 0, .remote: 1, .tag: 2]
    // A stable sort, as JavaScript's.
    let sorted = refs.enumerated().sorted {
      (order[$0.element.kind]!, $0.offset) < (order[$1.element.kind]!, $1.offset)
    }
    for ref in sorted.map(\.element) {
      if ref.kind == .local && shownAsWorktree.contains(ref.name) { continue }
      let kind: GraphPill.Kind =
        switch ref.kind {
        case .local: .local
        case .remote: .remote
        case .tag: .tag
        }
      pills[ref.hash, default: []].append(GraphPill(kind: kind, name: ref.name))
    }
    return pills
  }
}

enum GraphLoad: Equatable, Sendable {
  case loading
  /// git is not installed (or only the macOS install stub is).
  case noGit
  case notRepo
  case failed(String)
  case loaded(GraphData)

  var data: GraphData? {
    if case .loaded(let data) = self { data } else { nil }
  }
}

struct RootGraph: Equatable {
  var scope = GitScope.all
  /// 全部分支 shows remote-tracking branches unless 显示远程分支 is off.
  var remotes = true
  var graph = GraphLoad.loading
  var loadingMore = false
  var fetching = false
  var fetchError: String?
  /// Finished loads from the top (what a check counts).
  var loads = 0
}

/// One store for the app (WaviMacApp owns it and puts it in the environment), as the Electron app's `useGit`: the
/// panel's header and its graph read the same roots.
@MainActor
@Observable
final class GitGraphStore {
  /// How often the graph checks whether a ref moved while it shows: linked worktrees' refs are not watched
  /// (GitView.tsx POLL_MS).
  static let pollMs = 4000

  private(set) var roots: [String: RootGraph] = [:]

  /// Bumped on every reload so answers to an older request are dropped.
  @ObservationIgnored private var generations: [String: Int] = [:]
  /// Workspace worktree paths of the root's project, sent along so git can resolve them.
  @ObservationIgnored private var known: [String: [String]] = [:]
  /// Workspace worktree path → its sessions, the tab shown last first.
  @ObservationIgnored private var sessions: [String: [String: [String]]] = [:]
  /// Signature checks: one at a time per root, a request while one runs asks for one more.
  @ObservationIgnored private var checks: [String: (running: Bool, again: Bool)] = [:]
  @ObservationIgnored private let service = GitGraphService(
    runner: GitRunner(lang: AppLang.lang))
  /// A root's first load, started while the view is first laid out (`prefetch`); the view's task joins it.
  @ObservationIgnored private var early: [String: Early] = [:]
  #if DEBUG
    /// Called with the root right after a load from the top is applied (AcceptanceCheck times the first page by it).
    @ObservationIgnored var loaded: ((String) -> Void)?
  #endif

  private struct Early {
    var known: [String]
    var sessions: [String: [String]]
    var started: ContinuousClock.Instant
    var task: Task<Void, Never>
  }

  func state(_ root: String) -> RootGraph { roots[root] ?? RootGraph() }

  private func update(_ root: String, _ change: (inout RootGraph) -> Void) {
    var state = state(root)
    change(&state)
    roots[root] = state
  }

  /// Starts a root's first load from the view's body: its `.task` starts only after the panel's first frame, and git
  /// then runs alongside that frame instead of after it. Nothing for a root loaded before (switching back reloads from
  /// the task, as before).
  func prefetch(_ root: String, known: [String], sessions: [String: [String]]) {
    guard generations[root] == nil, early[root] == nil else { return }
    let load = startLoad(root, known: known, sessions: sessions, extra: 0)
    early[root] = Early(known: known, sessions: sessions, started: .now, task: Task { await finishLoad(root, load) })
  }

  /// The view's load: the early one when it asked for the same and is no older than a poll, else a load.
  func load(_ root: String, known: [String], sessions: [String: [String]]) async {
    if let early = early.removeValue(forKey: root), early.known == known, early.sessions == sessions,
      early.started.duration(to: .now) < .milliseconds(Self.pollMs)
    {
      await early.task.value
      return
    }
    await loadGraph(root, known: known, sessions: sessions)
  }

  /// (Re)loads the graph from the top, keeping at least as many commits as were loaded (plus `extra`).
  func loadGraph(_ root: String, known: [String]? = nil, sessions: [String: [String]]? = nil, extra: Int = 0) async {
    await finishLoad(root, startLoad(root, known: known, sessions: sessions, extra: extra))
  }

  /// A load from the top under way: git and the layout already running off the main actor.
  private struct Load {
    var generation: Int
    /// The sessions its pills were built for.
    var paths: [String: [String]]
    var work: Task<GraphLoad, Never>
  }

  private func startLoad(_ root: String, known: [String]?, sessions: [String: [String]]?, extra: Int) -> Load {
    if let known { self.known[root] = known }
    if let sessions { self.sessions[root] = sessions }
    let generation = (generations[root] ?? 0) + 1
    generations[root] = generation
    let current = state(root)
    let loaded = current.graph.data?.commits.count ?? 0
    let request = GitLogRequest(
      root: root, skip: 0, limit: min(GitLog.graphMaxReload, max(GitLog.graphPageSize, loaded + extra)),
      scope: current.scope.log, remotes: current.remotes, known: self.known[root] ?? [])
    let service = service
    let paths = self.sessions[root] ?? [:]
    let work = Task.detached { () -> GraphLoad in
      guard await service.gitAvailable() else { return .noGit }
      do {
        guard let page = try await service.logPage(request) else { return .notRepo }
        return .loaded(GraphData(page, sessions: paths))
      } catch {
        return .failed("\(error)")
      }
    }
    return Load(generation: generation, paths: paths, work: work)
  }

  private func finishLoad(_ root: String, _ load: Load) async {
    let result = await load.work.value
    guard generations[root] == load.generation else { return }
    update(root) {
      $0.graph = repilled(root, result, from: load.paths)
      $0.loadingMore = false
      $0.loads += 1
    }
    #if DEBUG
      loaded?(root)
    #endif
  }

  /// The workspace's sessions per worktree changed: the pills follow without a reload (GitView.tsx recomputes them).
  func setSessions(_ root: String, _ sessions: [String: [String]]) {
    guard self.sessions[root] != sessions else { return }
    self.sessions[root] = sessions
    guard var data = state(root).graph.data else { return }
    data.repill(sessions)
    update(root) { $0.graph = .loaded(data) }
  }

  /// A load that read the sessions before they changed gets the current ones' pills.
  private func repilled(_ root: String, _ load: GraphLoad, from paths: [String: [String]]) -> GraphLoad {
    let now = sessions[root] ?? [:]
    guard now != paths, var data = load.data else { return load }
    data.repill(now)
    return .loaded(data)
  }

  /// The next page, laid out from where the last one stopped.
  func loadMore(_ root: String) async {
    let current = state(root)
    guard let graph = current.graph.data, graph.hasMore, !current.loadingMore else { return }
    let generation = generations[root] ?? 0
    update(root) { $0.loadingMore = true }
    let request = GitLogRequest(
      root: root, skip: graph.commits.count, limit: GitLog.graphPageSize, scope: current.scope.log,
      remotes: current.remotes, known: known[root] ?? [])
    let service = service
    let paths = sessions[root] ?? [:]
    let next = await Task.detached { () -> GraphData?? in
      guard let page = try? await service.logPage(request) else { return .some(nil) }
      // Refs moved since the first page: the pages no longer line up.
      guard page.signature == graph.signature else { return nil }
      return .some(GraphData(page, after: graph, sessions: paths))
    }.value
    guard generations[root] == generation else { return }
    switch next {
    case .some(.some(let data)): update(root) { $0.graph = repilled(root, .loaded(data), from: paths) }
    case .some(.none): update(root) { $0.loadingMore = false }
    case .none:
      // Reload everything plus the page asked for.
      await loadGraph(root, extra: GitLog.graphPageSize)
    }
  }

  /// Reloads the graph when a ref or a worktree HEAD moved.
  func checkForUpdates(_ root: String) async {
    guard state(root).graph != .loading else { return }
    if checks[root]?.running == true {
      checks[root]?.again = true
      return
    }
    checks[root] = (true, false)
    defer { checks[root] = nil }
    repeat {
      checks[root]?.again = false
      let service = service
      let signature = await Task.detached { (try? await service.signature(root)) ?? "" }.value
      if signature != (state(root).graph.data?.signature ?? "") { await loadGraph(root) }
    } while checks[root]?.again == true
  }

  /// 刷新: the graph from the top.
  func refresh(_ root: String) async { await loadGraph(root) }

  func setScope(_ root: String, _ scope: GitScope) {
    guard state(root).scope != scope else { return }
    update(root) {
      $0.scope = scope
      $0.graph = .loading
    }
    Task { await loadGraph(root) }
  }

  func setRemotes(_ root: String, _ remotes: Bool) {
    guard state(root).remotes != remotes else { return }
    update(root) {
      $0.remotes = remotes
      $0.graph = .loading
    }
    Task { await loadGraph(root) }
  }

  /// 拉取: `git fetch --all --prune`, then whatever moved.
  func fetch(_ root: String) async {
    guard !state(root).fetching else { return }
    update(root) {
      $0.fetching = true
      $0.fetchError = nil
    }
    let service = service
    let error = await Task.detached { () -> String in
      do { return try await service.fetchAll(root) } catch { return "\(error)" }
    }.value
    update(root) {
      $0.fetching = false
      $0.fetchError = error.isEmpty ? nil : error
    }
    await checkForUpdates(root)
  }
}
