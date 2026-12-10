// The user's workspace as the window shows it (PRD F1–F4, §6.21): projects, worktrees and CLI sessions from the app's
// own workspace.json (WaviCore's WorkspaceFileStore), imported once from the Electron app on the first run
// (WorkspaceImport). The views read `shell`, a ShellState built from the file: one sidebar row per worktree with
// sessions, whose sessions are its tabs (v1.296), the overview's cards, ⌘K's entries. New sessions are added here and
// started in the pty daemon by their terminal pane; a closed one is removed (killing its process is Terminals'). With
// `-WaviPreview` (Debug builds) the store holds PreviewData instead and writes nothing.
import AppKit
import Foundation
import Observation
import WaviCore
import WaviKit

/// What starts a CLI session in the pty daemon: the argument vector (`argv[0]` is the program) and variables added to
/// the session's environment. The single seam for launch preparation (AgentHooks puts the hooks in through it).
typealias LaunchPreparation =
  @MainActor (_ agent: AgentKind, _ sessionId: String, _ cwd: String) async -> (argv: [String], env: [String: String])

/// The launch without hooks: the agent inside the user's login shell, which stays once the agent exits (PRD §6.2).
enum PlainLaunch {
  static var loginShell: String {
    ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
  }

  static func prepare(
    _ agent: AgentKind, _ sessionId: String, _ cwd: String, options: AgentLaunchOptions = AgentLaunchOptions()
  ) -> (argv: [String], env: [String: String]) {
    let shell = loginShell
    let realCwd = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
    let args = (try? AgentLaunch.shellArgs(agent, realCwd: realCwd, shell: shell, options: options)) ?? ["-l"]
    return ([shell] + args, [:])
  }
}

@MainActor
@Observable
final class WorkspaceStore {
  /// What the window draws.
  private(set) var shell: ShellState
  /// The workspace has been read (always true for the preview).
  private(set) var loaded: Bool
  /// The agent CLIs found on the login shell's PATH; Claude Code and Codex are listed either way.
  private(set) var agents = AgentAvailability()
  let isPreview: Bool

  /// How a CLI session is started; replaced by the launch with hooks.
  @ObservationIgnored var prepareLaunch: LaunchPreparation = { PlainLaunch.prepare($0, $1, $2) }
  /// The window's live status: told about sessions added, seeded with the saved ones.
  @ObservationIgnored private var status: StatusStore?
  @ObservationIgnored var now: () -> Double = WallClock.milliseconds
  @ObservationIgnored private(set) var file: WorkspaceFile
  @ObservationIgnored private let disk: WorkspaceFileStore?
  @ObservationIgnored private let profile: String?
  /// The last save handed on; off the main actor, so a quit that waits on it does not wait on itself.
  @ObservationIgnored private var saving: Task<Void, Never>?
  @ObservationIgnored private var loading = false
  /// Each session's launch, prepared once per run of the app; its pane waits for it.
  private var requests: [String: HostSpawnRequest] = [:]
  @ObservationIgnored private var preparing: Set<String> = []

  /// The preview: PreviewData, nothing read or written.
  init(preview: ShellState) {
    isPreview = true
    shell = preview
    loaded = true
    file = WorkspaceImport.empty(now: 0)
    disk = nil
    profile = nil
  }

  /// The workspace in `profile`; empty until `load()`.
  init(profile: String) {
    isPreview = false
    self.profile = profile
    file = WorkspaceImport.empty(now: 0)
    shell = Self.shell(from: file)
    loaded = false
    disk = WorkspaceFileStore(path: (profile as NSString).appendingPathComponent(WorkspaceImport.workspaceName))
  }

  static func atLaunch() -> WorkspaceStore {
    AppProfile.preview
      ? WorkspaceStore(preview: ShellState.preview.prompted()) : WorkspaceStore(profile: AppProfile.dir)
  }

  /// Imports the Electron workspace on the first run, then reads the file and looks for the installed agents.
  func load() async {
    guard let disk, let profile, !loaded, !loading else { return }
    loading = true
    let source = AppProfile.electron
    let now = now()
    do {
      _ = try await Task.detached { try WorkspaceImport.run(profile: profile, sourceProfile: source, now: now) }.value
    } catch {
      print("[workspace] could not import the Electron workspace:", error)
    }
    let file = await disk.load() ?? WorkspaceImport.empty(now: now)
    for entry in file.newSessionAgent.entries { NewSessionMemory.agent[entry.key] = entry.value }
    set(file, save: false)
    loaded = true
    for session in file.sessions { track(session) }
    let notify = NotificationCenter.default
    notify.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        // The quit waits (a second at most) for the last save, still in its debounce.
        let pending = self?.saving
        let done = DispatchSemaphore(value: 0)
        Task.detached {
          await pending?.value
          await disk.flush()
          done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
      }
    }
    agents = await AgentDetection.detect()
  }

  /// Writes a pending save now.
  func flush() async {
    await saving?.value
    await disk?.flush()
  }

  // MARK: - Reading

  func session(_ id: String) -> PersistedSession? { file.sessions.first { $0.id == id } }

  func worktree(of id: String) -> PersistedWorktree? {
    session(id).flatMap { session in file.worktrees.first { $0.id == session.worktreeId } }
  }

  func project(of id: String) -> Project? {
    worktree(of: id).flatMap { worktree in file.projects.first { $0.id == worktree.projectId } }
  }

  /// Whether the session is a terminal (a CLI session) rather than a chat.
  func isCLI(_ id: String) -> Bool {
    isPreview ? shell.row(id)?.cli == true : session(id).map { !$0.gui } ?? false
  }

  /// What the session's terminal pane starts in the daemon (or attaches to) once `prepare` has made it; the preview's
  /// right away.
  func spawnRequest(_ id: String) -> HostSpawnRequest? {
    if isPreview {
      guard shell.row(id)?.cli == true else { return nil }
      return Terminals.spawnRequest(session: id, folder: shell.group(of: id)?.folder)
    }
    return requests[id]
  }

  /// Prepares the session's launch (its hooks included), once per run of the app.
  func prepare(_ id: String) async {
    guard !isPreview, requests[id] == nil, !preparing.contains(id), let session = session(id), !session.gui,
      let worktree = worktree(of: id)
    else { return }
    preparing.insert(id)
    defer { preparing.remove(id) }
    let launch = await prepareLaunch(session.kind, id, worktree.path)
    // Closed while it was being prepared.
    guard self.session(id) != nil, let program = launch.argv.first else { return }
    requests[id] = HostSpawnRequest(
      id: id, cwd: worktree.path, agent: session.kind.rawValue, command: program, args: Array(launch.argv.dropFirst()),
      env: launch.env.isEmpty ? nil : launch.env, baseEnv: ProcessInfo.processInfo.environment, cols: 80, rows: 24)
  }

  /// The session that shows first: the one saved as shown.
  var activeSession: String? { isPreview ? nil : file.activeSessionId }

  /// "项目 · 会话" for a notification.
  func noticeTitle(_ id: String) -> String {
    StatusRules.noticeTitle(session: session(id)?.title ?? id, project: project(of: id)?.name)
  }

  /// What 新建会话 is opened with: the projects, each with its main checkout's branch and its linked worktrees (no
  /// git is read yet: new worktrees wait for a later unit), and the agents found.
  func newSessionSource() -> NewSessionSource {
    let projects = file.projects.map { project in
      let worktrees = file.worktrees.filter { $0.projectId == project.id && $0.archived == nil }
      let main = worktrees.first { $0.isMain }
      let git = ProjectGitState(
        repo: !(main?.branch ?? "").isEmpty || worktrees.contains { !$0.isMain },
        currentBranch: main.flatMap { $0.branch.isEmpty ? nil : $0.branch },
        branches: worktrees.filter { !$0.isMain }.map { BranchState(name: $0.branch, worktreePath: $0.path) })
      return NewSessionSource.Project(id: project.id, name: project.name, git: git)
    }
    return NewSessionSource(
      projects: projects, agents: agents, newWorktrees: false, guiSessions: false, firstMessage: false)
  }

  // MARK: - Changes

  /// Adds the session 创建 asked for, in the project's main checkout or an existing worktree, and makes it the one
  /// shown. Returns its id; nil for what this unit cannot do yet (a new worktree) or a project that is gone.
  @discardableResult
  func create(_ request: NewSessionRequest) -> String? {
    guard !isPreview, let project = file.projects.first(where: { $0.id == request.project }) else { return nil }
    var json = file.json.object ?? JSONObject()
    var worktrees = json["worktrees"]?.array ?? []
    let worktreeId: String
    switch request.plan {
    case .current:
      if let main = file.worktrees.first(where: { $0.projectId == project.id && $0.isMain }) {
        worktreeId = main.id
      } else {
        // Branch stays empty until git is read (workspace-model.ts addProject).
        worktreeId = Self.makeId("w")
        worktrees.append(
          Self.object([
            ("id", .string(worktreeId)), ("projectId", .string(project.id)), ("branch", .string("")),
            ("path", .string(project.rootPath)), ("isMain", .bool(true)),
          ]))
      }
    case .existing(let path, let branch):
      if let known = file.worktrees.first(where: { $0.projectId == project.id && $0.path == path }) {
        worktreeId = known.id
      } else {
        worktreeId = Self.makeId("w")
        worktrees.append(
          Self.object([
            ("id", .string(worktreeId)), ("projectId", .string(project.id)), ("branch", .string(branch)),
            ("path", .string(path)), ("isMain", .bool(false)),
          ]))
      }
    case .worktree:
      return nil
    }
    let id = Self.makeId("s")
    let now = now()
    var sessions = json["sessions"]?.array ?? []
    sessions.append(
      Self.object([
        ("id", .string(id)), ("worktreeId", .string(worktreeId)), ("kind", .string(request.agent.rawValue)),
        ("title", .string(Self.defaultTitle(request.agent))), ("startedAt", .number(now)),
        ("lastActivityAt", .number(now)),
      ]))
    json["worktrees"] = .array(worktrees)
    json["sessions"] = .array(sessions)
    json["activeSessionId"] = .string(id)
    var tabs = json["worktreeTabs"]?.object ?? JSONObject()
    tabs[worktreeId] = .string(id)
    json["worktreeTabs"] = .object(tabs)
    var agents = json["newSessionAgent"]?.object ?? JSONObject()
    agents[project.id] = .string(request.agent.rawValue)
    json["newSessionAgent"] = .object(agents)
    guard let next = WorkspaceFile.sanitize(.object(json), now: now), next.sessions.contains(where: { $0.id == id })
    else { return nil }
    set(next)
    if let session = session(id) { track(session) }
    return id
  }

  /// Removes closed sessions from the workspace (their processes are Terminals' to end).
  func remove(_ ids: [String]) {
    guard !isPreview, file.sessions.contains(where: { ids.contains($0.id) }) else { return }
    var next = file
    next.sessions.removeAll { ids.contains($0.id) }
    // The sanitizer drops what pointed at them: tabs, panels, drafts, leaders, dispatch links.
    guard let clean = WorkspaceFile.sanitize(next.json, now: now()) else { return }
    for id in ids { requests[id] = nil }
    set(clean)
  }

  /// The session shown: saved as the active one and as its worktree's tab, so its row stands for the worktree.
  func noteShown(_ id: String) {
    guard !isPreview, let session = session(id),
      file.activeSessionId != id || file.worktreeTabs[session.worktreeId] != id
    else { return }
    var next = file
    next.activeSessionId = id
    next.worktreeTabs[session.worktreeId] = id
    set(next)
  }

  // MARK: - Internals

  private func set(_ next: WorkspaceFile, save: Bool = true) {
    file = next
    shell = Self.shell(from: next)
    guard save, let disk else { return }
    // One save after another, in order.
    let previous = saving
    saving = Task.detached {
      await previous?.value
      await disk.save(next)
    }
  }

  /// Starts tracking a session's live status the way it was saved: idle, its last reply as its line; an agent is not
  /// started until its terminal spawns (`launch`) or reattaches to the daemon's process (`reattached`).
  private func track(_ session: PersistedSession) {
    guard let status else { return }
    let state = SessionState(
      kind: session.kind, now: now(),
      options: SessionState.Options(
        lastActivityAt: session.lastActivityAt, phase: session.kind == .shell ? nil : .notStarted,
        lastReply: session.lastReply))
    status.track(session.id, state: state, fallback: session.lastReply ?? "")
  }

  /// The window's status store, made once, by the window (after the app has launched: it sets the Dock badge), and
  /// seeded with every saved session; the preview's tracks PreviewData.
  func makeStatus() -> StatusStore {
    if let status { return status }
    let status = isPreview ? StatusStore.preview(shell) : StatusStore()
    self.status = status
    guard !isPreview else { return status }
    status.noticeTitle = { [weak self] id in self?.noticeTitle(id) ?? id }
    for session in file.sessions { track(session) }
    return status
  }

  static func makeId(_ prefix: String) -> String { "\(prefix)-\(UUID().uuidString.lowercased().prefix(8))" }

  /// A new session's title: the agent's name, 终端 for a shell (workspace-model.ts DEFAULT_SESSION_TITLE).
  static func defaultTitle(_ kind: AgentKind) -> String {
    kind.agent?.spec.label ?? String(localized: "终端")
  }

  private static func object(_ entries: [(String, OrderedJSON)]) -> OrderedJSON { .object(JSONObject(entries)) }

  /// The window's view of a workspace: per project, a row for each worktree with sessions (its saved tab, else its
  /// first session), main checkout first; archived worktrees are left out. Live status comes from the StatusStore.
  static func shell(from file: WorkspaceFile) -> ShellState {
    var groups: [ProjectGroupState] = []
    var worktreeStates: [WorktreeState] = []
    var board: [BoardTileState] = []
    for project in file.projects {
      let worktrees = file.worktrees.filter { $0.projectId == project.id && $0.archived == nil }
      var rows: [SessionRowState] = []
      for worktree in worktrees.filter(\.isMain) + worktrees.filter({ !$0.isMain }) {
        let sessions = file.sessions.filter { $0.worktreeId == worktree.id }
        guard let first = sessions.first else { continue }
        let current = file.worktreeTabs[worktree.id].flatMap { id in sessions.first { $0.id == id } } ?? first
        rows.append(
          SessionRowState(
            id: current.id, title: current.title, agent: AgentMarkKind(current.kind), status: .idle,
            action: current.lastReply ?? "", time: "", cli: !current.gui))
        worktreeStates.append(
          WorktreeState(
            tabs: sessions.map { SessionTabState(id: $0.id, title: $0.title, status: .idle) },
            gitStep: GitStepState(title: "提交", symbol: "checkmark")))
        let place = worktree.branch.isEmpty ? project.name : "\(project.name) · \(worktree.branch)"
        board += sessions.map {
          BoardTileState(
            id: $0.id, title: $0.title, agent: AgentMarkKind($0.kind), status: .idle, action: $0.lastReply ?? "",
            meta: place)
        }
      }
      groups.append(ProjectGroupState(id: project.id, name: project.name, folder: project.rootPath, rows: rows))
    }
    return ShellState(groups: groups, worktrees: worktreeStates, board: board, usage: nil)
  }
}

extension BoardTileState {
  /// The card with the session's live status and line.
  @MainActor
  func live(_ live: SessionLive) -> BoardTileState {
    BoardTileState(id: id, title: title, agent: agent, status: live.glyph, action: live.action, meta: meta)
  }
}
