// Sessions as the phone sees them (PRD F22, Figma 45B) and what the window hands the phone server about them, with
// the field-by-field validation of src/shared/remote.ts `parseWindowSessions`. Each value writes the JSON the TS
// sends (`json`, its property order). Replayed against Vectors/remote.json.

public struct RemoteProject: Hashable, Sendable {
  public var id: String
  public var name: String

  public var json: OrderedJSON { .fields([("id", .string(id)), ("name", .string(name))]) }
}

public enum RemoteStepState: String, Hashable, Sendable {
  case pending, working, done, failed
}

/// An exit in progress (Figma 45J), from the window's Ship block state.
public struct RemoteShip: Hashable, Sendable {
  public struct Step: Hashable, Sendable {
    public var id: String
    public var label: String
    public var state: RemoteStepState
    public var note: String?
  }

  public struct Texts: Hashable, Sendable {
    public var commit: String
    public var title: String
    public var body: String
    public var draft: Bool
  }

  public struct Failure: Hashable, Sendable {
    public var step: String
    public var message: String
    public var output: String?
    public var conflicts: Bool
    public var pushRefused: Bool
    /// The pre-push review found a P0 / P1 and nothing was pushed.
    public var reviewStop: Bool
  }

  public enum Stage: String, Hashable, Sendable {
    case writing, glance, running
  }

  public var kind: RemoteExitKind
  public var title: String
  /// Who writes the text (Claude / Codex / …).
  public var agent: String
  public var stage: Stage
  public var steps: [Step]
  public var texts: Texts
  /// The glance's editable fields, top to bottom.
  public var fields: [RemoteShipField]
  public var submitLabel: String
  public var error: Failure?

  public var json: OrderedJSON {
    .fields([
      ("kind", .string(kind.rawValue)), ("title", .string(title)), ("agent", .string(agent)),
      ("stage", .string(stage.rawValue)),
      (
        "steps",
        .array(
          steps.map {
            .fields([
              ("id", .string($0.id)), ("label", .string($0.label)), ("state", .string($0.state.rawValue)),
              ("note", $0.note.map(OrderedJSON.string)),
            ])
          })
      ),
      (
        "texts",
        .fields([
          ("commit", .string(texts.commit)), ("title", .string(texts.title)), ("body", .string(texts.body)),
          ("draft", .bool(texts.draft)),
        ])
      ),
      ("fields", .strings(fields.map(\.rawValue))), ("submitLabel", .string(submitLabel)),
      (
        "error",
        error.map {
          .fields([
            ("step", .string($0.step)), ("message", .string($0.message)), ("output", $0.output.map(OrderedJSON.string)),
            ("conflicts", .bool($0.conflicts)), ("pushRefused", .bool($0.pushRefused)),
            ("reviewStop", $0.reviewStop ? .bool(true) : nil),
          ])
        } ?? .null
      ),
    ])
  }
}

/// 这一轮跑过的检查 as the phone's 看板 · 进度 row shows it.
public struct RemoteChecks: Hashable, Sendable {
  public enum Kind: String, CaseIterable, Hashable, Sendable {
    case test, lint, typecheck, build
  }

  public enum Status: String, Hashable, Sendable {
    case pass, fail, unknown
    case notRun = "not-run"
  }

  public var previousTurn: Bool
  /// Phones built before 2026-12-06 decode it as required: kept until the protocol is raised.
  public var edited: Bool
  public var kinds: [(kind: Kind, status: Status)]

  public static func == (a: Self, b: Self) -> Bool {
    a.previousTurn == b.previousTurn && a.edited == b.edited && a.kinds.elementsEqual(b.kinds) { $0 == $1 }
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(previousTurn)
    hasher.combine(edited)
    for k in kinds {
      hasher.combine(k.kind)
      hasher.combine(k.status)
    }
  }

  public var json: OrderedJSON {
    .fields([
      ("turn", .string(previousTurn ? "previous" : "current")), ("edited", .bool(edited)),
      (
        "kinds",
        .array(kinds.map { .fields([("kind", .string($0.kind.rawValue)), ("status", .string($0.status.rawValue))]) })
      ),
    ])
  }
}

/// One session's context window. `high` is worked out on the Mac; the phone never re-derives it.
public struct RemoteContext: Hashable, Sendable {
  public var percent: Double
  public var usedTokens: Double?
  public var windowTokens: Double?
  public var markPercent: Double?
  public var high: Bool

  public var json: OrderedJSON {
    .fields([
      ("percent", .number(percent)), ("usedTokens", usedTokens.map(OrderedJSON.number)),
      ("windowTokens", windowTokens.map(OrderedJSON.number)), ("markPercent", markPercent.map(OrderedJSON.number)),
      ("high", .bool(high)),
    ])
  }
}

/// One plan window of a vendor.
public struct RemoteUsageWindow: Hashable, Sendable {
  public var minutes: Int
  public var scope: String?
  public var percent: Double
  public var resetsAt: Double?
}

/// A vendor that has live plan windows; the phone matches a session to it by its agent.
public struct RemoteVendorUsage: Hashable, Sendable {
  public var vendor: CliAgent
  public var plan: String?
  public var windows: [RemoteUsageWindow]

  public var json: OrderedJSON {
    .fields([
      ("vendor", .string(vendor.rawValue)), ("plan", plan.map(OrderedJSON.string)),
      (
        "windows",
        .array(
          windows.map {
            .fields([
              ("minutes", .number(Double($0.minutes))), ("scope", $0.scope.map(OrderedJSON.string)),
              ("percent", .number($0.percent)), ("resetsAt", $0.resetsAt.map(OrderedJSON.number)),
            ])
          })
      ),
    ])
  }
}

/// A member of a collaboration group as one line of the phone's fold.
public struct RemoteMember: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case session, subagent, teammate, workflow
  }

  public var id: String
  public var kind: Kind
  public var title: String
  public var status: SessionStatus
  public var meta: String?
}

/// The members of a session, counted on the Mac.
public struct RemoteGroup: Hashable, Sendable {
  public var total: Int
  public var counts: [(status: SessionStatus, count: Int)]
  public var members: [RemoteMember]

  public static func == (a: Self, b: Self) -> Bool {
    a.total == b.total && a.members == b.members && a.counts.elementsEqual(b.counts) { $0 == $1 }
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(total)
    hasher.combine(members)
    for c in counts {
      hasher.combine(c.status)
      hasher.combine(c.count)
    }
  }

  public var json: OrderedJSON {
    .fields([
      ("total", .number(Double(total))),
      (
        "counts",
        .array(counts.map { .fields([("status", .string($0.status.rawValue)), ("count", .number(Double($0.count)))]) })
      ),
      (
        "members",
        .array(
          members.map {
            .fields([
              ("id", .string($0.id)), ("kind", .string($0.kind.rawValue)), ("title", .string($0.title)),
              ("status", .string($0.status.rawValue)), ("meta", $0.meta.map(OrderedJSON.string)),
            ])
          })
      ),
    ])
  }
}

/// One row of the phone's session list (Figma 45B).
public struct RemoteSession: Hashable, Sendable {
  public var id: String
  public var projectId: String
  public var title: String
  public var agent: AgentKind
  public var status: SessionStatus
  public var activity: Double
  /// 当前动作, or what the session waits for.
  public var action: String?
  /// Epoch ms the status began.
  public var since: Double?
  public var branch: String?
  public var model: String?
  /// One line of the last reply.
  public var reply: String?
  public var ship: RemoteShip?
  public var shipNotice: String?
  public var settings: SessionSettings?
  public var checks: RemoteChecks?
  public var stat: (added: Int, removed: Int)?
  public var github: GitHubLink?
  public var usageVendor: CliAgent?
  public var group: RemoteGroup?
  public var context: RemoteContext?
  /// A terminal session with no conversation to read: the phone shows its terminal.
  public var terminal = false

  public static func == (a: Self, b: Self) -> Bool { a.json == b.json }
  public func hash(into hasher: inout Hasher) { hasher.combine(json) }

  public var json: OrderedJSON {
    func str(_ s: String?) -> OrderedJSON? { s.map(OrderedJSON.string) }
    return .fields([
      ("id", .string(id)), ("projectId", .string(projectId)), ("title", .string(title)),
      ("agent", .string(agent.rawValue)), ("status", .string(status.rawValue)), ("activity", .number(activity)),
      ("action", str(action)), ("since", since.map(OrderedJSON.number)), ("branch", str(branch)),
      ("model", str(model)), ("reply", str(reply)), ("ship", ship?.json), ("shipNotice", str(shipNotice)),
      ("settings", settings?.json), ("checks", checks?.json),
      (
        "stat",
        stat.map { .fields([("added", .number(Double($0.added))), ("removed", .number(Double($0.removed)))]) }
      ),
      ("github", github?.remoteJSON), ("usageVendor", str(usageVendor?.rawValue)), ("group", group?.json),
      ("context", context?.json), ("terminal", terminal ? .bool(true) : nil),
    ])
  }
}

/// Where a session runs, for the Mac only (git and the transcript read it; the phone never sees local paths).
public struct RemoteSessionFolder: Hashable, Sendable {
  public var cwd: String
  public var base: String?
  /// The agent's own conversation id: finds the transcript before any hook named it.
  public var agentSession: String?

  public var json: OrderedJSON {
    .fields([
      ("cwd", .string(cwd)), ("base", base.map(OrderedJSON.string)),
      ("agentSession", agentSession.map(OrderedJSON.string)),
    ])
  }
}

/// What the window sends: the phone's list plus, for the Mac only, each session's folder and each project's root.
public struct RemoteWindowSessions: Hashable, Sendable {
  public var projects: [RemoteProject]
  public var sessions: [RemoteSession]
  public var folders: JSRecord<RemoteSessionFolder>
  public var roots: JSRecord<String>
  public var usage: [RemoteVendorUsage]

  public init(
    projects: [RemoteProject] = [], sessions: [RemoteSession] = [], folders: JSRecord<RemoteSessionFolder> = .init(),
    roots: JSRecord<String> = .init(), usage: [RemoteVendorUsage] = []
  ) {
    self.projects = projects
    self.sessions = sessions
    self.folders = folders
    self.roots = roots
    self.usage = usage
  }

  /// What the phone's `sessions` event carries (no folders, no roots).
  public var list: OrderedJSON {
    .fields([
      ("projects", .array(projects.map(\.json))), ("sessions", .array(sessions.map(\.json))),
      ("usage", usage.isEmpty ? nil : .array(usage.map(\.json))),
    ])
  }

  public var json: OrderedJSON {
    .fields([
      ("projects", .array(projects.map(\.json))), ("sessions", .array(sessions.map(\.json))),
      ("folders", folders.json(\.json)), ("roots", roots.json { .string($0) }),
      ("usage", usage.isEmpty ? nil : .array(usage.map(\.json))),
    ])
  }
}

extension Remote {
  static func isCount(_ v: OrderedJSON?) -> Int? {
    guard let n = RemoteCheck.safeInteger(v), n >= 0, n < 1_000_000_000 else { return nil }
    return n
  }

  static func clampPercent(_ v: OrderedJSON?) -> Double? {
    guard let n = JSCheck.finite(v) else { return nil }
    return Swift.min(100, Swift.max(0, n))
  }

  static func tokenCount(_ v: OrderedJSON?) -> Double? {
    guard let n = JSCheck.finite(v), n >= 0, n < 1e12 else { return nil }
    return JSCheck.round(n)
  }

  static func windowChecks(_ raw: OrderedJSON?) -> RemoteChecks? {
    guard let c = raw?.object, c["turn"] == .string("current") || c["turn"] == .string("previous"),
      let edited = c["edited"]?.bool, let list = c["kinds"]?.array, list.count <= RemoteChecks.Kind.allCases.count
    else { return nil }
    var kinds: [(kind: RemoteChecks.Kind, status: RemoteChecks.Status)] = []
    for item in list {
      guard let kind = item.object?["kind"]?.string.flatMap(RemoteChecks.Kind.init(rawValue:)),
        let status = item.object?["status"]?.string.flatMap(RemoteChecks.Status.init(rawValue:))
      else { return nil }
      kinds.append((kind, status))
    }
    return RemoteChecks(previousTurn: c["turn"] == .string("previous"), edited: edited, kinds: kinds)
  }

  static func windowStat(_ raw: OrderedJSON?) -> (added: Int, removed: Int)? {
    guard let s = raw?.object, let added = isCount(s["added"]), let removed = isCount(s["removed"]),
      added + removed != 0
    else { return nil }
    return (added, removed)
  }

  static func windowShip(_ raw: OrderedJSON?) -> RemoteShip? {
    let v = raw?.object
    guard let v, let t = v["texts"]?.object, let kind = v["kind"]?.string.flatMap(RemoteExitKind.init(rawValue:)),
      let stage = v["stage"]?.string.flatMap(RemoteShip.Stage.init(rawValue:)),
      let title = RemoteCheck.text(v["title"], 300), let agent = RemoteCheck.text(v["agent"], 100),
      let submitLabel = RemoteCheck.text(v["submitLabel"], 100), let rawSteps = v["steps"]?.array,
      rawSteps.count <= 12, let rawFields = v["fields"]?.array
    else { return nil }
    let fields = rawFields.compactMap { $0.string.flatMap(RemoteShipField.init(rawValue:)) }
    guard fields.count == rawFields.count else { return nil }
    var steps: [RemoteShip.Step] = []
    for raw in rawSteps {
      let step = raw.object
      let label = RemoteCheck.text(step?["label"], 300)
      let note = RemoteCheck.optText(step?["note"], 300)
      guard let step, let id = step["id"]?.string, let label,
        let state = step["state"]?.string.flatMap(RemoteStepState.init(rawValue:)), !note.isInvalid
      else { return nil }
      steps.append(
        RemoteShip.Step(
          id: id.jsSlice(0, 20), label: label, state: state, note: note.value.flatMap { $0.isEmpty ? nil : $0 }))
    }
    guard let commit = RemoteCheck.text(t["commit"], shipText.commit),
      let shipTitle = RemoteCheck.text(t["title"], shipText.title),
      let body = RemoteCheck.text(t["body"], shipText.body), let draft = t["draft"]?.bool
    else { return nil }
    var error: RemoteShip.Failure?
    if v["error"] != .null {
      let e = v["error"]?.object
      let message = RemoteCheck.text(e?["message"], 2000)
      let output = RemoteCheck.optText(e?["output"], 8000)
      guard let e, let step = e["step"]?.string, let message, !output.isInvalid else { return nil }
      error = RemoteShip.Failure(
        step: step.jsSlice(0, 20), message: message, output: output.value.flatMap { $0.isEmpty ? nil : $0 },
        conflicts: e["conflicts"] == .bool(true), pushRefused: e["pushRefused"] == .bool(true),
        reviewStop: e["reviewStop"] == .bool(true))
    }
    return RemoteShip(
      kind: kind, title: title, agent: agent, stage: stage, steps: steps,
      texts: .init(commit: commit, title: shipTitle, body: body, draft: draft), fields: fields,
      submitLabel: submitLabel, error: error)
  }

  static func windowContext(_ raw: OrderedJSON?) -> RemoteContext? {
    let c = raw?.object
    guard let c, let percent = clampPercent(c["percent"]), let high = c["high"]?.bool else { return nil }
    return RemoteContext(
      percent: percent, usedTokens: tokenCount(c["usedTokens"]), windowTokens: tokenCount(c["windowTokens"]),
      markPercent: clampPercent(c["markPercent"]), high: high)
  }

  /// The vendors' plan windows; a vendor or window that does not validate is left out, at most 4 vendors of 8 windows.
  static func windowUsage(_ raw: OrderedJSON?) -> [RemoteVendorUsage] {
    guard let list = raw?.array else { return [] }
    var out: [RemoteVendorUsage] = []
    for item in list.prefix(4) {
      guard let v = item.object, let vendor = v["vendor"]?.string.flatMap(CliAgent.init(rawValue:)),
        vendor.isUsageVendor, let rawWindows = v["windows"]?.array
      else { continue }
      let plan = RemoteCheck.optText(v["plan"], 40).value.flatMap { $0.isEmpty ? nil : $0 }
      var windows: [RemoteUsageWindow] = []
      for raw in rawWindows.prefix(8) {
        let w = raw.object
        let scope = RemoteCheck.optText(w?["scope"], 40)
        let resetsAt = RemoteCheck.optTime(w?["resetsAt"])
        guard w != nil, let percent = clampPercent(w?["percent"]), !scope.isInvalid, !resetsAt.isInvalid,
          let minutes = RemoteCheck.safeInteger(w?["minutes"]), minutes > 0, minutes <= 525_600
        else { continue }
        windows.append(
          RemoteUsageWindow(
            minutes: minutes, scope: scope.value.flatMap { $0.isEmpty ? nil : $0 }, percent: percent,
            resetsAt: resetsAt.value))
      }
      if !windows.isEmpty { out.append(RemoteVendorUsage(vendor: vendor, plan: plan, windows: windows)) }
    }
    return out
  }

  static let maxMembers = 200

  static func windowGroup(_ raw: OrderedJSON?) -> RemoteGroup? {
    guard let g = raw?.object, let total = isCount(g["total"]), total <= 10_000, let rawCounts = g["counts"]?.array,
      rawCounts.count <= SessionStatus.allCases.count, let rawMembers = g["members"]?.array,
      rawMembers.count <= maxMembers
    else { return nil }
    var counts: [(status: SessionStatus, count: Int)] = []
    for item in rawCounts {
      guard let status = item.object?["status"]?.string.flatMap(SessionStatus.init(rawValue:)),
        let count = isCount(item.object?["count"]), count <= 10_000
      else { return nil }
      counts.append((status, count))
    }
    var members: [RemoteMember] = []
    for item in rawMembers {
      let m = item.object
      let meta = RemoteCheck.optText(m?["meta"], 200)
      guard let m, let id = m["id"]?.string, (1...300).contains(id.jsLength),
        let title = RemoteCheck.text(m["title"], 500), !meta.isInvalid,
        let kind = m["kind"]?.string.flatMap(RemoteMember.Kind.init(rawValue:)),
        let status = m["status"]?.string.flatMap(SessionStatus.init(rawValue:))
      else { return nil }
      members.append(
        RemoteMember(
          id: id, kind: kind, title: title, status: status, meta: meta.value.flatMap { $0.isEmpty ? nil : $0 })
      )
    }
    return RemoteGroup(total: total, counts: counts, members: members)
  }

  static func windowSession(_ raw: OrderedJSON) -> RemoteSession? {
    guard let s = raw.object, let id = RemoteCheck.id(s["id"]), let projectId = RemoteCheck.id(s["projectId"]),
      let status = s["status"]?.string.flatMap(SessionStatus.init(rawValue:)),
      let agent = s["agent"]?.string.flatMap(AgentKind.init(rawValue:))
    else { return nil }
    let action = RemoteCheck.optText(s["action"], 500)
    let since = RemoteCheck.optTime(s["since"])
    let branch = RemoteCheck.optText(s["branch"], 300)
    let model = RemoteCheck.optText(s["model"], 100)
    let reply = RemoteCheck.optText(s["reply"], 1000)
    guard let title = RemoteCheck.text(s["title"], 500), let activity = RemoteCheck.optTime(s["activity"]).value,
      !action.isInvalid, !since.isInvalid, !branch.isInvalid, !model.isInvalid, !reply.isInvalid
    else { return nil }
    var out = RemoteSession(
      id: id, projectId: projectId, title: title, agent: agent, status: status, activity: activity,
      action: action.value, since: since.value, branch: branch.value, model: model.value, reply: reply.value)
    if s["ship"] != nil {
      guard let ship = windowShip(s["ship"]) else { return nil }
      out.ship = ship
    }
    let notice = RemoteCheck.optText(s["shipNotice"], 300)
    if notice.isInvalid { return nil }
    out.shipNotice = notice.value.flatMap { $0.isEmpty ? nil : $0 }
    // Settings, checks, size, link, vendor, group and context that do not validate are left off; the session shows.
    if s["settings"] != nil { out.settings = SessionSettings.parse(s["settings"]) }
    if s["checks"] != nil { out.checks = windowChecks(s["checks"]) }
    if s["stat"] != nil { out.stat = windowStat(s["stat"]) }
    if s["github"] != nil { out.github = GitHubLink.parse(s["github"]) }
    out.usageVendor = s["usageVendor"]?.string.flatMap(CliAgent.init(rawValue:)).flatMap { $0.isUsageVendor ? $0 : nil }
    out.terminal = s["terminal"] == .bool(true)
    if s["group"] != nil { out.group = windowGroup(s["group"]) }
    if s["context"] != nil { out.context = windowContext(s["context"]) }
    return out
  }

  /// The window's session list, validated field by field. An entry that does not validate is left out (a session
  /// whose folder is not an absolute path), not the whole list.
  public static func parseWindowSessions(_ raw: OrderedJSON?) -> RemoteWindowSessions? {
    guard let v = raw?.object, let rawProjects = v["projects"]?.array, let rawSessions = v["sessions"]?.array,
      let rawFolders = v["folders"]?.object, rawProjects.count <= 500, rawSessions.count <= 2000
    else { return nil }
    var projects: [RemoteProject] = []
    for p in rawProjects {
      guard let r = p.object, let id = RemoteCheck.id(r["id"]), let name = RemoteCheck.text(r["name"], 300) else {
        continue
      }
      projects.append(RemoteProject(id: id, name: name))
    }
    var folders = JSRecord<RemoteSessionFolder>()
    for (id, f) in rawFolders.entries {
      guard RemoteCheck.id(.string(id)) != nil, let r = f.object, let cwd = RemoteCheck.absolute(r["cwd"]), !cwd.isEmpty
      else { continue }
      let base = RemoteCheck.optText(r["base"], 300)
      let agentSession: Opt<String> =
        r["agentSession"] == nil ? .absent : RemoteCheck.id(r["agentSession"]).map(Opt.value) ?? .invalid
      if base.isInvalid || agentSession.isInvalid { continue }
      folders[id] = RemoteSessionFolder(
        cwd: cwd, base: base.value.flatMap { $0.isEmpty ? nil : $0 }, agentSession: agentSession.value)
    }
    // A session the Mac cannot place is no use to the phone (no transcript, no git).
    let sessions = rawSessions.compactMap(windowSession).filter { folders[$0.id] != nil }
    var roots = JSRecord<String>()
    for (id, root) in v["roots"]?.object?.entries ?? [] {
      if RemoteCheck.id(.string(id)) != nil, let path = RemoteCheck.absolute(root) { roots[id] = path }
    }
    return RemoteWindowSessions(
      projects: projects, sessions: sessions, folders: folders, roots: roots, usage: windowUsage(v["usage"]))
  }
}
