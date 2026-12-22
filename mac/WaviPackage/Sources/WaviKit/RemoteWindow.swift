// The window's side of the phone (PRD F22, Figma 45B / 45I / 45J): what the window tells the phone server about its
// sessions (src/renderer/remote/model.ts `remoteSessions`, with the exits under way of bridge.ts, each session's
// 会话设置, checks, context ring, plan vendor and collaboration group, and the vendors' plan windows), the git button's
// exits as the phone shows them (src/renderer/remote/exits.ts `exitsOf`), 新建会话's 模型 row (`agentModels`) and the
// window's refusals. Pure; replayed against Vectors/remote-window.json (src/renderer/remote/remote-window.vectors.test.ts).
// The native sidebar draws no workflow runs yet (SessionGroups), so a group lists sessions, subagents and teammates.
import Foundation

/// A project as the window knows it.
public struct RemoteWindowProject: Hashable, Sendable {
  public var id: String
  public var name: String
  public var rootPath: String

  public init(id: String, name: String, rootPath: String) {
    self.id = id
    self.name = name
    self.rootPath = rootPath
  }
}

/// A worktree as the window knows it.
public struct RemoteWindowWorktree: Hashable, Sendable {
  public var id: String
  public var projectId: String
  public var branch: String
  public var path: String
  public var archived: Bool
  public var baseBranch: String?
  /// The worktree's `+N −M` against its base (Git · 变更's listing), when read.
  public var added: Int?
  public var removed: Int?

  public init(
    id: String, projectId: String, branch: String, path: String, archived: Bool = false, baseBranch: String? = nil,
    added: Int? = nil, removed: Int? = nil
  ) {
    self.id = id
    self.projectId = projectId
    self.branch = branch
    self.path = path
    self.archived = archived
    self.baseBranch = baseBranch
    self.added = added
    self.removed = removed
  }
}

/// A session as the window knows it, with what the phone row reads of it already worked out.
public struct RemoteWindowSession: Hashable, Sendable {
  public var id: String
  public var worktreeId: String
  public var kind: AgentKind
  public var title: String
  public var status: SessionStatus
  /// The agent is starting: its glyph counts as running (`glyphStatus`).
  public var starting: Bool
  public var lastActivityAt: Double
  public var currentAction: String?
  public var statusSince: Double?
  public var lastReply: String?
  public var agentSessionId: String?
  public var github: GitHubLink?
  public var dispatchedBy: String?
  /// The subagents whose asks are pending (a plain subagent line's attention).
  public var askingAgents: [String]
  public var settings: SessionSettings?
  public var checks: RemoteChecks?
  public var context: ContextUsage?
  public var usageVendor: CliAgent?
  /// Its page on the phone is its terminal (`showsTerminal`).
  public var terminal: Bool

  public init(
    id: String, worktreeId: String, kind: AgentKind, title: String, status: SessionStatus, starting: Bool = false,
    lastActivityAt: Double, currentAction: String? = nil, statusSince: Double? = nil, lastReply: String? = nil,
    agentSessionId: String? = nil, github: GitHubLink? = nil, dispatchedBy: String? = nil, askingAgents: [String] = [],
    settings: SessionSettings? = nil, checks: RemoteChecks? = nil, context: ContextUsage? = nil,
    usageVendor: CliAgent? = nil, terminal: Bool = false
  ) {
    self.id = id
    self.worktreeId = worktreeId
    self.kind = kind
    self.title = title
    self.status = status
    self.starting = starting
    self.lastActivityAt = lastActivityAt
    self.currentAction = currentAction
    self.statusSince = statusSince
    self.lastReply = lastReply
    self.agentSessionId = agentSessionId
    self.github = github
    self.dispatchedBy = dispatchedBy
    self.askingAgents = askingAgents
    self.settings = settings
    self.checks = checks
    self.context = context
    self.usageVendor = usageVendor
    self.terminal = terminal
  }

  /// `glyphStatus`: a starting agent counts as running.
  var glyph: SessionStatus { starting ? .running : status }
}

/// A git step under way that the phone draws as an exit (bridge.ts `RunningExit`).
public struct RemoteRunningExit: Hashable, Sendable {
  public var kind: RemoteExitKind
  /// The step's name.
  public var label: String
  /// The session's agent.
  public var agent: String

  public init(kind: RemoteExitKind, label: String, agent: String) {
    self.kind = kind
    self.label = label
    self.agent = agent
  }
}

/// An exit of Git · 变更 as the phone shows it (Figma 45I; PRD F16).
public struct RemoteExit: Hashable, Sendable {
  /// `open-pr`: the branch's PR is open and there is nothing to send. A move only the Mac runs is the chain's primary.
  public enum Kind: String, Hashable, Sendable {
    case main, pr
    case pushPr = "push-pr"
    case openPr = "open-pr"
    case pushBase = "push-base"
    case commit, sync, pull, push, handoff
    case `continue`, abort
  }

  public var kind: Kind
  public var label: String
  /// Why it cannot run now (UI copy), or nil.
  public var blocker: String?
  public var url: String?

  public var json: OrderedJSON {
    .fields([
      ("kind", .string(kind.rawValue)), ("label", .string(label)),
      ("blocker", blocker.map(OrderedJSON.string) ?? .null),
      ("url", url.map(OrderedJSON.string)),
    ])
  }
}

/// What 45I's bottom shows for a session's worktree.
public struct RemoteExits: Hashable, Sendable {
  public var primary: RemoteExit?
  public var secondary: RemoteExit?
  /// The branch's PR, for the PR line (a merged or closed one too).
  public var pr: (number: Int, state: String, url: String)?
  public var base: String?
  /// The base has branch protection on GitHub; nil when unknown.
  public var baseProtected: Bool?
  /// 归档 (PRD F15): why it cannot run now, or nil.
  public var archiveBlocker: String?

  public init(
    primary: RemoteExit?, secondary: RemoteExit?, pr: (number: Int, state: String, url: String)?, base: String?,
    baseProtected: Bool?, archiveBlocker: String?
  ) {
    self.primary = primary
    self.secondary = secondary
    self.pr = pr
    self.base = base
    self.baseProtected = baseProtected
    self.archiveBlocker = archiveBlocker
  }

  public static func == (a: Self, b: Self) -> Bool { a.json == b.json }
  public func hash(into hasher: inout Hasher) { hasher.combine(json) }

  public var json: OrderedJSON {
    .fields([
      ("primary", primary?.json ?? .null), ("secondary", secondary?.json ?? .null),
      (
        "pr",
        pr.map {
          .fields([("number", .number(Double($0.number))), ("state", .string($0.state)), ("url", .string($0.url))])
        } ?? .null
      ),
      ("base", base.map(OrderedJSON.string) ?? .null), ("baseProtected", baseProtected.map(OrderedJSON.bool) ?? .null),
      ("archive", .fields([("blocker", archiveBlocker.map(OrderedJSON.string) ?? .null)])),
    ])
  }
}

/// 新建会话's 模型 row (Figma 67A): the agent's models and the one a new session starts with.
public struct RemoteAgentModels: Hashable, Sendable {
  public var gui: Bool
  public var models: [GuiConfigValue]
  public var current: String?
  /// 思考程度 and 模式 (Figma B5): what a new session can start with (`startPicks`); nil leaves them out.
  public var efforts: [GuiConfigValue]?
  public var effort: String?
  public var permissions: [GuiConfigValue]?
  public var permission: GuiPermission?

  public var json: OrderedJSON {
    func list(_ values: [GuiConfigValue]) -> OrderedJSON {
      .array(values.map { .fields([("value", .string($0.value)), ("label", .string($0.label))]) })
    }
    return .fields([
      ("gui", .bool(gui)), ("models", list(models)), ("current", current.map(OrderedJSON.string)),
      ("efforts", efforts.map(list)), ("effort", effort.map(OrderedJSON.string)),
      ("permissions", permissions.map(list)), ("permission", permission.map { .string($0.rawValue) }),
    ])
  }

  /// 新建会话's 思考程度 and 模式 rows: the efforts the agent's launch takes and the levels its UI offers, each
  /// starting at what the agent last ran with when that is still offered.
  public mutating func startPicks(_ agent: CliAgent, ui: SessionUi, picks: GuiPicks?, lang: Lang) {
    let offered = LeaderPicks.efforts(agent)
    efforts = offered.map { GuiConfigValue(value: $0, label: GuiChat.effortLabel($0, lang: lang)) }
    effort = LeaderPicks.usedPick(picks?.effort, offered: offered)
    let levels = ui == .gui ? GuiAgents.guiPermissionLevels(agent) : AgentLaunch.cliPermissionLevels(agent)
    permissions = levels.map { GuiConfigValue(value: $0.rawValue, label: $0.label(lang)) }
    permission = picks?.permission.flatMap { levels.contains($0) ? $0 : nil }
  }
}

extension RemoteWindow {
  /// / 命令 for the phone (Figma C4): the agent's list as the composer's / menu has it, commands before skills.
  public static func commands(_ list: [GuiCommand]) -> OrderedJSON {
    let ordered = list.filter { $0.kind != .skill } + list.filter { $0.kind == .skill }
    return .fields([
      (
        "items",
        .array(
          ordered.prefix(500).map {
            .fields([
              ("name", .string($0.name)), ("description", .string($0.description)),
              ("hint", $0.argumentHint.flatMap { $0.isEmpty ? nil : .string($0) }),
              ("skill", .bool($0.kind == .skill)),
            ])
          })
      )
    ])
  }
}

/// The window's refusals and labels for the phone (handler.ts, exits.ts, bridge.ts, session-settings).
public enum RemoteWindowText: Hashable, Sendable {
  case noSession, exited, noProject, notInstalled, noBase, createFailed
  case readingPr, approveScript, notGit, exitUnavailable, exitRunning, exitEnded, cantCancel
  case noOption, refused, notOnPhone
  case afterTurn, notReady, unsentText, typingOnMac
  case noModel, modelPickerClosed, modelNotListed, modelNotSelected, modelNotChanged
  case noEffort, effortPickerClosed, effortUnread, effortNotChanged
  case noPermission, permissionUnread, permissionMissing

  public func text(_ lang: Lang) -> String {
    switch self {
    case .noSession: localized("会话不存在", lang)
    case .exited: localized("agent 已经退出", lang)
    case .noProject: localized("项目不存在", lang)
    case .notInstalled: localized("Mac 上没有安装这个智能体", lang)
    case .noBase: localized("找不到这个基线分支", lang)
    case .createFailed: localized("没能新建会话", lang)
    case .readingPr: localized("正在读取 PR…", lang)
    case .approveScript: localized("这个仓库的 archive 脚本要先在 Mac 上批准一次", lang)
    case .notGit: localized("不是 git 仓库", lang)
    case .exitUnavailable: localized("这个出口现在不能用", lang)
    case .exitRunning: localized("这个 worktree 已经有一步在进行", lang)
    case .exitEnded: localized("这个出口已经结束了", lang)
    case .cantCancel: localized("正在执行，不能取消", lang)
    case .noOption: localized("这个会话没有这个选项", lang)
    case .refused: localized("agent 没有接受这个设置", lang)
    case .notOnPhone: localized("这个会话不能在手机上改", lang)
    case .afterTurn: localized("这一轮结束后可以改", lang)
    case .notReady: localized("agent 还没准备好", lang)
    case .unsentText: localized("终端里有没发出的文字", lang)
    case .typingOnMac: localized("Mac 上正在输入", lang)
    case .noModel: localized("没有这个模型", lang)
    case .modelPickerClosed: localized("模型选择没有打开", lang)
    case .modelNotListed: localized("Claude 没有列出这个模型", lang)
    case .modelNotSelected: localized("没有选中这个模型", lang)
    case .modelNotChanged: localized("模型没有换成", lang)
    case .noEffort: localized("没有这个思考程度", lang)
    case .effortPickerClosed: localized("思考程度没有打开", lang)
    case .effortUnread: localized("没有读到现在的思考程度", lang)
    case .effortNotChanged: localized("思考程度没有换成", lang)
    case .noPermission: localized("没有这个权限", lang)
    case .permissionUnread: localized("没有读到现在的权限", lang)
    case .permissionMissing: localized("Claude 的权限里没有这一项", lang)
    }
  }

  /// 归档 stopped at the repository's script: the phone may not override it.
  public static func archiveAnyway(_ message: String, lang: Lang) -> String {
    localized("\(message)；可以在 Mac 上选择仍然归档", lang)
  }
}

public enum RemoteWindow {
  /// Whether a session has no conversation for the phone to read: Claude's and Codex's transcripts are (FeedHub), a GUI
  /// session's is the window's own; any other agent's terminal has only its screen.
  public static func showsTerminal(_ kind: AgentKind, gui: Bool) -> Bool {
    !gui && kind != .agent(.claude) && kind != .agent(.codex)
  }

  /// The most a group lists: the fold shows one level and the wire validates the same bound.
  static let maxMembers = 200

  /// Local folders never go to the phone (PRD F22): a worktree's or project's path in a message becomes `./` / its
  /// folder name, the longest folder first.
  public static func hidePaths(_ text: String, _ folders: [String]) -> String {
    let sorted = folders.filter { !$0.isEmpty }.enumerated().sorted {
      $0.element.utf16.count != $1.element.utf16.count
        ? $0.element.utf16.count > $1.element.utf16.count : $0.offset < $1.offset
    }.map(\.element)
    var out = text
    for folder in sorted {
      let units = Array(folder.utf16)
      let name = units.lastIndex(of: 0x2F).map { JSText.string(units[($0 + 1)...]) } ?? folder
      out = out.replacingOccurrences(of: folder + "/", with: "./", options: .literal)
        .replacingOccurrences(of: folder, with: name, options: .literal)
    }
    return out
  }

  /// An exit under way as the phone draws it (Figma 45J): one running step, no text to look at. `folders` are hidden.
  public static func ship(_ run: RemoteRunningExit, folders: [String] = []) -> RemoteShip {
    let label = hidePaths(run.label, folders).jsTruncated(300)
    return RemoteShip(
      kind: run.kind, title: label, agent: run.agent.jsTruncated(100), stage: .running,
      steps: [RemoteShip.Step(id: run.kind.rawValue, label: label, state: .working, note: nil)],
      texts: .init(commit: "", title: "", body: "", draft: false), fields: [], submitLabel: label, error: nil)
  }

  /// The git steps the phone shows as an exit in progress (bridge.ts `exitKind`): 合并, 创建 PR, 推送 to an open PR and
  /// 推送 of the base; nil for the rest.
  public static func runningExit(_ step: GitStepId, prOpen: Bool, agent: String, lang: Lang) -> RemoteRunningExit? {
    let kind: RemoteExitKind
    switch step {
    case .merge: kind = .main
    case .pr: kind = .pr
    case .pushBase: kind = .pushBase
    case .push where prOpen: kind = .pushPr
    default: return nil
    }
    let label =
      switch kind {
      case .main: localized("合并", lang)
      case .pr: localized("创建 PR", lang)
      case .pushPr, .pushBase: localized("推送", lang)
      }
    return RemoteRunningExit(kind: kind, label: label, agent: agent)
  }

  /// The desktop ring's figures; `high` is decided here, once, by the desktop's rule.
  public static func context(_ context: ContextUsage) -> RemoteContext {
    RemoteContext(
      percent: Swift.min(100, Swift.max(0, context.percent)), usedTokens: context.usedTokens,
      windowTokens: context.windowTokens,
      markPercent: Swift.min(100, Swift.max(0, UsageDisplay.contextMark(context))),
      high: UsageDisplay.contextHigh(context))
  }

  /// The vendor whose plan windows apply to a session (`sessionUsageVendor`): the agent running in it, else its own
  /// kind; none while it runs off the vendor's plan.
  public static func usageVendor(_ kind: AgentKind, running: CliAgent?, offPlan: Bool) -> CliAgent? {
    if offPlan { return nil }
    if let running { return running }
    guard case .agent(let agent) = kind, agent.isUsageVendor else { return nil }
    return agent
  }

  /// The plan vendors, in the 额度 page's order (`USAGE_VENDORS`).
  static let usageVendors: [CliAgent] = [.claude, .codex]

  /// One entry per plan vendor with live windows, one window per identity (minutes and scope), at most 8.
  public static func usage(_ usage: [CliAgent: VendorUsage], accounts: [CliAgent: UsageAccount], now: Double)
    -> [RemoteVendorUsage]
  {
    var out: [RemoteVendorUsage] = []
    for vendor in usageVendors {
      let status = UsageDisplay.vendorStatus(usage[vendor], account: accounts[vendor], now: now, lang: .en)
      if status.windows.isEmpty { continue }
      let plan = accounts[vendor]?.plan.flatMap { $0.isEmpty ? nil : UsageDisplay.planLabel($0) } ?? ""
      var seen: Set<String> = []
      let windows = status.windows.filter { seen.insert(SessionMeta.windowKey($0)).inserted }
      out.append(
        RemoteVendorUsage(
          vendor: vendor, plan: plan.isEmpty ? nil : plan,
          windows: windows.prefix(8).map {
            RemoteUsageWindow(
              minutes: Int($0.minutes), scope: $0.scope.flatMap { $0.isEmpty ? nil : $0.jsSlice(0, 40) },
              percent: Swift.min(100, Swift.max(0, $0.percent)), resetsAt: $0.resetsAt)
          }))
    }
    return out
  }

  /// The collaboration groups of the listed sessions (`remoteGroups`), counted by the sidebar's own rules.
  public static func groups(
    _ listed: [RemoteWindowSession], items: [String: [SideItem]], folders: [String: [String]] = [:]
  ) -> [String: RemoteGroup] {
    let byId = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let built = SessionGroups.build(
      listed.map { GroupSession(id: $0.id, status: $0.glyph, dispatchedBy: $0.dispatchedBy) },
      items: Dictionary(
        listed.map { ($0.id, SessionGroups.memberItems(asking: $0.askingAgents, items[$0.id] ?? [])) },
        uniquingKeysWith: { a, _ in a }))
    var out: [String: RemoteGroup] = [:]
    for (id, group) in built {
      func text(_ owner: String, _ value: String, _ max: Int) -> String {
        hidePaths(value, folders[owner] ?? []).jsTruncated(max)
      }
      var lines: [String: SideItem] = [:]
      for item in items[id] ?? [] where lines[item.id] == nil { lines[item.id] = item }
      var members: [RemoteMember] = group.children.compactMap { child in
        byId[child].map {
          RemoteMember(id: $0.id, kind: .session, title: text($0.id, $0.title, 500), status: $0.glyph, meta: nil)
        }
      }
      let phases = (items[id] ?? []).filter { $0.kind == .phase }
      for item in group.items {
        guard let line = lines[item.id] else { continue }
        let kind: RemoteMember.Kind =
          line.kind == .workflow ? .workflow : line.kind == .teammate ? .teammate : .subagent
        // A run's meta is the phase it is in; a subagent's and a teammate's is their model.
        let meta: String? =
          switch kind {
          case .workflow:
            phases.first {
              $0.id.jsStarts(with: "phase:\(line.id.jsDropFirst("workflow:".utf16.count)):") && $0.glyph == .running
            }?.title ?? line.right
          case .teammate: line.right
          default: line.model
          }
        members.append(
          RemoteMember(
            id: item.id, kind: kind, title: text(id, line.title, 500), status: item.status,
            meta: meta.flatMap { $0.isEmpty ? nil : text(id, $0, 200) }))
      }
      out[id] = RemoteGroup(
        total: group.total, counts: group.counts.map { ($0.status, $0.count) },
        members: Array(members.prefix(maxMembers)))
    }
    return out
  }

  /// What the window tells the phone server (`remoteSessions`): every project, and the agent sessions of worktrees
  /// that are not archived with what the phone row shows; for the Mac only, each session's folder and each root.
  /// `ships` / `endings`: exits under way and how the last one ended, by worktree path.
  public static func sessions(
    projects: [RemoteWindowProject], worktrees: [RemoteWindowWorktree], sessions: [RemoteWindowSession],
    ships: [String: RemoteRunningExit] = [:], endings: [String: String] = [:], items: [String: [SideItem]] = [:],
    usage: [RemoteVendorUsage] = []
  ) -> RemoteWindowSessions {
    var worktreeOf: [String: RemoteWindowWorktree] = [:]
    for w in worktrees where worktreeOf[w.id] == nil { worktreeOf[w.id] = w }
    var out = RemoteWindowSessions(usage: usage)
    var listed: [RemoteWindowSession] = []
    var hidden: [String: [String]] = [:]
    func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
    for s in sessions {
      guard let w = worktreeOf[s.worktreeId], !w.archived, case .agent = s.kind else { continue }
      var row = RemoteSession(
        id: s.id, projectId: w.projectId, title: s.title, agent: s.kind, status: s.status, activity: s.lastActivityAt,
        action: nonEmpty(s.currentAction), since: s.statusSince, branch: nonEmpty(w.branch),
        reply: nonEmpty(s.lastReply))
      row.settings = s.settings
      row.checks = s.checks
      row.context = s.context.map(context)
      row.usageVendor = s.usageVendor
      row.terminal = s.terminal
      let added = w.added ?? 0
      let removed = w.removed ?? 0
      if added + removed > 0 { row.stat = (added, removed) }
      row.github = s.github
      let root = projects.first { $0.id == w.projectId }?.rootPath ?? ""
      let ship = ships[w.path]
      if let ship { row.ship = self.ship(ship, folders: [w.path, root]) }
      if let ending = nonEmpty(endings[w.path]), ship == nil {
        row.shipNotice = hidePaths(ending, [w.path, root]).jsTruncated(300)
      }
      out.sessions.append(row)
      listed.append(s)
      hidden[s.id] = [w.path, root]
      out.folders[s.id] = RemoteSessionFolder(
        cwd: w.path, base: nonEmpty(w.baseBranch), agentSession: nonEmpty(s.agentSessionId))
    }
    let groups = groups(listed, items: items, folders: hidden)
    for i in out.sessions.indices { out.sessions[i].group = groups[out.sessions[i].id] }
    for p in projects {
      out.roots[p.id] = p.rootPath
      out.projects.append(RemoteProject(id: p.id, name: p.name))
    }
    return out
  }

  /// 新建会话's 模型 row (`agentModels`): what a session of the agent listed before, else what was asked of it, and the
  /// last pick when the list has it. None when it will not run as GUI.
  public static func agentModels(gui: Bool, picks: GuiPicks?, catalog: GuiModelCatalog?) -> RemoteAgentModels {
    guard gui else { return RemoteAgentModels(gui: false, models: []) }
    let listed = picks?.models.flatMap { $0.isEmpty ? nil : $0 }?.map {
      GuiConfigValue(value: $0.value, label: $0.label)
    }
    let models = listed ?? catalog?.models ?? []
    let current = picks?.model ?? catalog?.current
    return RemoteAgentModels(
      gui: true, models: models, current: current.flatMap { c in models.contains { $0.value == c } ? c : nil })
  }

  /// 这一轮跑过的检查 as the phone's 看板 · 进度 row draws it (`turnCheckView`'s view).
  public static func checks(_ view: TurnCheckView?) -> RemoteChecks? {
    guard let view else { return nil }
    return RemoteChecks(
      previousTurn: view.turn == .previous, edited: view.edited,
      kinds: view.kinds.compactMap { k in
        guard let kind = RemoteChecks.Kind(rawValue: k.kind.rawValue),
          let status = RemoteChecks.Status(rawValue: k.status.rawValue)
        else { return nil }
        return (kind, status)
      })
  }

  // MARK: - Exits (exits.ts)

  /// The git button's step each of the phone's exits runs.
  public static func step(_ kind: RemoteExitKind) -> GitStepId {
    switch kind {
    case .main: .merge
    case .pr: .pr
    case .pushPr: .push
    case .pushBase: .pushBase
    }
  }

  /// The next step as one only the Mac runs; nil: the phone runs it, or it is no exit.
  static func macMove(_ id: GitStepId) -> RemoteExit.Kind? {
    switch id {
    case .commit: .commit
    case .pull, .pullBase: .pull
    case .continue: .continue
    case .abort: .abort
    case .update: .sync
    case .resolve, .mergeRemote: .handoff
    default: nil
    }
  }

  /// The phone's two exits for the button's state (`exitsOf`). 归档 is its own button there. `folders` are hidden;
  /// `prUrl`: the open PR's link, once read.
  public static func exits(_ state: GitButtonState, folders: [String], prUrl: String?, lang: Lang) -> (
    RemoteExit?, RemoteExit?
  ) {
    func hide(_ text: String) -> String { hidePaths(text, folders) }
    func runnable(_ kind: RemoteExitKind) -> RemoteExit? {
      guard let step = GitButton.stepOf(state, step(kind)) else { return nil }
      // An empty blocker is none, as `step.blocker ? … : null` reads it.
      return RemoteExit(
        kind: RemoteExit.Kind(rawValue: kind.rawValue)!, label: step.label,
        blocker: step.blocker.flatMap { $0.isEmpty ? nil : hide($0) })
    }
    func onMac(_ kind: RemoteExit.Kind, _ primary: GitPrimary) -> RemoteExit {
      let place = localized("在 Mac 上\(primary.label)", lang)
      let line = primary.blocker ?? primary.hint
      return RemoteExit(
        kind: kind, label: primary.label,
        blocker: hide(!line.isEmpty && line != place ? localized("\(line)；\(place)", lang) : place))
    }
    func openPr() -> RemoteExit? {
      guard let step = GitButton.stepOf(state, .openPr) else { return nil }
      let url = prUrl.flatMap { $0.isEmpty ? nil : $0 }
      return RemoteExit(
        kind: .openPr, label: step.label, blocker: url == nil ? RemoteWindowText.readingPr.text(lang) : nil, url: url)
    }
    let primary = state.idle ? nil : state.primary
    let id = primary?.id
    func beside() -> RemoteExit? {
      if state.openPr != nil { return nil }
      if let merge = runnable(.main), merge.blocker == nil { return merge }
      if let pr = runnable(.pr), pr.blocker == nil { return pr }
      return nil
    }
    if id == .pushBase { return (runnable(.pushBase), nil) }
    if let primary, let mac = macMove(primary.id) { return (onMac(mac, primary), beside()) }
    if state.openPr != nil {
      if id == .push { return (runnable(.pushPr), nil) }
      return state.done ? (nil, nil) : (openPr(), nil)
    }
    if let primary, id == .push { return (onMac(.push, primary), beside()) }
    guard id == .merge || id == .pr else { return (nil, nil) }
    let first = runnable(id == .merge ? .main : .pr)
    let other = runnable(id == .merge ? .pr : .main)
    let onlyMerge = id == .merge && GitButton.stepOf(state, .pr)?.blocker != nil && other?.kind == .pr
    return (first, onlyMerge ? nil : other)
  }
}
