// On-disk shape of the workspace (`<userData>/workspace.json`) and its sanitizer: the port of
// src/shared/workspace-file.ts. Pure: WaviCore reads and writes the file; anything malformed or orphaned is dropped
// the way the TS app drops it, and `json` gives back the bytes the TS app writes. Replayed against
// Vectors/workspace-file.json.

public struct Project: Hashable, Sendable {
  public var id: String
  public var name: String
  /// Absolute path of the main checkout.
  public var rootPath: String
  var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("name", .string(name)), ("rootPath", .string(rootPath)),
    ])
  }
}

/// A worktree's archive marker (PRD F15): `refs/wavi/archive/<id>` holds `commit`.
public struct WorktreeArchive: Hashable, Sendable {
  public var id: String
  public var at: Double
  public var commit: String

  static func sanitize(_ value: OrderedJSON?) -> WorktreeArchive? {
    guard let o = value?.object, let id = o["id"]?.string, isRefId(id), let at = JSCheck.finite(o["at"]),
      let commit = o["commit"]?.string,
      JSCheck.matches(commit, all: { JSCheck.isDigit($0) || (0x61...0x66).contains($0) }, min: 40, max: 64)
    else { return nil }
    return WorktreeArchive(id: id, at: at, commit: commit)
  }

  /// archive.ts `archiveRefName(id) !== null`.
  static func isRefId(_ id: String) -> Bool {
    JSCheck.matches(id, first: JSCheck.isAlnum, rest: JSCheck.alnum(or: "._-"), maxRest: 80) && !id.jsIncludes("..")
      && !id.jsEnds(with: ".lock") && !id.jsEnds(with: ".")
  }

  var json: OrderedJSON { .fields([("id", .string(id)), ("at", .number(at)), ("commit", .string(commit))]) }
}

public struct PersistedWorktree: Hashable, Sendable {
  public var id: String
  public var projectId: String
  public var branch: String
  public var path: String
  public var isMain: Bool
  public var baseBranch: String?
  public var archived: WorktreeArchive?

  var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("projectId", .string(projectId)), ("branch", .string(branch)), ("path", .string(path)),
      ("isMain", .bool(isMain)), ("baseBranch", baseBranch.map { .string($0) }), ("archived", archived?.json),
    ])
  }
}

/// Where a session's title came from (PRD F2); precedence user > agent > prompt.
public enum TitleSource: String, Hashable, Sendable {
  case prompt, agent, user
}

/// The 定时任务 run that opened a session (PRD F24).
public struct ScheduledBy: Hashable, Sendable {
  public var id: String
  public var name: String
  /// No longer read, but versions before 2026-12-06 drop a schedule origin without it: keep writing it.
  public var planned: Double

  public init(id: String, name: String, planned: Double) {
    self.id = id
    self.name = name
    self.planned = planned
  }

  static func sanitize(_ value: OrderedJSON?) -> ScheduledBy? {
    guard let o = value?.object, let id = o["id"]?.string, isScheduleId(id),
      let name = JSCheck.text(o["name"], max: 60),
      !name.isEmpty, let planned = JSCheck.time(o["planned"])
    else { return nil }
    return ScheduledBy(id: id, name: name, planned: planned)
  }

  /// A task's or session's id as the file, IPC and `wavi unschedule` take it.
  static func isScheduleId(_ value: String) -> Bool {
    JSCheck.matches(value, all: JSCheck.alnum(or: "_-"), min: 1, max: 80)
  }

  var json: OrderedJSON { .fields([("id", .string(id)), ("name", .string(name)), ("planned", .number(planned))]) }
}

/// An issue or PR of a repository (`host/owner/name`) a session was started on (看板 · GitHub).
public struct GitHubLink: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case issue, pr
  }

  public var repo: String
  public var kind: Kind
  public var number: Int

  public init(repo: String, kind: Kind, number: Int) {
    self.repo = repo
    self.kind = kind
    self.number = number
  }

  static func parse(_ value: OrderedJSON?) -> GitHubLink? {
    guard let o = value?.object, let repo = o["repo"]?.string, isRepo(repo),
      let kind = o["kind"]?.string.flatMap(Kind.init(rawValue:)), let number = o["number"]?.number,
      JSCheck.isInteger(number), number > 0, number < 1e9
    else { return nil }
    return GitHubLink(repo: repo, kind: kind, number: Int(number))
  }

  /// `^[A-Za-z0-9.-]{1,253}/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$`.
  static func isRepo(_ repo: String) -> Bool {
    let parts = repo.jsSplit("/")
    guard parts.count == 3 else { return false }
    return JSCheck.matches(parts[0], all: JSCheck.alnum(or: ".-"), min: 1, max: 253)
      && JSCheck.matches(parts[1], all: JSCheck.alnum(or: "_.-"), min: 1, max: 100)
      && JSCheck.matches(parts[2], all: JSCheck.alnum(or: "_.-"), min: 1, max: 100)
  }

  var json: OrderedJSON {
    .fields([("repo", .string(repo)), ("kind", .string(kind.rawValue)), ("number", .number(Double(number)))])
  }
}

public struct PersistedSession: Hashable, Sendable {
  public var id: String
  public var worktreeId: String
  public var kind: AgentKind
  /// A GUI session (PRD F23); false = CLI.
  public var gui: Bool = false
  public var guiPermission: GuiPermission?
  public var guiPlan: Bool = false
  public var title: String
  public var titleSource: TitleSource?
  /// The agent's own conversation id, used to resume after a restart.
  public var agentSessionId: String?
  public var startedAt: Double
  public var lastActivityAt: Double
  /// One line of the agent's last reply, shown while the session is idle.
  public var lastReply: String?
  public var finishedAt: Double?
  /// The Run button's terminal for the worktree's `run` script (PRD F4).
  public var runScript: Bool = false
  /// The session that dispatched this one (PRD F21).
  public var dispatchedBy: String?
  public var dispatchTask: String?
  /// Its worktree is a snapshot of the dispatcher's (`wavi run --base snapshot`).
  public var dispatchSnapshot: Bool = false
  /// The model `wavi run --model` asked for.
  public var dispatchModel: String?
  public var scheduledBy: ScheduledBy?
  public var github: GitHubLink?

  public var ui: SessionUi { gui ? .gui : .cli }

  mutating func dropDispatch() {
    dispatchedBy = nil
    dispatchTask = nil
    dispatchSnapshot = false
    dispatchModel = nil
  }

  var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("worktreeId", .string(worktreeId)), ("kind", .string(kind.rawValue)),
      ("ui", gui ? .string("gui") : nil), ("guiPermission", guiPermission.map { .string($0.rawValue) }),
      ("guiPlan", guiPlan ? .bool(true) : nil), ("title", .string(title)),
      ("titleSource", titleSource.map { .string($0.rawValue) }),
      ("agentSessionId", agentSessionId.map { .string($0) }), ("startedAt", .number(startedAt)),
      ("lastActivityAt", .number(lastActivityAt)), ("lastReply", lastReply.map { .string($0) }),
      ("finishedAt", finishedAt.map { .number($0) }), ("script", runScript ? .string("run") : nil),
      ("dispatchedBy", dispatchedBy.map { .string($0) }), ("dispatchTask", dispatchTask.map { .string($0) }),
      ("dispatchBase", dispatchSnapshot ? .string("snapshot") : nil),
      ("dispatchModel", dispatchModel.map { .string($0) }), ("scheduledBy", scheduledBy?.json),
      ("github", github?.json),
    ])
  }
}

/// The right panel's views (PRD F17). Files written before F17 said `changes` / `graph`; both read as `git`.
public enum PersistedRightPanel: String, CaseIterable, Hashable, Sendable {
  case browser, git, worktree, files, terminal, simulator

  public static func sanitize(_ value: OrderedJSON?) -> PersistedRightPanel? {
    guard let s = value?.string else { return nil }
    if s == "changes" || s == "graph" { return .git }
    return PersistedRightPanel(rawValue: s)
  }
}

public enum SessionStatus: String, CaseIterable, Hashable, Sendable {
  case running
  case needsYou = "needs_you"
  case doneUnread = "done_unread"
  case idle, error, exited
}

/// 工作目录 in the new-session sheet (PRD F4).
public enum Workdir: String, Hashable, Sendable {
  case worktree, current
}

/// Figma 65: what the user last chose with an agent in a GUI session (gui-chat.ts `GuiPicks`).
public struct GuiPicks: Hashable, Sendable {
  public struct Model: Hashable, Sendable {
    public var value: String
    public var label: String

    public init(value: String, label: String) {
      self.value = value
      self.label = label
    }
  }

  public var model: String?
  /// The models it offered last time.
  public var models: [Model]?
  /// `live` (a running session's own ids) or `probe`.
  public var modelsFrom: String?
  public var effort: String?
  public var permission: GuiPermission?
  public var plan: Bool?
  public var fast: Bool?

  static let maxModels = 300

  public init() {}

  public var isEmpty: Bool { self == GuiPicks() }

  /// `guiPicks` read back from disk: known agents only, each value checked (`sanitizeGuiPicks`).
  static func sanitize(_ raw: OrderedJSON?) -> JSRecord<GuiPicks> {
    var out = JSRecord<GuiPicks>()
    guard let object = raw?.object else { return out }
    for (agent, value) in object.entries {
      guard CliAgent(rawValue: agent) != nil else { continue }
      // An array passes `typeof value === 'object'` and has none of the fields.
      let v: JSONObject
      switch value {
      case .object(let object): v = object
      case .array: v = JSONObject()
      default: continue
      }
      var picks = GuiPicks()
      picks.model = v["model"]?.string.flatMap { JSCheck.isModelName($0) ? $0 : nil }
      picks.models = v["models"]?.array.map { list in
        Array(
          list.compactMap { m -> Model? in
            guard let o = m.object, let value = o["value"]?.string, JSCheck.isModelName(value),
              let label = o["label"]?.string, label.utf16.count <= 80
            else { return nil }
            return Model(value: value, label: label)
          }
          .prefix(maxModels))
      }
      picks.modelsFrom = v["modelsFrom"]?.string.flatMap { $0 == "live" || $0 == "probe" ? $0 : nil }
      picks.effort = v["effort"]?.string.flatMap { JSCheck.isModelName($0) ? $0 : nil }
      picks.permission = v["permission"]?.string.flatMap(GuiPermission.init(rawValue:))
      picks.plan = v["plan"]?.bool
      picks.fast = v["fast"]?.bool
      out[agent] = picks
    }
    return out
  }

  var json: OrderedJSON {
    .fields([
      ("model", model.map { .string($0) }),
      (
        "models",
        models.map { .array($0.map { .fields([("value", .string($0.value)), ("label", .string($0.label))]) }) }
      ),
      ("modelsFrom", modelsFrom.map { .string($0) }), ("effort", effort.map { .string($0) }),
      ("permission", permission.map { .string($0.rawValue) }), ("plan", plan.map { .bool($0) }),
      ("fast", fast.map { .bool($0) }),
    ])
  }
}

public struct WorkspaceFile: Hashable, Sendable {
  public static let version = 2
  public static let maxRecentProjects = 8
  /// Card width (F17): dragged by its left edge.
  public static let panelWidthDefault = 480.0
  static let panelWidthRange = 400.0...1200.0
  /// Sidebar width (PRD §5): dragged by its right edge.
  public static let sidebarWidthDefault = 264.0
  static let sidebarWidthRange = 200.0...480.0
  /// Keys of the pre-2a renderer localStorage storage, read once for migration.
  public static let legacyWorkspaceKey = "tr.workspace.v1"
  public static let legacyDraftsKey = "tr.composer.drafts.v1"

  public var projects: [Project]
  public var worktrees: [PersistedWorktree]
  public var sessions: [PersistedSession]
  public var activeSessionId: String?
  public var sidebarCollapsed: Bool
  /// Sidebar width in px; nil = the default.
  public var sidebarWidth: Double?
  /// The panel of `activeSessionId`; read only from files without `rightPanelBySession`.
  public var rightPanel: PersistedRightPanel?
  /// The open right panel of each session (PRD F17); a session not listed has it closed.
  public var rightPanelBySession: JSRecord<PersistedRightPanel>
  /// The view ⇧⌘B reopens; nil = files.
  public var lastRightPanel: PersistedRightPanel?
  /// Card width in px; nil = the default.
  public var rightPanelWidth: Double?
  /// Projects folded in the sidebar.
  public var collapsedProjectIds: [String]
  /// The sidebar lists sessions by status (PRD §3.3), not by project.
  public var sidebarGroupByStatus: Bool
  public var collapsedStatusGroups: [SessionStatus]
  /// Sessions whose collaboration group is open in the sidebar (PRD v1.243).
  public var expandedGroups: [String]
  /// Worktrees pinned to the top of the sidebar, in pinned order (PRD v1.378).
  public var pinnedWorktrees: [String]
  /// The pinned group folded in the sidebar (PRD v1.378).
  public var pinnedCollapsed: Bool
  /// The tab each worktree is on, by worktree id (PRD v1.296).
  public var worktreeTabs: JSRecord<String>
  /// Composer drafts by session id.
  public var drafts: JSRecord<String>
  /// Folders opened as projects, most recent first.
  public var recentProjects: [String]
  public var newSessionWorkdir: JSRecord<Workdir>
  public var newSessionAgent: JSRecord<AgentKind>
  public var newSessionUi: JSRecord<SessionUi>
  public var guiPicks: JSRecord<GuiPicks>
  /// The main area's split (PRD F20); nil = one session.
  public var split: SplitNode?
  /// Secondary windows (F20 · 多窗口).
  public var windows: [PersistedWindow]
  public var dispatch: SavedDispatch?
  /// Each project's leader session (PRD F21 v1.198), by project id.
  public var leaderSessions: JSRecord<String>

  public static func clampPanelWidth(_ value: Double) -> Double {
    JSCheck.round(Swift.min(panelWidthRange.upperBound, Swift.max(panelWidthRange.lowerBound, value)))
  }

  public static func clampSidebarWidth(_ value: Double) -> Double {
    JSCheck.round(Swift.min(sidebarWidthRange.upperBound, Swift.max(sidebarWidthRange.lowerBound, value)))
  }

  /// Agent conversation ids are UUID-like; this also keeps them safe as a shell word and as a CLI argument.
  public static func isSafeAgentSessionId(_ value: String?) -> Bool { AgentLaunch.isSafeAgentSessionId(value) }

  /// Validates untrusted JSON into a workspace, dropping anything malformed or orphaned. Nil when `raw` is not a
  /// version-2 workspace at all. `now` (epoch ms) fills in missing timestamps.
  public static func sanitize(_ raw: OrderedJSON?, now: Double) -> WorkspaceFile? {
    guard let object = raw?.object, object["version"] == .number(Double(version)) else { return nil }
    return sanitizeBody(object, now: now)
  }

  /// One-time migration of the pre-2a renderer storage: `tr.workspace.v1` (a workspace without timestamps or
  /// conversation ids) and `tr.composer.drafts.v1`. Nil when there is nothing to migrate.
  public static func migrateLegacy(workspace: String?, drafts: String?, now: Double) -> WorkspaceFile? {
    func parse(_ text: String?) -> OrderedJSON {
      guard let text, !text.isEmpty else { return .null }
      return OrderedJSON.parse(text) ?? .null
    }
    guard var legacy = parse(workspace).object else { return nil }
    legacy["drafts"] = parse(drafts)
    legacy["sidebarCollapsed"] = .bool(false)
    legacy["rightPanel"] = .null
    return sanitizeBody(legacy, now: now)
  }

  // One pass in the TS order: later fields read earlier ones.
  static func sanitizeBody(_ value: JSONObject, now: Double) -> WorkspaceFile {
    func list(_ v: OrderedJSON?) -> [JSONObject] { Array((v?.array ?? []).compactMap(\.object).prefix(500)) }
    func dedupe<T>(_ items: [T], _ id: (T) -> String) -> [T] {
      var seen = Set<String>()
      return items.filter { seen.insert(id($0)).inserted }
    }
    let text = { (v: OrderedJSON?, max: Int) in JSCheck.text(v, max: max) }

    let projects = dedupe(
      list(value["projects"]).compactMap { p -> Project? in
        guard let id = text(p["id"], 4096), let name = text(p["name"], 4096),
          let rootPath = text(p["rootPath"], 4096)
        else { return nil }
        return Project(id: id, name: name, rootPath: rootPath)
      }, \.id)
    let projectIds = Set(projects.map(\.id))

    let parsedWorktrees = dedupe(
      list(value["worktrees"]).compactMap { w -> PersistedWorktree? in
        guard let id = text(w["id"], 4096), let projectId = text(w["projectId"], 4096), projectIds.contains(projectId),
          let branch = text(w["branch"], 4096), let path = text(w["path"], 4096)
        else { return nil }
        let isMain = JSCheck.isTrue(w["isMain"])
        return PersistedWorktree(
          id: id, projectId: projectId, branch: branch, path: path, isMain: isMain,
          baseBranch: text(w["baseBranch"], 4096).flatMap { $0.isEmpty ? nil : $0 },
          archived: isMain ? nil : WorktreeArchive.sanitize(w["archived"]))
      }, \.id)
    // The array order is the sidebar's row order (PRD v1.378); an old file gets each project's main checkout moved to
    // the front of that project's entries once, as the sidebar always drew it.
    // A file written after a row was dragged (`customRowOrder`) keeps its order; an older file gets each project's
    // main checkout moved to the front of that project's entries once, as the sidebar always drew it (PRD v1.378).
    let worktrees =
      value["customRowOrder"] == nil ? mainFirst(parsedWorktrees, projects: projects) : parsedWorktrees
    let worktreeIds = Set(worktrees.map(\.id))
    let archivedWorktrees = Set(worktrees.filter { $0.archived != nil }.map(\.id))

    var sessions = dedupe(
      list(value["sessions"]).compactMap { s -> PersistedSession? in
        guard let id = text(s["id"], 4096), let worktreeId = text(s["worktreeId"], 4096),
          worktreeIds.contains(worktreeId), let kind = s["kind"]?.string.flatMap(AgentKind.init(rawValue:)),
          let title = text(s["title"], 500)
        else { return nil }
        let agent = kind != .shell
        let gui = agent && s["ui"] == .string("gui")
        let startedAt = JSCheck.time(s["startedAt"]) ?? now
        var session = PersistedSession(
          id: id, worktreeId: worktreeId, kind: kind, title: title, startedAt: startedAt,
          lastActivityAt: JSCheck.time(s["lastActivityAt"]) ?? startedAt)
        session.gui = gui
        session.guiPermission = gui ? s["guiPermission"]?.string.flatMap(GuiPermission.init(rawValue:)) : nil
        session.guiPlan = gui && JSCheck.isTrue(s["guiPlan"])
        session.titleSource = s["titleSource"]?.string.flatMap(TitleSource.init(rawValue:))
        // A shell has no conversation to resume.
        if agent, let resume = s["agentSessionId"]?.string, isSafeAgentSessionId(resume) {
          session.agentSessionId = resume
        }
        session.lastReply = text(s["lastReply"], 500).flatMap { $0.isEmpty ? nil : $0 }
        session.finishedAt = JSCheck.time(s["finishedAt"])
        session.runScript = !agent && s["script"] == .string("run")
        if agent, let by = text(s["dispatchedBy"], 4096), by != id {
          session.dispatchedBy = by
          session.dispatchTask = text(s["dispatchTask"], 20_000)
          session.dispatchSnapshot = s["dispatchBase"] == .string("snapshot")
          session.dispatchModel = s["dispatchModel"]?.string.flatMap { JSCheck.isModelName($0) ? $0 : nil }
        }
        if agent {
          session.scheduledBy = ScheduledBy.sanitize(s["scheduledBy"])
          session.github = GitHubLink.parse(s["github"])
        }
        return session
      }, \.id)
    let sessionIds = Set(sessions.map(\.id))
    // A dispatcher that is gone leaves its children as ordinary sessions; two levels at most (PRD F21).
    let byId = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    let orphans = sessions.indices.filter { i in
      var at: PersistedSession? = sessions[i]
      var depth = 0
      while let parent = at?.dispatchedBy {
        at = byId[parent]
        if at == nil || depth >= 2 { return true }
        depth += 1
      }
      return false
    }
    for i in orphans { sessions[i].dropDispatch() }

    let leaderSessions = sanitizeLeaders(value["leaderSessions"], sessions: sessions, worktrees: worktrees)

    var drafts = JSRecord<String>()
    for (id, draft) in value["drafts"]?.object?.entries ?? [] {
      if sessionIds.contains(id), let text = draft.string, !text.isEmpty {
        drafts[id] = JSText.string(text.utf16.prefix(200_000))
      }
    }

    var recentProjects: [String] = []
    for path in value["recentProjects"]?.array ?? [] {
      if let path = text(path, 4096), path.jsStarts(with: "/"), !recentProjects.contains(path) {
        recentProjects.append(path)
      }
    }
    recentProjects = Array(recentProjects.prefix(maxRecentProjects))

    var newSessionWorkdir = JSRecord<Workdir>()
    for (id, choice) in value["newSessionWorkdir"]?.object?.entries ?? [] {
      if projectIds.contains(id), let workdir = choice.string.flatMap(Workdir.init(rawValue:)) {
        newSessionWorkdir[id] = workdir
      }
    }
    var newSessionAgent = JSRecord<AgentKind>()
    for (id, choice) in value["newSessionAgent"]?.object?.entries ?? [] {
      if projectIds.contains(id), let kind = choice.string.flatMap(AgentKind.init(rawValue:)) {
        newSessionAgent[id] = kind
      }
    }
    var newSessionUi = JSRecord<SessionUi>()
    for (id, choice) in value["newSessionUi"]?.object?.entries ?? [] {
      if projectIds.contains(id), let ui = choice.string.flatMap(SessionUi.init(rawValue:)) { newSessionUi[id] = ui }
    }

    var guiPicks = JSRecord<GuiPicks>()
    for entry in GuiPicks.sanitize(value["guiPicks"]).entries where !entry.value.isEmpty {
      guiPicks[entry.key] = entry.value
    }

    let rawGroups = value["collapsedStatusGroups"]?.array
    let collapsedStatusGroups =
      rawGroups.map { groups in SessionStatus.allCases.filter { groups.contains(.string($0.rawValue)) } } ?? []
    var expandedGroups: [String] = []
    for id in value["expandedGroups"]?.array ?? [] {
      if let id = id.string, sessionIds.contains(id), !expandedGroups.contains(id) { expandedGroups.append(id) }
    }
    var worktreeTabs = JSRecord<String>()
    for (worktreeId, sessionId) in value["worktreeTabs"]?.object?.entries ?? [] {
      if let sessionId = sessionId.string,
        sessions.contains(where: { $0.id == sessionId && $0.worktreeId == worktreeId })
      {
        worktreeTabs[worktreeId] = sessionId
      }
    }
    let dispatch = SavedDispatch.sanitize(value["dispatch"], sessions: sessionIds)

    var rightPanelBySession = JSRecord<PersistedRightPanel>()
    for (id, choice) in value["rightPanelBySession"]?.object?.entries ?? [] {
      if let view = PersistedRightPanel.sanitize(choice), sessionIds.contains(id) { rightPanelBySession[id] = view }
    }

    let wantedActive = value["activeSessionId"]?.string
    let active = wantedActive.map(sessionIds.contains) ?? false
    let lastRightPanel = PersistedRightPanel.sanitize(value["lastRightPanel"])
    // Only sessions the sidebar lists can be shown: an archived worktree's are folded away (PRD F15).
    let listed = Set(sessions.filter { !archivedWorktrees.contains($0.worktreeId) }.map(\.id))
    let split = SplitNode.sanitize(value["split"], keep: listed.contains)
    // The keyboard is always in one of the split's panes.
    let shown = split?.sessions ?? []
    // The main window's own panes win over a secondary window's; a session is shown in one window at most.
    let mainActive = split == nil && active ? wantedActive : nil
    let windows = PersistedWindow.sanitize(
      value["windows"], listed: listed.contains, projectExists: projectIds.contains,
      taken: split != nil ? shown : mainActive.flatMap { listed.contains($0) ? [$0] : nil } ?? [])
    let elsewhere = Set(windows.flatMap(\.shown))
    // An unknown active session falls back to the first one no other window shows. A main window emptied by moving its
    // last pane to another window stays empty.
    let emptied = value["activeSessionId"] == .null && !windows.isEmpty
    let activeSessionId =
      active ? wantedActive : emptied ? nil : sessions.first { !elsewhere.contains($0.id) }?.id

    var pinnedWorktrees: [String] = []
    for id in value["pinnedWorktrees"]?.array ?? [] {
      if let id = id.string, worktreeIds.contains(id), !archivedWorktrees.contains(id),
        !pinnedWorktrees.contains(id)
      {
        pinnedWorktrees.append(id)
      }
    }
    let pinnedCollapsed = JSCheck.isTrue(value["pinnedCollapsed"])

    let sidebarWidth = JSCheck.finite(value["sidebarWidth"]).map(clampSidebarWidth)
    let rightPanelWidth = JSCheck.finite(value["rightPanelWidth"]).map(clampPanelWidth)
    var collapsedProjectIds: [String] = []
    for id in value["collapsedProjectIds"]?.array ?? [] {
      if let id = id.string, projectIds.contains(id), !collapsedProjectIds.contains(id) {
        collapsedProjectIds.append(id)
      }
    }

    return WorkspaceFile(
      projects: projects, worktrees: worktrees, sessions: sessions,
      activeSessionId: split != nil && (activeSessionId.map { !shown.contains($0) } ?? true)
        ? shown.first : activeSessionId,
      sidebarCollapsed: JSCheck.isTrue(value["sidebarCollapsed"]), sidebarWidth: sidebarWidth,
      rightPanel: PersistedRightPanel.sanitize(value["rightPanel"]), rightPanelBySession: rightPanelBySession,
      lastRightPanel: lastRightPanel, rightPanelWidth: rightPanelWidth, collapsedProjectIds: collapsedProjectIds,
      sidebarGroupByStatus: value["sidebarGroupBy"] == .string("status"),
      collapsedStatusGroups: collapsedStatusGroups, expandedGroups: expandedGroups,
      pinnedWorktrees: pinnedWorktrees, pinnedCollapsed: pinnedCollapsed, worktreeTabs: worktreeTabs,
      drafts: drafts, recentProjects: recentProjects, newSessionWorkdir: newSessionWorkdir,
      newSessionAgent: newSessionAgent, newSessionUi: newSessionUi, guiPicks: guiPicks, split: split,
      windows: windows, dispatch: dispatch, leaderSessions: leaderSessions)
  }

  /// Whether some project's main checkout is not first among that project's worktrees (PRD v1.378): written to the
  /// file so a later load keeps the row order instead of migrating the main checkout to the front again.
  public var customRowOrder: Bool {
    projects.contains { project in
      let slots = worktrees.indices.filter { worktrees[$0].projectId == project.id }
      guard let first = slots.first else { return false }
      return slots.dropFirst().contains { worktrees[$0].isMain }
    }
  }

  /// Each project's main checkout first among that project's worktrees, the rest keeping their order (PRD v1.378).
  private static func mainFirst(_ worktrees: [PersistedWorktree], projects: [Project]) -> [PersistedWorktree] {
    guard worktrees.contains(where: \.isMain) else { return worktrees }
    var out = worktrees
    for project in projects {
      let slots = out.indices.filter { out[$0].projectId == project.id }
      guard slots.count > 1 else { continue }
      let items = slots.map { out[$0] }
      let ordered = items.filter(\.isMain) + items.filter { !$0.isMain }
      if ordered != items { for (slot, item) in zip(slots, ordered) { out[slot] = item } }
    }
    return out
  }

  /// A leader whose session is gone, is in another project's worktree, cannot lead (only Claude Code and Codex in a
  /// terminal can, dispatch.ts `canLead`) or reports to a dispatcher is dropped (PRD F21 v1.198 · 存盘).
  public static func sanitizeLeaders(
    _ raw: OrderedJSON?, sessions: [PersistedSession], worktrees: [PersistedWorktree]
  ) -> JSRecord<String> {
    var out = JSRecord<String>()
    for (projectId, sessionId) in raw?.object?.entries ?? [] {
      guard let sessionId = JSCheck.text(sessionId), let session = sessions.first(where: { $0.id == sessionId })
      else { continue }
      let canLead = (session.kind == .agent(.claude) || session.kind == .agent(.codex)) && !session.gui
      guard canLead, session.dispatchedBy == nil,
        worktrees.first(where: { $0.id == session.worktreeId })?.projectId == projectId
      else { continue }
      out[projectId] = sessionId
    }
    return out
  }

  /// Each session's open right panel. A file without the map (written before it, or with every panel closed) puts
  /// `rightPanel` on the session it was saved with.
  public var restoredRightPanels: JSRecord<PersistedRightPanel> {
    Self.restoredRightPanels(
      rightPanel: rightPanel, bySession: rightPanelBySession.isEmpty ? nil : rightPanelBySession,
      activeSessionId: activeSessionId)
  }

  public static func restoredRightPanels(
    rightPanel: PersistedRightPanel?, bySession: JSRecord<PersistedRightPanel>?, activeSessionId: String?
  ) -> JSRecord<PersistedRightPanel> {
    if let bySession { return bySession }
    var out = JSRecord<PersistedRightPanel>()
    if let rightPanel, let activeSessionId { out[activeSessionId] = rightPanel }
    return out
  }

  /// The file as the TS app writes it (`JSON.stringify(file)`), optional fields left out when empty.
  public var json: OrderedJSON {
    .fields([
      ("version", .number(Double(Self.version))), ("projects", .array(projects.map(\.json))),
      ("worktrees", .array(worktrees.map(\.json))), ("sessions", .array(sessions.map(\.json))),
      ("activeSessionId", activeSessionId.map { .string($0) } ?? .null),
      ("sidebarCollapsed", .bool(sidebarCollapsed)), ("sidebarWidth", sidebarWidth.map { .number($0) }),
      ("rightPanel", rightPanel.map { .string($0.rawValue) } ?? .null),
      ("rightPanelBySession", rightPanelBySession.isEmpty ? nil : rightPanelBySession.json { .string($0.rawValue) }),
      ("lastRightPanel", lastRightPanel.map { .string($0.rawValue) }),
      ("rightPanelWidth", rightPanelWidth.map { .number($0) }), ("collapsedProjectIds", .strings(collapsedProjectIds)),
      ("sidebarGroupBy", sidebarGroupByStatus ? .string("status") : nil),
      (
        "collapsedStatusGroups",
        collapsedStatusGroups.isEmpty ? nil : .strings(collapsedStatusGroups.map(\.rawValue))
      ),
      ("expandedGroups", expandedGroups.isEmpty ? nil : .strings(expandedGroups)),
      ("pinnedWorktrees", pinnedWorktrees.isEmpty ? nil : .strings(pinnedWorktrees)),
      ("pinnedCollapsed", pinnedCollapsed ? .bool(true) : nil),
      ("customRowOrder", customRowOrder ? .bool(true) : nil),
      ("worktreeTabs", worktreeTabs.isEmpty ? nil : worktreeTabs.json { .string($0) }),
      ("drafts", drafts.json { .string($0) }),
      ("recentProjects", recentProjects.isEmpty ? nil : .strings(recentProjects)),
      ("newSessionWorkdir", newSessionWorkdir.isEmpty ? nil : newSessionWorkdir.json { .string($0.rawValue) }),
      ("newSessionAgent", newSessionAgent.isEmpty ? nil : newSessionAgent.json { .string($0.rawValue) }),
      ("newSessionUi", newSessionUi.isEmpty ? nil : newSessionUi.json { .string($0.rawValue) }),
      ("guiPicks", guiPicks.isEmpty ? nil : guiPicks.json(\.json)), ("split", split?.json),
      ("windows", windows.isEmpty ? nil : .array(windows.map(\.json))), ("dispatch", dispatch?.json),
      ("leaderSessions", leaderSessions.isEmpty ? nil : leaderSessions.json { .string($0) }),
    ])
  }

  /// The bytes the TS main process writes to workspace.json.
  public var fileText: String { json.stringify() }
}

extension WorkspaceFile {
  /// Whether `other` is this file apart from which session is shown, the saved copy of the live window state (the
  /// app's panes and windows hold the live one): the main window's session with the keyboard (`activeSessionId`) and
  /// its panes (`split`: their tree and sizes), each worktree's tab (`worktreeTabs`), and the secondary windows
  /// (`windows`: which there are, and each one's session, panes, project, frame, full screen and sidebar fold). A
  /// session switch changes only these; the app does not count them as a change of the workspace.
  public func sameExceptShown(_ other: WorkspaceFile) -> Bool {
    var same = self
    same.activeSessionId = other.activeSessionId
    same.split = other.split
    same.worktreeTabs = other.worktreeTabs
    same.windows = other.windows
    return same == other
  }
}
