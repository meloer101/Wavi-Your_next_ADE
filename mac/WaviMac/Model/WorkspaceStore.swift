// The user's workspace as the window shows it (PRD F1–F4, §6.21): projects, worktrees and CLI sessions from the app's
// own workspace.json (WaviCore's WorkspaceFileStore), imported once from the Electron app on the first run
// (WorkspaceImport). The views read `shell`, a ShellState built from the file: one sidebar row per worktree with
// sessions, whose sessions are its tabs (v1.296), the overview's cards, ⌘K's entries. The sidebar's list reads
// `sidebar`, the same without the shown tabs, and each row its own worktree's shown tab (`shownRow`). New sessions are
// added here and started in the pty daemon by their terminal pane; a closed one is removed (killing its process is
// Terminals'). With `-WaviPreview` (Debug builds) the store holds PreviewData instead and writes nothing.
import AppKit
import Foundation
import Observation
import WaviCore
import WaviKit

/// What starts a CLI session in the pty daemon: the argument vector (`argv[0]` is the program) and variables added to
/// the session's environment. The single seam for launch preparation (AgentHooks puts the hooks in through it).
/// `options`: what the session's creator asked for besides (`create(_:launch:)`: a dispatched child's brief, model).
typealias LaunchPreparation =
  @MainActor (_ agent: AgentKind, _ sessionId: String, _ cwd: String, _ options: AgentLaunchOptions) async -> (
    argv: [String], env: [String: String]
  )

/// The launch without hooks: the agent inside the user's login shell, which stays once the agent exits (PRD §6.2).
enum PlainLaunch {
  static var loginShell: String {
    AppEnvironment.current()["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
  }

  static func prepare(
    _ agent: AgentKind, _ sessionId: String, _ cwd: String, options: AgentLaunchOptions = AgentLaunchOptions()
  ) -> (argv: [String], env: [String: String]) {
    let shell = loginShell
    // realpath(3), as Electron's `realpathSync`: an agent reads its own folder that way (Codex's trust, /private/var).
    let realCwd = FileSystem.realOrSelf(cwd)
    let args = (try? AgentLaunch.shellArgs(agent, realCwd: realCwd, shell: shell, options: options)) ?? ["-l"]
    return ([shell] + args, [:])
  }
}

@MainActor
@Observable
final class WorkspaceStore {
  /// What the window draws: each worktree's row is its shown tab, so a switch that shows another tab publishes it.
  private(set) var shell: ShellState
  /// `shell` without the shown tabs, what the sidebar's list is built from: a row per worktree (its first tab, with
  /// every tab as a member), unchanged by a session switch (ROADMAP P14).
  private(set) var sidebar: ShellState
  /// The workspace has been read (always true for the preview).
  private(set) var loaded: Bool
  /// The agent CLIs found on the login shell's PATH; Claude Code and Codex are listed either way.
  private(set) var agents = AgentAvailability()
  /// The agents have been looked for (the welcome page's install block waits for it, empty-main.ts needsAgentInstall).
  private(set) var agentsKnown = false
  let isPreview: Bool

  /// How a CLI session is started; replaced by the launch with hooks.
  @ObservationIgnored var prepareLaunch: LaunchPreparation = { PlainLaunch.prepare($0, $1, $2, options: $3) }
  /// What `create(_:launch:)` was asked to start a session with (Electron's `setLaunch`): its first message, model,
  /// 权限; used by its first launch in this run of the app.
  @ObservationIgnored private(set) var launchOptions: [String: AgentLaunchOptions] = [:]
  /// `.tr/settings.toml` scripts and the worktrees' TR_PORT blocks (PRD F4 · 脚本与端口): WaviMacApp's one service;
  /// nil for the preview.
  @ObservationIgnored var repoScripts: RepoScriptsService?
  /// Why sessions' terminals are not running (Terminals'): a worktree that could not be made, a missing folder.
  @ObservationIgnored var launchIssues: LaunchIssues?
  /// The window's live status: told about sessions added, seeded with the saved ones.
  @ObservationIgnored private var status: StatusStore?
  @ObservationIgnored var now: () -> Double = WallClock.milliseconds
  /// The workspace as saved. Reading it observes `revision`, so a view or watcher that reads any of it runs again when
  /// it changes, except for the saved copy of the window state a session switch writes (`WorkspaceFile.sameExceptShown`):
  /// the main window's session and panes (`activeSessionId`, `split`: tree and sizes), each worktree's tab
  /// (`worktreeTabs`) and every secondary window (`windows`: which there are, their sessions, panes, projects, frames,
  /// full screen, sidebar folds). What depends on those reads the live state instead: the windows' PaneLayout and
  /// AppWindows, and `shell`, which draws the worktrees' tabs (ROADMAP P14).
  var file: WorkspaceFile {
    _ = revision
    return stored
  }
  @ObservationIgnored private var stored: WorkspaceFile
  /// Bumped when the workspace changes in more than its saved window state (`file`).
  private(set) var revision = 0
  /// Told the sessions that stopped being their project's leader (closed by any path, or replaced), so what Wavi
  /// kept about them goes (dispatch/bridge.ts's `leaderSessions` subscription).
  @ObservationIgnored var leadersGone: (Set<String>) -> Void = { _ in }
  @ObservationIgnored private let disk: WorkspaceFileStore?
  @ObservationIgnored private let profile: String?
  /// The last save handed on; off the main actor, so a quit that waits on it does not wait on itself.
  @ObservationIgnored private var saving: Task<Void, Never>?
  @ObservationIgnored private var loading = false
  /// Each session's launch, prepared once per run of the app; its pane waits for it.
  private var requests: [String: HostSpawnRequest] = [:]
  @ObservationIgnored private var preparing: Set<String> = []
  /// Sessions whose worktree is being made, or could not be: their terminal must not start (creation.ts's `held`).
  /// Not saved.
  @ObservationIgnored private var held: Set<String> = []
  /// New worktrees `create(_:launch:holdWorktree:)` has not started making yet (`makeHeldWorktree`), by session.
  @ObservationIgnored private var unmade: [String: JSONValue] = [:]
  /// Each worktree's shown tab (`worktreeTabs`), observed one worktree at a time (`shownRow`); made as the rows read
  /// them, updated by `set`.
  @ObservationIgnored private var shownTabs: [String: ShownTab] = [:]

  /// The preview: PreviewData, nothing read or written.
  init(preview: ShellState) {
    isPreview = true
    shell = preview
    sidebar = preview
    loaded = true
    stored = WorkspaceImport.empty(now: 0)
    disk = nil
    profile = nil
  }

  /// The workspace in `profile`; empty until `load()`.
  init(profile: String) {
    isPreview = false
    self.profile = profile
    stored = WorkspaceImport.empty(now: 0)
    let model = Self.sidebar(from: stored)
    sidebar = model
    shell = model
    loaded = false
    disk = WorkspaceFileStore(path: (profile as NSString).appendingPathComponent(WorkspaceImport.workspaceName))
  }

  static func atLaunch() -> WorkspaceStore {
    #if DEBUG
      // `-WaviWelcome empty`: the preview of a first launch, no project and no agent found (Figma 139N).
      if AppProfile.preview, UserDefaults.standard.string(forKey: "WaviWelcome") == "empty" {
        let store = WorkspaceStore(preview: ShellState(groups: [], worktrees: [], board: []))
        store.agentsKnown = true
        return store
      }
    #endif
    return AppProfile.preview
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
    for entry in file.newSessionWorkdir.entries { NewSessionMemory.workdir[entry.key] = entry.value }
    for entry in file.newSessionAgent.entries { NewSessionMemory.agent[entry.key] = entry.value }
    for entry in file.newSessionUi.entries { NewSessionMemory.ui[entry.key] = entry.value }
    set(file, save: false)
    loaded = true
    for session in file.sessions { track(session) }
    let notify = NotificationCenter.default
    notify.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        // The setup and capture scripts stop with the app (repo-scripts.ts `cancelAllCapturedScripts` on before-quit).
        self?.repoScripts?.runs.cancelAll()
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
    agentsKnown = true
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

  /// A project's worktrees with sessions, main checkout first, archived ones left out (as the sidebar lists them):
  /// each one's sessions, the tab shown last first. That tab is the worktree's sidebar row (`shell`, observed), not
  /// `file.worktreeTabs`, which a switch in another window changes without a change of `file` (`revision`).
  func worktreeSessions(_ projectId: String) -> [WorktreeSessions] {
    let worktrees = file.worktrees.filter { $0.projectId == projectId && $0.archived == nil }
    let rows = Set(shell.groups.flatMap { $0.rows.map(\.id) })
    return (worktrees.filter(\.isMain) + worktrees.filter { !$0.isMain }).compactMap { worktree in
      var ids = file.sessions.filter { $0.worktreeId == worktree.id }.map(\.id)
      guard !ids.isEmpty else { return nil }
      if let at = ids.firstIndex(where: rows.contains) {
        ids.insert(ids.remove(at: at), at: 0)
      }
      return WorktreeSessions(path: worktree.path, branch: worktree.branch, isMain: worktree.isMain, sessions: ids)
    }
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

  /// What a held session (the daemon kept it across the relaunch) attaches with before its launch is prepared: only its
  /// id and folder count for an attach, and preparing an agent's launch (its hooks probe) took a second.
  func attachRequest(_ id: String) -> HostSpawnRequest? {
    guard !isPreview, let session = session(id), !session.gui, let worktree = worktree(of: id) else { return nil }
    return HostSpawnRequest(
      id: id, cwd: worktree.path, agent: session.kind.rawValue, baseEnv: AppEnvironment.current(), cols: 80, rows: 24)
  }

  /// Prepares the session's launch (its hooks included), once per run of the app; not while it has a launch issue
  /// (重新启动 clears it). An agent whose folder is gone is not started (src/main/pty/index.ts `assertCwdExists`).
  /// True when it gave up with no launch made (a launch issue, the session or its folder gone, no run script); false
  /// when it made one, or another preparation or the worktree's creation will.
  @discardableResult
  func prepare(_ id: String) async -> Bool {
    guard !isPreview, requests[id] == nil, !preparing.contains(id), !held.contains(id) else { return false }
    guard launchIssues?.issues[id] == nil, let session = session(id), !session.gui, let worktree = worktree(of: id)
    else { return true }
    if session.kind != .shell, !FileManager.default.fileExists(atPath: worktree.path) {
      launchIssues?.report(id, .cwdMissing(worktree.path))
      return true
    }
    preparing.insert(id)
    defer { preparing.remove(id) }
    // Every start but a new session's first goes on with the saved conversation (session-start-plan.ts `planStart`
    // with `resume`; its first message and effort are dropped then): a relaunch, a reboot, 重新启动, 全部恢复.
    var options = launchOptions[id] ?? AgentLaunchOptions()
    if let saved = session.agentSessionId { options.resumeAgentSessionId = saved }
    // A CLI without hooks never reports an id: once started, it continues its folder's latest conversation next time.
    if case .agent(let agent) = session.kind, agent.spec.status != .hooks, agent.spec.continueLatest != nil {
      updateSession(id) { $0.agentSessionId = AgentLaunch.continueLatest }
    }
    // The Run button's terminal runs the worktree's `run` script, only when started from it (ScriptRuns).
    if session.runScript {
      guard let run = await ScriptRuns.shared.runLaunch(id, cwd: worktree.path), self.session(id) != nil else {
        return true
      }
      requests[id] = HostSpawnRequest(
        id: id, cwd: worktree.path, agent: session.kind.rawValue, command: run.argv[0],
        args: Array(run.argv.dropFirst()),
        env: run.env.isEmpty ? nil : run.env, baseEnv: AppEnvironment.current(), cols: 80, rows: 24)
      ScriptRuns.shared.runStarted(id)
      return false
    }
    // A new worktree's first launch runs the repository's setup script first (PRD F4); it counts as started once the
    // request is made.
    let setup = await ScriptRuns.shared.setupBefore(id, cwd: worktree.path)
    if let setup { options.before = setup }
    let launch = await prepareLaunch(session.kind, id, worktree.path, options)
    let env = launch.env.merging(await portEnv(worktree.path)) { $1 }
    // Closed while it was being prepared.
    guard self.session(id) != nil, let program = launch.argv.first else { return true }
    requests[id] = HostSpawnRequest(
      id: id, cwd: worktree.path, agent: session.kind.rawValue, command: program, args: Array(launch.argv.dropFirst()),
      env: env.isEmpty ? nil : env, baseEnv: AppEnvironment.current(), cols: 80, rows: 24)
    if setup != nil { ScriptRuns.shared.setupStarted(id) }
    return false
  }

  /// What every terminal started in `cwd` gets on top of its launch (src/main/pty/index.ts `spawnSession`): TR_PORT,
  /// the first port of the block of the folder's real path. Nothing when the folder cannot be resolved or every block
  /// is taken (the terminal then starts without it), and nothing in the preview.
  func portEnv(_ cwd: String) async -> [String: String] {
    guard let repoScripts, let real = try? FileSystem.realPath(cwd) else { return [:] }
    // 设置 · Worktree's 起始端口 (`ports.base` in settings.json, Electron's `getSettings().ports.base`).
    let base = await SettingsFile.shared.store.settings().portBase
    guard let port = await repoScripts.portFor(real, base: base) else { return [:] }
    return ["TR_PORT": OrderedJSON.number(port).stringify()]
  }

  /// The daemon refused to start the session: its launch is dropped, so no pane starts it again by itself (a remount,
  /// another window); only 重新启动 does (session-terminal.ts: a refused spawn leaves the terminal exited).
  func spawnRefused(_ id: String) { requests[id] = nil }

  /// 重新启动 on the launch-issue bar: the issue is cleared and the launch prepared again, so its pane spawns it.
  func restart(_ id: String) async {
    requests[id] = nil
    launchIssues?.clear(id)
    await prepare(id)
  }

  /// The session that shows first: the one saved as shown.
  var activeSession: String? { isPreview ? nil : file.activeSessionId }

  /// "项目 · 会话" for a notification.
  func noticeTitle(_ id: String) -> String {
    StatusRules.noticeTitle(session: session(id)?.title ?? id, project: project(of: id)?.name)
  }

  /// What 新建会话 is opened with: the projects, whose git state the sheet reads when it shows one (`newSessionGit`),
  /// the agents found, and the worktree folder it opens on (`Overlays.newSessionWorktree`) when that is the
  /// workspace's.
  func newSessionSource(worktree path: String? = nil) -> NewSessionSource {
    var source = NewSessionSource(
      projects: file.projects.map { NewSessionSource.Project(id: $0.id, name: $0.name, git: nil) }, agents: agents,
      guiSessions: false)
    if let path, let worktree = file.worktrees.first(where: { $0.path == path && $0.archived == nil }) {
      source.worktree = PresetWorktree(
        projectID: worktree.projectId, path: worktree.path, branch: worktree.branch, isMain: worktree.isMain)
    }
    source.readGit = { [weak self] id in await self?.newSessionGit(id) ?? .unreadableState }
    return source
  }

  /// A project's branches, worktrees, default base and branch prefix as WaviCore reads them, off the main actor; a
  /// project root git cannot be read in gets only 当前目录 (NewSessionSheet.tsx's `'error'`).
  func newSessionGit(_ projectID: String) async -> ProjectGitState {
    guard let root = file.projects.first(where: { $0.id == projectID })?.rootPath else { return .unreadableState }
    let service = worktreeService()
    // The fetch before a new worktree starts now, while the user chooses (PRD v1.349).
    service.prefetch(root)
    do {
      let info = try await Task.detached { try await service.newSessionInfo(.string(root)) }.value
      return ProjectGitState(info)
    } catch {
      return .unreadableState
    }
  }

  /// WaviCore's worktree creation, accepting only the workspace's project roots as they are now.
  private func worktreeService() -> WorktreeCreateService {
    let roots = Set(file.projects.map(\.rootPath))
    // `hasSetupScript` is RepoScriptsService's: the sheet's 准备 names the setup script when the main checkout has one.
    return WorktreeCreateService(runner: GitRunner(lang: status?.lang ?? .zh), isProjectRoot: { roots.contains($0) })
  }

  // MARK: - Changes

  /// Adds the session 创建 asked for, in the project's main checkout, an existing worktree or a new one, and makes it
  /// the one shown. A new worktree is added at once with the session and made in the background (creation.ts
  /// `runCreatePlan`): the session's terminal starts once the folder exists; a failure is shown on the session. Returns
  /// its id; nil for a project that is gone. `holdWorktree`: the new worktree is made only by `makeHeldWorktree`
  /// (a card's leader is bound to its card first, task-deliver.ts `handCardToLeader`).
  @discardableResult
  func create(_ request: NewSessionRequest, launch: AgentLaunchOptions? = nil, holdWorktree: Bool = false) -> String? {
    guard !isPreview, let project = file.projects.first(where: { $0.id == request.project }) else { return nil }
    var json = file.json.object ?? JSONObject()
    var worktrees = json["worktrees"]?.array ?? []
    let worktreeId: String
    var make: JSONValue?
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
    case .worktree(let path, let branch, let base, let folder, let prepare):
      if let known = file.worktrees.first(where: { $0.projectId == project.id && $0.path == path }) {
        worktreeId = known.id
      } else {
        worktreeId = Self.makeId("w")
        worktrees.append(
          Self.object([
            ("id", .string(worktreeId)), ("projectId", .string(project.id)), ("branch", .string(branch)),
            ("path", .string(path)), ("isMain", .bool(false)), ("baseBranch", .string(base)),
          ]))
      }
      var fields: [String: JSONValue] = [
        "root": .string(project.rootPath), "branch": .string(branch), "base": .string(base),
        "folder": .string(folder), "prepare": .bool(prepare),
      ]
      // 交给 agent on a PR: the branch starts at the fetched head; `base` stays what it merges into.
      if let startAt = request.startAt { fields["startAt"] = .string(startAt) }
      make = .object(fields)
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
    // The sheet has already noted the 工作目录 it remembers (none for a folder that is not a repository).
    if let workdir = NewSessionMemory.workdir[project.id] {
      var workdirs = json["newSessionWorkdir"]?.object ?? JSONObject()
      workdirs[project.id] = .string(workdir.rawValue)
      json["newSessionWorkdir"] = .object(workdirs)
    }
    // Likewise the 界面 (none when the agent forced it, or for a session the sheet did not make).
    if let ui = NewSessionMemory.ui[project.id] {
      var uis = json["newSessionUi"]?.object ?? JSONObject()
      uis[project.id] = .string(ui.rawValue)
      json["newSessionUi"] = .object(uis)
    }
    guard let next = WorkspaceFile.sanitize(.object(json), now: now, migrateMain: false),
      next.sessions.contains(where: { $0.id == id })
    else { return nil }
    if make != nil { held.insert(id) }
    if let launch { launchOptions[id] = launch }
    set(next)
    if let session = session(id) { track(session) }
    if let make {
      if holdWorktree { unmade[id] = make } else { Task { await makeWorktree(id, make) } }
    }
    return id
  }

  /// The Run button's terminal for a worktree (workspace-model.ts `addRunSession`): a plain terminal session titled
  /// `run`, shown; nil when the worktree is gone. Its script starts only from the Run button (ScriptRuns).
  func addRunSession(_ worktreeId: String) -> String? {
    guard !isPreview, file.worktrees.contains(where: { $0.id == worktreeId }) else { return nil }
    var json = file.json.object ?? JSONObject()
    let id = Self.makeId("s")
    let now = now()
    json["sessions"] = .array(
      (json["sessions"]?.array ?? []) + [
        Self.object([
          ("id", .string(id)), ("worktreeId", .string(worktreeId)), ("kind", .string(AgentKind.shell.rawValue)),
          ("title", .string("run")), ("startedAt", .number(now)), ("lastActivityAt", .number(now)),
          ("script", .string("run")),
        ])
      ])
    json["activeSessionId"] = .string(id)
    var tabs = json["worktreeTabs"]?.object ?? JSONObject()
    tabs[worktreeId] = .string(id)
    json["worktreeTabs"] = .object(tabs)
    guard let next = WorkspaceFile.sanitize(.object(json), now: now, migrateMain: false),
      next.sessions.contains(where: { $0.id == id })
    else { return nil }
    set(next)
    if let session = session(id) { track(session) }
    return id
  }

  /// Makes the worktree `create(…, holdWorktree: true)` left unmade; nothing for any other session.
  func makeHeldWorktree(_ id: String) {
    guard let make = unmade.removeValue(forKey: id) else { return }
    Task { await makeWorktree(id, make) }
  }

  /// Makes the worktree a just-added session waits for (creation.ts `createWorktreeFor`), off the main actor, then lets
  /// its pane start it there; a failure is reported on the session itself: error, with why as its line.
  private func makeWorktree(_ id: String, _ raw: JSONValue) async {
    let service = worktreeService()
    let failure: String?
    var notes: [WorktreeCreateNote] = []
    do {
      switch try await Task.detached(operation: { try await service.createWorktree(raw) }).value {
      case .created(_, let made):
        failure = nil
        notes = made
      case .refused(let reason, let message): failure = worktreeFailureText(reason, message: message)
      }
    } catch {
      failure = worktreeFailureText(nil, message: String(describing: error))
    }
    guard let session = session(id) else {
      held.remove(id)
      return
    }
    guard let failure else {
      // Made, though not all of it (a failed fetch, an unsaved base): said on the session's bar, the launch goes on.
      if let line = LaunchIssues.noteLine(notes, base: raw["base"]?.string ?? "") {
        launchIssues?.note(id, line)
      }
      // 准备 covers the setup script too (creation.ts `createWorktreeFor`): approved before the terminal starts. The
      // folder's scripts are read again either way, now that it exists (the Run button).
      if let path = worktree(of: id)?.path {
        if case .object(let make) = raw, make["prepare"] == .bool(true) {
          await ScriptRuns.shared.prepareSetup(id, worktreePath: path)
        } else {
          ScriptRuns.shared.refresh(path)
        }
      }
      held.remove(id)
      await prepare(id)
      return
    }
    launchIssues?.report(id, .worktreeFailed(failure))
    let now = now()
    status?.track(
      id,
      state: SessionState(
        kind: session.kind, now: now,
        options: SessionState.Options(
          status: .error, currentAction: failure, lastActivityAt: now,
          phase: session.kind == .shell ? nil : .exited)),
      fallback: failure)
  }

  /// Removes closed sessions from the workspace (their processes are Terminals' to end).
  func remove(_ ids: [String]) {
    guard !isPreview, file.sessions.contains(where: { ids.contains($0.id) }) else { return }
    var next = file
    next.sessions.removeAll { ids.contains($0.id) }
    // A worktree whose last session closed disappears from the sidebar, so its pin goes with it (PRD v1.378).
    next.pinnedWorktrees.removeAll { id in !next.sessions.contains { $0.worktreeId == id } }
    // The sanitizer drops what pointed at them: tabs, panels, drafts, leaders, dispatch links.
    guard let clean = WorkspaceFile.sanitize(next.json, now: now(), migrateMain: false) else { return }
    for id in ids {
      requests[id] = nil
      held.remove(id)
      unmade[id] = nil
      launchIssues?.clear(id)
      ScriptRuns.shared.closed(id)
    }
    set(clean)
  }

  /// Drops the records of removed worktrees (never the main checkout's) with their sessions (workspace-model.ts
  /// `forgetWorktrees`); their processes are the caller's to end.
  func forgetWorktrees(_ ids: [String]) {
    let gone = Set(file.worktrees.filter { ids.contains($0.id) && !$0.isMain }.map(\.id))
    guard !isPreview, !gone.isEmpty else { return }
    var next = file
    let sessions = Set(next.sessions.filter { gone.contains($0.worktreeId) }.map(\.id))
    next.sessions.removeAll { sessions.contains($0.id) }
    next.worktrees.removeAll { gone.contains($0.id) }
    guard let clean = WorkspaceFile.sanitize(next.json, now: now(), migrateMain: false) else { return }
    for id in sessions {
      requests[id] = nil
      held.remove(id)
      unmade[id] = nil
    }
    set(clean)
  }

  /// Records whose branch git now reports differently (workspace-model.ts `syncWorktreeBranches`), by worktree id.
  func syncWorktreeBranches(_ branches: [String: String]) {
    guard !isPreview,
      file.worktrees.contains(where: { record in branches[record.id].map { $0 != record.branch } ?? false })
    else { return }
    var next = file
    for index in next.worktrees.indices {
      if let branch = branches[next.worktrees[index].id] { next.worktrees[index].branch = branch }
    }
    set(next)
  }

  /// The sidebar's grouping and its folded sections (workspace.ts `sidebarGroupBy`, `collapsedProjectIds`,
  /// `collapsedStatusGroups`); section ids as SidebarSection's.
  func noteSidebar(groupByStatus: Bool, collapsed: Set<String>) {
    guard !isPreview else { return }
    var next = file
    next.sidebarGroupByStatus = groupByStatus
    next.collapsedProjectIds = file.projects.map(\.id).filter(collapsed.contains)
    next.collapsedStatusGroups = WaviKit.SessionStatus.allCases.filter { collapsed.contains("status:" + $0.rawValue) }
    next.pinnedCollapsed = collapsed.contains(SidebarSection.pinnedId)
    set(next)
  }

  /// Folds or unfolds the pinned group (PRD v1.378); the sidebar's grouping saves it with `noteSidebar`.
  func setPinnedCollapsed(_ collapsed: Bool) {
    guard !isPreview, file.pinnedCollapsed != collapsed else { return }
    var next = file
    next.pinnedCollapsed = collapsed
    set(next)
  }

  /// Opens or folds a worktree row's members (`toggleWorktreeGroups`): open when any of its tabs is, so folding drops
  /// every tab; opening adds the row's own id.
  func toggleGroup(owner: String, tabs: [String]) {
    guard !isPreview else { return }
    var next = file
    let open = Set(file.expandedGroups)
    next.expandedGroups =
      tabs.contains(where: open.contains)
      ? file.expandedGroups.filter { !tabs.contains($0) } : file.expandedGroups + [owner]
    set(next)
  }

  /// Opens the groups of `ids` (a selected session's dispatchers, workspace.ts `expandGroups`).
  func expandGroups(_ ids: [String]) {
    let add = ids.filter { !file.expandedGroups.contains($0) }
    guard !isPreview, !add.isEmpty else { return }
    var next = file
    next.expandedGroups += add
    set(next)
  }

  /// The sidebar's saved grouping and folds, as section ids.
  var savedSidebar: (groupByStatus: Bool, collapsed: Set<String>) {
    var collapsed = Set(file.collapsedProjectIds + file.collapsedStatusGroups.map { "status:" + $0.rawValue })
    if file.pinnedCollapsed { collapsed.insert(SidebarSection.pinnedId) }
    return (file.sidebarGroupByStatus, collapsed)
  }

  /// Every session of a project, in list order.
  func sessionIds(ofProject id: String) -> [String] {
    let worktrees = Set(file.worktrees.filter { $0.projectId == id }.map(\.id))
    return file.sessions.filter { worktrees.contains($0.worktreeId) }.map(\.id)
  }

  /// Drops a project with its worktrees and sessions (workspace-model.ts `removeProject`); its sessions' processes are
  /// the caller's to end first.
  func removeProject(_ id: String) {
    guard !isPreview, file.projects.contains(where: { $0.id == id }) else { return }
    var next = file
    let worktrees = Set(next.worktrees.filter { $0.projectId == id }.map(\.id))
    let sessions = Set(next.sessions.filter { worktrees.contains($0.worktreeId) }.map(\.id))
    next.projects.removeAll { $0.id == id }
    next.worktrees.removeAll { worktrees.contains($0.id) }
    next.sessions.removeAll { sessions.contains($0.id) }
    guard let clean = WorkspaceFile.sanitize(next.json, now: now(), migrateMain: false) else { return }
    for session in sessions {
      requests[session] = nil
      held.remove(session)
      unmade[session] = nil
    }
    set(clean)
  }

  /// The session shown: saved as its worktree's tab, so its row stands for the worktree, and in the main window
  /// (`main`) as the active one.
  func noteShown(_ id: String, main: Bool = true) {
    guard !isPreview, let session = session(id),
      (main && file.activeSessionId != id) || file.worktreeTabs[session.worktreeId] != id
    else { return }
    var next = file
    if main { next.activeSessionId = id }
    next.worktreeTabs[session.worktreeId] = id
    set(next)
  }

  /// The right panel's view per session and the one ⇧⌘B opens (workspace.ts `rightPanelBySession`,
  /// `lastRightPanel`), raw `PersistedRightPanel` values; `rightPanel` is the active session's, for older builds.
  func noteRightPanels(_ bySession: [String: String], last: String) {
    guard !isPreview else { return }
    var next = file
    next.rightPanelBySession = JSRecord()
    for session in file.sessions {
      if let view = bySession[session.id].flatMap(PersistedRightPanel.init) {
        next.rightPanelBySession[session.id] = view
      }
    }
    next.lastRightPanel = PersistedRightPanel(rawValue: last)
    next.rightPanel = file.activeSessionId.flatMap { next.rightPanelBySession[$0] }
    guard
      next.rightPanelBySession != file.rightPanelBySession || next.lastRightPanel != file.lastRightPanel
        || next.rightPanel != file.rightPanel
    else { return }
    set(next)
  }

  // MARK: - Archive (PRD F15)

  /// Marks worktree records archived (never the main checkout; workspace-model.ts `archiveWorktrees`): their sessions
  /// stay for the restore but leave every list, and the active session moves to the first one still listed. Returns
  /// the active session after.
  @discardableResult
  func archiveWorktrees(_ ids: [String], archive: String, at: Double, commit: String) -> String? {
    let marked = Set(file.worktrees.filter { ids.contains($0.id) && !$0.isMain }.map(\.id))
    guard !isPreview, !marked.isEmpty else { return file.activeSessionId }
    var json = file.json.object ?? JSONObject()
    let marker = Self.object([("id", .string(archive)), ("at", .number(at)), ("commit", .string(commit))])
    json["worktrees"] = .array(
      (json["worktrees"]?.array ?? []).map { worktree in
        guard var object = worktree.object, let id = object["id"]?.string, marked.contains(id) else { return worktree }
        object["archived"] = marker
        return .object(object)
      })
    let hidden = marked.union(file.worktrees.filter { $0.archived != nil }.map(\.id))
    if let active = file.sessions.first(where: { $0.id == file.activeSessionId }), hidden.contains(active.worktreeId) {
      json["activeSessionId"] = file.sessions.first { !hidden.contains($0.worktreeId) }.map { .string($0.id) } ?? .null
    }
    guard let next = WorkspaceFile.sanitize(.object(json), now: now(), migrateMain: false) else {
      return file.activeSessionId
    }
    for session in file.sessions where marked.contains(session.worktreeId) {
      requests[session.id] = nil
      held.remove(session.id)
      launchIssues?.clear(session.id)
    }
    set(next)
    return next.activeSessionId
  }

  /// Brings archived worktree records back (workspace-model.ts `unarchiveWorktrees`): their sessions come back as
  /// saved, agents not started, so the first view resumes them. Returns their first session, which becomes the window's
  /// session unless `activate` is false (the phone's 恢复 leaves the Mac's selection alone).
  @discardableResult
  func unarchiveWorktrees(_ ids: [String], activate: Bool = true) -> String? {
    guard !isPreview else { return nil }
    var next = file
    var back = Set<String>()
    for index in next.worktrees.indices
    where ids.contains(next.worktrees[index].id) && next.worktrees[index].archived != nil {
      next.worktrees[index].archived = nil
      back.insert(next.worktrees[index].id)
    }
    guard !back.isEmpty else { return nil }
    let first = next.sessions.first { back.contains($0.worktreeId) }
    if activate, let first { next.activeSessionId = first.id }
    set(next)
    for session in next.sessions where back.contains(session.worktreeId) { track(session) }
    return first?.id
  }

  // MARK: - Split and projects (PRD F20, F18)

  /// Every window's panes, saved for the next launch (workspace.ts's snapshot, window-layout.ts `serializeWindows`):
  /// the main window's split (without its picker) and session with the keyboard as `split` / `activeSessionId` (none
  /// when its last pane moved to another window), the secondary windows as `windows`.
  func noteWindows(main view: PaneView, windows: [PersistedWindow]) {
    let split = SplitNode.persisted(view.split)
    let active = view.activeSessionId.flatMap { session($0) != nil ? $0 : nil }
    guard !isPreview, file.split != split || file.activeSessionId != active || file.windows != windows else { return }
    var next = file
    next.split = split
    next.activeSessionId = active
    next.windows = windows
    set(next)
  }

  /// A folder added as a project with its main checkout (workspace-model.ts `addProject`; the colour is the next free
  /// one, given by sanitize). The project's id; an existing project's when the folder is already one.
  func addProject(_ path: String) -> String? {
    guard !isPreview else { return nil }
    if let known = file.projects.first(where: { $0.rootPath == path }) { return known.id }
    var json = file.json.object ?? JSONObject()
    let id = Self.makeId("p")
    json["projects"] = .array(
      (json["projects"]?.array ?? []) + [
        Self.object([
          ("id", .string(id)), ("name", .string((path as NSString).lastPathComponent)), ("rootPath", .string(path)),
        ])
      ])
    // Branch stays empty until git is read (syncWorktreeBranches).
    json["worktrees"] = .array(
      (json["worktrees"]?.array ?? []) + [
        Self.object([
          ("id", .string(Self.makeId("w"))), ("projectId", .string(id)), ("branch", .string("")),
          ("path", .string(path)), ("isMain", .bool(true)),
        ])
      ])
    guard let next = WorkspaceFile.sanitize(.object(json), now: now(), migrateMain: false),
      next.projects.contains(where: { $0.id == id })
    else { return nil }
    set(next)
    return id
  }

  /// The project's session that was active last (session-actions.ts `openProjectPath`).
  func latestSession(of projectId: String) -> String? {
    let worktrees = Set(file.worktrees.filter { $0.projectId == projectId }.map(\.id))
    return file.sessions.filter { worktrees.contains($0.worktreeId) }.max { $0.lastActivityAt < $1.lastActivityAt }?.id
  }

  // MARK: - GUI sessions (PRD F23)

  /// 创建 with 界面 GUI: the session `create` adds, saved as a GUI session (`ui: "gui"`, workspace-model.ts
  /// `addSession`); its agent is started by GuiSessions once the session is shown.
  @discardableResult
  func createGui(_ request: NewSessionRequest, launch: AgentLaunchOptions? = nil) -> String? {
    guard let id = create(request, launch: launch) else { return nil }
    var next = file
    guard let at = next.sessions.firstIndex(where: { $0.id == id }), next.sessions[at].kind != .shell else { return id }
    next.sessions[at].gui = true
    set(next)
    return id
  }

  /// The GUI sessions of the workspace, by id.
  var guiSessionIds: Set<String> { Set(file.sessions.filter(\.gui).map(\.id)) }

  /// Whether the session's worktree is still being made (or could not be): its agent must not start yet.
  func isMakingWorktree(_ id: String) -> Bool { held.contains(id) }

  /// What a GUI session's agent reported, saved on the session so a restarted agent resumes its conversation with the
  /// 权限 and 计划 it had (gui/store.ts `rememberPicks`, the status bridge's `agentSessionId`).
  func noteGui(_ id: String, agentSessionId: String?, permission: GuiPermission?, plan: Bool?) {
    guard !isPreview, let at = file.sessions.firstIndex(where: { $0.id == id && $0.gui }) else { return }
    var session = file.sessions[at]
    if let agentSessionId, AgentLaunch.isSafeAgentSessionId(agentSessionId) { session.agentSessionId = agentSessionId }
    if let permission { session.guiPermission = permission }
    if let plan { session.guiPlan = plan }
    guard session != file.sessions[at] else { return }
    var next = file
    next.sessions[at] = session
    set(next)
  }

  /// Figma 65 / 147K (workspace-model.ts `retargetSession`): an empty GUI session runs another agent and / or in another
  /// project's main worktree, keeping its id and tab (GuiRetarget); its live status restarts as the new agent's. False
  /// when the change is refused or changes nothing. The caller ends the old agent first.
  @discardableResult
  func retargetGui(_ id: String, agent: CliAgent?, worktreeId: String?) -> Bool {
    guard !isPreview, let next = GuiRetarget.retarget(file, session: id, agent: agent, worktreeId: worktreeId),
      let session = next.sessions.first(where: { $0.id == id })
    else { return false }
    set(next)
    track(session)
    return true
  }

  /// The projects an empty GUI session can move to (Figma 147K), by their main worktrees.
  var projectChoices: [GuiRetarget.ProjectChoice] { GuiRetarget.projectChoices(file) }

  /// The conversation id an agent's SessionStart hook reports (session-start-plan.ts `agentSessionIdPatch`): saved, so
  /// the session's next start resumes it; a later one (after `/clear`) replaces it.
  func noteAgentSessionId(_ id: String, _ agentSessionId: String) {
    guard AgentLaunch.isSafeAgentSessionId(agentSessionId), session(id)?.kind != .shell else { return }
    updateSession(id) { $0.agentSessionId = agentSessionId }
  }

  /// Renames a session (session-actions.ts `renameSession`): runs of white space become one space, the ends are trimmed
  /// and the title is cut at 200 characters; a blank or unchanged title keeps the old one. The agent's own title never
  /// replaces it afterwards (`titleSource: user`, PRD F2).
  func renameSession(_ id: String, _ input: String) {
    guard let title = Self.sessionTitle(input), let session = session(id), title != session.title else { return }
    updateSession(id) {
      $0.title = title
      $0.titleSource = .user
    }
  }

  /// A session's title from its agent (status/bridge.ts, PRD F2): the first prompt as a placeholder, then the agent's
  /// own name for the conversation; a rename in Wavi (`titleSource: user`) always wins. Terminals keep theirs.
  func applyTitle(_ id: String, _ event: AgentEvent) {
    guard let session = session(id), session.kind != .shell else { return }
    switch event {
    case .promptSubmit(let prompt):
      guard
        let title = SessionTitles.fromFirstPrompt(
          kind: session.kind, title: session.title, source: session.titleSource, prompt: prompt)
      else { return }
      updateSession(id) {
        $0.title = title
        $0.titleSource = .prompt
      }
    case .agentTitle(let agentTitle):
      guard
        let title = SessionTitles.fromAgent(
          kind: session.kind, title: session.title, source: session.titleSource, agentTitle: agentTitle)
      else { return }
      updateSession(id) {
        $0.title = title
        $0.titleSource = .agent
      }
    default: break
    }
  }

  /// A typed title as it is saved; nil when it is blank.
  static func sessionTitle(_ input: String) -> String? {
    let words = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.isEmpty ? nil : String(words.prefix(200))
  }

  /// ⌘T (tab-actions.ts `newTabLikeActive`): a new session in the worktree of `id`, of its agent, CLI or GUI as it is;
  /// nil when `id` is no session or its worktree is archived.
  func newTabRequest(like id: String) -> NewSessionRequest? {
    guard let session = session(id), let worktree = worktree(of: id), worktree.archived == nil else { return nil }
    let plan: CreatePlan = worktree.isMain ? .current : .existing(path: worktree.path, branch: worktree.branch)
    let ui: SessionUi? = session.kind == .shell ? nil : session.ui
    return NewSessionRequest(project: worktree.projectId, plan: plan, agent: session.kind, ui: ui, task: nil)
  }

  /// The tab strip's + (tab-actions.ts `openNewTabMenu`): a new session of `kind` in the worktree of `id`, in the 界面
  /// the menu's segment chose (PRD F4 v1.343); one the agent cannot run in gives way as 新建会话's 界面 row does.
  func newTabRequest(like id: String, kind: AgentKind, ui: SessionUi?) -> NewSessionRequest? {
    guard let like = newTabRequest(like: id) else { return nil }
    let ui = UiRow.of(kind, choice: ui ?? .cli, agents)?.value
    return NewSessionRequest(project: like.project, plan: like.plan, agent: kind, ui: ui, task: nil)
  }

  /// A tab dragged to `index` among its worktree's tabs (workspace-model.ts `moveTab`): the worktree's sessions trade
  /// places in the session list, which is the tabs' saved order.
  func moveTab(_ id: String, to index: Int) {
    guard !isPreview, let session = session(id) else { return }
    let slots = file.sessions.indices.filter { file.sessions[$0].worktreeId == session.worktreeId }
    var order = slots.map { file.sessions[$0] }
    guard let from = order.firstIndex(where: { $0.id == id }) else { return }
    let moved = order.remove(at: from)
    order.insert(moved, at: min(max(index > from ? index - 1 : index, 0), order.count))
    guard order.map(\.id) != slots.map({ file.sessions[$0].id }) else { return }
    var next = file
    for (slot, session) in zip(slots, order) { next.sessions[slot] = session }
    set(next)
  }

  /// Whether a worktree row is in the pinned group (PRD v1.378).
  func isPinned(_ worktreeId: String) -> Bool { file.pinnedWorktrees.contains(worktreeId) }

  /// A sidebar row dragged to `index` among its project's rows, 0 first and `count - 1` last after the move
  /// (PRD v1.378): the worktree's place in `worktrees` is the row order. A pinned or archived row is left alone.
  func moveWorktree(_ id: String, to index: Int) {
    guard !isPreview, let next = Self.movingWorktree(file, id: id, to: index), next != file else { return }
    set(next)
  }

  /// Pins a worktree row (PRD v1.378): at the end of the pinned group, or at `index` among its rows (the final place
  /// after the move when it is pinned already, as a drag within the pinned group passes it).
  func pinWorktree(_ id: String, at index: Int? = nil) {
    guard !isPreview, let worktree = file.worktrees.first(where: { $0.id == id }), worktree.archived == nil else {
      return
    }
    var next = file
    if let from = next.pinnedWorktrees.firstIndex(of: id) {
      guard let index else { return }
      let moved = next.pinnedWorktrees.remove(at: from)
      next.pinnedWorktrees.insert(moved, at: min(max(index, 0), next.pinnedWorktrees.count))
    } else {
      let slot = min(max(index ?? next.pinnedWorktrees.count, 0), next.pinnedWorktrees.count)
      next.pinnedWorktrees.insert(id, at: slot)
    }
    guard next != file else { return }
    set(next)
  }

  /// Unpins a worktree row (PRD v1.378): it returns to its project's group, at `index` among that project's rows if
  /// given (the final place after the move), else in the place it has in `worktrees`.
  func unpinWorktree(_ id: String, at index: Int? = nil) {
    guard !isPreview, let from = file.pinnedWorktrees.firstIndex(of: id) else { return }
    var next = file
    next.pinnedWorktrees.remove(at: from)
    if let index, let moved = Self.movingWorktree(next, id: id, to: index) { next = moved }
    guard next != file else { return }
    set(next)
  }

  /// `file` with a worktree moved within its project's row slots (`index` a final index among those rows), nil when it
  /// cannot move or stays in place.
  private static func movingWorktree(_ file: WorkspaceFile, id: String, to index: Int) -> WorkspaceFile? {
    guard let worktree = file.worktrees.first(where: { $0.id == id }), !file.pinnedWorktrees.contains(id),
      worktree.archived == nil
    else { return nil }
    let withSessions = Set(file.sessions.map(\.worktreeId))
    let slots = file.worktrees.indices.filter { i in
      let w = file.worktrees[i]
      return w.projectId == worktree.projectId && w.archived == nil && !file.pinnedWorktrees.contains(w.id)
        && withSessions.contains(w.id)
    }
    guard let from = slots.firstIndex(where: { file.worktrees[$0].id == id }) else { return nil }
    var order = slots.map { file.worktrees[$0] }
    let moved = order.remove(at: from)
    order.insert(moved, at: min(max(index, 0), order.count))
    guard order.map(\.id) != slots.map({ file.worktrees[$0].id }) else { return nil }
    var next = file
    for (slot, item) in zip(slots, order) { next.worktrees[slot] = item }
    return next
  }

  /// The sessions running or waiting for the user (lifecycle.ts `countActive`): what 退出并结束所有会话 would interrupt.
  func activeSessionCount() -> Int {
    file.sessions.filter { session in
      guard let state = status?.state(session.id) else { return false }
      return state.status == .running || state.status == .needsYou
    }.count
  }

  /// Figma 65: what the user last chose with an agent, for its next new GUI session (`rememberGuiPicks`).
  func noteGuiPicks(_ agent: CliAgent, _ picks: GuiPicks) {
    guard !isPreview, file.guiPicks[agent.rawValue] != picks else { return }
    var next = file
    next.guiPicks[agent.rawValue] = picks.isEmpty ? nil : picks
    set(next)
  }

  // MARK: - Dispatch (PRD F21)

  /// A dispatched child (handler.ts `launch`): its worktree and session added without showing it, the worktree made
  /// from `make` (a WorktreeCreateRequest) in the background, then the session prepared with `launch`. `fields` are
  /// the session's own (kind, title, dispatchedBy, …). Returns its id; nil for a project that is gone.
  @discardableResult
  func addChild(
    id: String, project: String, path: String, branch: String, base: String?, make: JSONValue,
    fields: [(String, OrderedJSON)], launch: AgentLaunchOptions
  ) -> String? {
    guard !isPreview, session(id) == nil, file.projects.contains(where: { $0.id == project }) else { return nil }
    var json = file.json.object ?? JSONObject()
    let worktreeId = Self.makeId("w")
    var worktree: [(String, OrderedJSON)] = [
      ("id", .string(worktreeId)), ("projectId", .string(project)), ("branch", .string(branch)),
      ("path", .string(path)), ("isMain", .bool(false)),
    ]
    if let base { worktree.append(("baseBranch", .string(base))) }
    json["worktrees"] = .array((json["worktrees"]?.array ?? []) + [Self.object(worktree)])
    let now = now()
    let session: [(String, OrderedJSON)] = [
      ("id", .string(id)), ("worktreeId", .string(worktreeId)), ("startedAt", .number(now)),
      ("lastActivityAt", .number(now)),
    ]
    json["sessions"] = .array((json["sessions"]?.array ?? []) + [Self.object(session + fields)])
    guard let next = WorkspaceFile.sanitize(.object(json), now: now, migrateMain: false),
      next.sessions.contains(where: { $0.id == id })
    else { return nil }
    held.insert(id)
    launchOptions[id] = launch
    set(next)
    if let added = self.session(id) { track(added) }
    Task { await makeWorktree(id, make) }
    return id
  }

  /// Changes one session's saved fields (workspace.ts `patchSession`).
  func updateSession(_ id: String, _ change: (inout PersistedSession) -> Void) {
    guard !isPreview, let at = file.sessions.firstIndex(where: { $0.id == id }) else { return }
    var next = file
    change(&next.sessions[at])
    guard next.sessions[at] != file.sessions[at] else { return }
    set(next)
  }

  /// The project's leader (workspace-model.ts `setLeader`, PRD F21 v1.198): only a terminal Claude Code or Codex that
  /// no one dispatched, in this project, and only while the project has none. Returns whether it is the leader now.
  @discardableResult
  func setLeader(project: String, session id: String) -> Bool {
    guard !isPreview, let session = session(id), Dispatch.canLead(session.kind, ui: session.ui ?? .cli),
      session.dispatchedBy == nil, worktree(of: id)?.projectId == project, file.leaderSessions[project] == nil
    else { return file.leaderSessions[project] == id }
    var next = file
    next.leaderSessions[project] = id
    set(next)
    return true
  }

  /// The project's leader session, if any.
  func leader(of project: String) -> String? { file.leaderSessions[project] }

  /// Dispatch's waiting requests, report queues and held messages, saved with the workspace (saved-runs.ts).
  func setDispatch(_ saved: SavedDispatch?) {
    guard !isPreview, file.dispatch != saved else { return }
    var next = file
    next.dispatch = saved
    set(next)
  }

  // MARK: - Internals

  private func set(_ next: WorkspaceFile, save: Bool = true) {
    let before = stored
    let leaders = Set(before.leaderSessions.entries.map(\.value))
    stored = next
    // One comparison of the whole file: it walks every session.
    let onlyShown = before.sameExceptShown(next)
    if !onlyShown { revision &+= 1 }
    let gone = leaders.subtracting(next.leaderSessions.entries.map(\.value))
    if !gone.isEmpty { leadersGone(gone) }
    // Published only when they changed: every view that draws the sidebar, tabs or board runs again when they are
    // set. A session switch changes neither the sidebar model nor what it is built from, only the shown tabs.
    let model = onlyShown ? sidebar : Self.sidebar(from: next)
    if model != sidebar {
      sidebar = model
      // A worktree gone from the sidebar leaves its shown tab behind.
      let rows = model.pinned + model.groups.flatMap(\.rows)
      let worktrees = Set(rows.compactMap(\.worktreeId))
      shownTabs = shownTabs.filter { worktrees.contains($0.key) }
    }
    for row in model.pinned + model.groups.flatMap(\.rows) {
      guard let worktree = row.worktreeId, let tab = shownTabs[worktree] else { continue }
      let shown = row.member(next.worktreeTabs[worktree]).id
      if tab.id != shown { tab.id = shown }
    }
    let built = model.showing { next.worktreeTabs[$0] }
    if built != shell { shell = built }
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
    status.onTitle = { [weak self] id, event in self?.applyTitle(id, event) }
    for session in file.sessions { track(session) }
    // A session's last reply is saved with it (at most the 500 WorkspaceFile reads back), so its sidebar line still
    // says it after a relaunch (PRD v1.360).
    status.listen { [weak self] id, previous, next in
      guard let reply = next.lastReply, !reply.isEmpty, reply != previous.lastReply else { return }
      self?.updateSession(id) { $0.lastReply = String(reply.prefix(500)) }
    }
    return status
  }

  static func makeId(_ prefix: String) -> String { EntityId.make(prefix) }

  /// A new session's title: the agent's name, 终端 for a shell (workspace-model.ts DEFAULT_SESSION_TITLE).
  static func defaultTitle(_ kind: AgentKind) -> String {
    kind.agent?.spec.label ?? String(ui: "终端")
  }

  private static func object(_ entries: [(String, OrderedJSON)]) -> OrderedJSON { .object(JSONObject(entries)) }

  /// A sidebar model's row as its worktree shows it (its saved tab, else its first session). Reading it observes that
  /// worktree's shown tab only, so a row that reads it runs again when its own worktree shows another tab.
  func shownRow(_ row: SessionRowState) -> SessionRowState {
    guard let worktree = row.worktreeId, !row.members.isEmpty else { return row }
    let tab =
      shownTabs[worktree]
      ?? {
        let made = ShownTab(row.member(stored.worktreeTabs[worktree]).id)
        shownTabs[worktree] = made
        return made
      }()
    return row.member(tab.id)
  }

  /// The sidebar model of a workspace: per project, a row for each worktree with sessions (its first session, every
  /// session a member), in the file's `worktrees` order; pinned worktrees are left out of their project and listed in
  /// `pinned` in pinned order; archived worktrees are left out. `showing` the saved tabs gives `shell`.
  /// Live status comes from the StatusStore.
  static func sidebar(from file: WorkspaceFile) -> ShellState {
    var groups: [ProjectGroupState] = []
    var worktreeStates: [WorktreeState] = []
    var board: [BoardTileState] = []
    let pinned = Set(file.pinnedWorktrees)
    var pinnedRows: [SessionRowState] = []
    for project in file.projects {
      let worktrees = file.worktrees.filter { $0.projectId == project.id && $0.archived == nil }
      var rows: [SessionRowState] = []
      for worktree in worktrees {
        let sessions = file.sessions.filter { $0.worktreeId == worktree.id }
        guard !sessions.isEmpty else { continue }
        var dispatchers: [String: String] = [:]
        for session in sessions { if let by = session.dispatchedBy { dispatchers[session.id] = by } }
        let members = sessions.map { session in
          SessionRowState(
            id: session.id, title: session.title, agent: AgentMarkKind(session.kind), status: .idle,
            action: session.lastReply ?? "", time: "", cli: !session.gui, worktreePath: worktree.path,
            branch: worktree.branch, tabs: sessions.map(\.id), dispatchedBy: dispatchers,
            scheduled: session.scheduledBy != nil, leader: file.leaderSessions[project.id] == session.id,
            mainCheckout: worktree.isMain)
        }
        var row = members[0]
        row.worktreeId = worktree.id
        row.projectId = project.id
        row.members = members
        if pinned.contains(worktree.id) { pinnedRows.append(row) } else { rows.append(row) }
        worktreeStates.append(
          WorktreeState(
            tabs: sessions.map { SessionTabState(id: $0.id, title: $0.title, status: .idle) }))
        let place = worktree.branch.isEmpty ? project.name : "\(project.name) · \(worktree.branch)"
        board += sessions.map {
          BoardTileState(
            id: $0.id, title: $0.title, agent: AgentMarkKind($0.kind), status: .idle, action: $0.lastReply ?? "",
            meta: place)
        }
      }
      groups.append(ProjectGroupState(id: project.id, name: project.name, folder: project.rootPath, rows: rows))
    }
    let orderedPinned = file.pinnedWorktrees.compactMap { id in pinnedRows.first { $0.worktreeId == id } }
    return ShellState(
      groups: groups, worktrees: worktreeStates, board: board, expandedGroups: Set(file.expandedGroups),
      pinned: orderedPinned)
  }
}

/// The tab a worktree shows (`worktreeTabs`), one per worktree: a sidebar row reads its own (ROADMAP P14).
@MainActor
@Observable
final class ShownTab {
  var id: String

  init(_ id: String) { self.id = id }
}

extension BoardTileState {
  /// The card with the session's live status and line.
  @MainActor
  func live(_ live: SessionLive) -> BoardTileState {
    BoardTileState(
      id: id, title: title, agent: agent, status: live.glyph, action: live.action, meta: meta, since: live.since,
      stat: stat)
  }
}
