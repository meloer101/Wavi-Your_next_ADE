// 自动领取 GitHub issue (PRD F26): validation of `<userData>/issue-watch.json`, of gh's `issue list` output and of what
// the window sends, and the file's bytes — the validation half of src/shared/issue-watch.ts. Inputs are JSON with
// JavaScript's semantics (OrderedJSON); every object is written with the TS module's key order, so a file read and
// written back is byte for byte what the TS app writes (`JSON.stringify(…, null, 1)`). Known difference: the TS watcher
// appends the keys a move adds (`{ ...record, ...patch }`) after the existing ones until the next load; Swift always
// writes the order a load gives. Replayed against Vectors/issue-watch.json.
import Foundation

/// What issue-watch.json holds. Unknown or malformed entries are dropped, never half-read.
public struct IssueWatchFileData: Hashable, Sendable {
  public var settings: IssueWatchSettings
  public var projects: [IssueWatchProjectSettings]
  public var issues: [IssueRecord]

  public init(settings: IssueWatchSettings, projects: [IssueWatchProjectSettings], issues: [IssueRecord]) {
    self.settings = settings
    self.projects = projects
    self.issues = issues
  }

  public static let empty = IssueWatchFileData(settings: IssueWatch.parseSettings(nil), projects: [], issues: [])

  /// The file's text: `JSON.stringify({ version: 1, settings, projects, issues }, null, 1)`.
  public var fileText: String {
    OrderedJSON.object(
      JSONObject([
        ("version", .number(1)), ("settings", settings.json), ("projects", .array(projects.map(\.json))),
        ("issues", .array(issues.map(\.json))),
      ])
    ).stringify(indent: 1)
  }
}

extension IssueWatch {
  // MARK: Value checks (JavaScript semantics: UTF-16 lengths, JS whitespace)

  /// A non-empty, control-free string of at most `max` units, trimmed.
  static func line(_ raw: OrderedJSON?, _ max: Int) -> String? {
    guard let s = raw?.string, s.utf16.count <= max, !s.utf16.contains(where: { $0 < 32 || $0 == 127 }) else {
      return nil
    }
    let trimmed = JSText.trim(s)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// An integer number in `min…max`.
  static func count(_ raw: OrderedJSON?, _ min: Double, _ max: Double) -> Int? {
    guard let n = raw?.number, JSCheck.isInteger(n), n >= min, n <= max else { return nil }
    return Int(n)
  }

  /// gh prints times as ISO strings; epoch ms out, or nil.
  static func isoTime(_ raw: OrderedJSON?) -> Double? {
    guard let s = raw?.string, let ms = JSDate.parse(s), ms >= 0 else { return nil }
    return ms
  }

  static func ghText(_ raw: OrderedJSON?, _ max: Int) -> [UInt16] {
    guard let s = raw?.string else { return [] }
    return Array(IssueWatchGitHubText.stripControl(s).utf16.prefix(max))
  }

  /// `ghText(raw, max).replace(/\s+/g, ' ').trim()`.
  static func ghLine(_ raw: OrderedJSON?, _ max: Int) -> String {
    JSText.string(JSText.collapseWhitespace(ghText(raw, max)))
  }

  static func loginOf(_ raw: OrderedJSON?) -> String {
    guard let object = raw?.object else { return "" }
    return ghLine(object["login"], 100)
  }

  /// Label names or assignee logins, at most 20 each.
  static func names(_ raw: OrderedJSON?, key: String) -> [String] {
    guard let items = raw?.array else { return [] }
    return items.prefix(20).map { item in item.object.map { ghLine($0[key], 100) } ?? "" }.filter { !$0.isEmpty }
  }

  /// An absolute path main will run something in (a worktree).
  static func absolutePath(_ raw: OrderedJSON?) -> String? {
    guard let s = raw?.string, s.jsStarts(with: "/"), s.utf16.count <= 4096, !s.utf16.contains(0) else { return nil }
    return s
  }

  /// `/^https:\/\/\S+$/` and at most MAX_URL units.
  static func isIssueUrl(_ s: String) -> Bool {
    let units = Array(s.utf16)
    guard units.count <= maxUrl, s.jsStarts(with: "https://"), units.count > 8 else { return false }
    return !units.dropFirst(8).contains(where: JSText.isWhitespace)
  }

  /// `[A-Za-z0-9.-]`.
  static func hostUnit(_ u: UInt16) -> Bool { JSCheck.isAlnum(u) || u == 0x2E || u == 0x2D }

  /// `[A-Za-z0-9_.-]`.
  static func segmentUnit(_ u: UInt16) -> Bool { hostUnit(u) || u == 0x5F }

  /// `host/owner/name` (a GitHub repository), as `repoArg` builds it.
  public static func isIssueRepo(_ raw: OrderedJSON?) -> Bool {
    guard let s = raw?.string, s.utf16.count <= 400 else { return false }
    return isRepoText(s)
  }

  static func isRepoText(_ s: String) -> Bool {
    let parts = Array(s.utf16).split(separator: 0x2F, omittingEmptySubsequences: false)
    guard parts.count == 3 else { return false }
    return JSCheck.matches(JSText.string(parts[0]), all: hostUnit, min: 1, max: 253)
      && JSCheck.matches(JSText.string(parts[1]), all: segmentUnit, min: 1, max: 100)
      && JSCheck.matches(JSText.string(parts[2]), all: segmentUnit, min: 1, max: 100)
  }

  /// `host/owner/repo#n`: one issue, once.
  public static func isIssueKey(_ raw: OrderedJSON?) -> Bool {
    guard let s = raw?.string else { return false }
    let parts = Array(s.utf16).split(separator: 0x23, omittingEmptySubsequences: false)
    guard parts.count == 2, isRepoText(JSText.string(parts[0])) else { return false }
    let digits = JSText.string(parts[1])
    return JSCheck.matches(digits, first: { (0x31...0x39).contains($0) }, rest: JSCheck.isDigit, maxRest: 9)
  }

  // MARK: gh output

  /// `gh issue list --json …` → the open issues, newest first as gh sorted them; anything malformed is skipped.
  public static func parseDiscoveredIssues(_ json: OrderedJSON?) -> [DiscoveredIssue] {
    guard let items = json?.array else { return [] }
    return items.prefix(500).compactMap { raw in
      guard let r = raw.object else { return nil }
      let number = count(r["number"], 1, 1e9)
      let createdAt = isoTime(r["createdAt"])
      let updatedAt = isoTime(r["updatedAt"]) ?? createdAt
      let author = r["author"] == nil ? "" : loginOf(r["author"])
      let title = ghLine(r["title"], maxTitle)
      let url = r["url"]?.string.flatMap { isIssueUrl($0) ? $0 : nil } ?? ""
      guard let number, let createdAt, let updatedAt, !title.isEmpty, !author.isEmpty else { return nil }
      return DiscoveredIssue(
        number: number, title: title, url: url, author: author, labels: names(r["labels"], key: "name"),
        assignees: names(r["assignees"], key: "login"), createdAt: createdAt, updatedAt: updatedAt)
    }
  }

  // MARK: The file and the window's payloads

  public static func parseSettings(_ raw: OrderedJSON?) -> IssueWatchSettings {
    let r = raw?.object
    return IssueWatchSettings(
      intervalMinutes: count(r?["intervalMinutes"], Double(minIntervalMinutes), Double(maxIntervalMinutes))
        ?? defaultIntervalMinutes,
      concurrent: count(r?["concurrent"], Double(minConcurrent), Double(maxConcurrent)) ?? defaultConcurrent,
      daily: count(r?["daily"], Double(minDaily), Double(maxDaily)) ?? defaultDaily)
  }

  /// A project's settings from the file; nil when anything is off.
  public static func parseProject(_ raw: OrderedJSON?) -> IssueWatchProjectSettings? {
    guard let r = raw?.object, let projectId = line(r["projectId"], maxToken), let draft = parseProjectDraft(raw)
    else { return nil }
    let when = r["enabledAt"]
    var enabledAt: Double? = nil
    if let when, when != .null {
      guard let t = JSCheck.time(when) else { return nil }
      enabledAt = t
    }
    return IssueWatchProjectSettings(projectId: projectId, enabledAt: enabledAt, draft: draft)
  }

  /// What the settings row sends; nil when anything is off, or the agent cannot be watched.
  public static func parseProjectDraft(_ raw: OrderedJSON?) -> IssueWatchProjectDraft? {
    guard let r = raw?.object, let enabled = r["enabled"]?.bool,
      let mode = r["mode"]?.string.flatMap(IssueWatchMode.init(rawValue:)),
      let agent = r["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
      let ui = r["ui"]?.string.flatMap(SessionUi.init(rawValue:))
    else { return nil }
    // 自动领取 waits for a turn to end: a CLI that only reports its title cannot be watched (PRD F26). A GUI session can.
    if ui == .cli && agent.spec.status == .title { return nil }
    guard let label = line(r["label"], maxLabel) else { return nil }
    // `undefined` or '' is none; anything else has to be a valid line.
    func optional(_ value: OrderedJSON?, _ max: Int) -> (valid: Bool, text: String?) {
      if value == nil || value == .string("") { return (true, nil) }
      let text = line(value, max)
      return (text != nil, text)
    }
    let model = optional(r["model"], maxModel)
    let accept = optional(r["accept"], maxAcceptCommand)
    guard model.valid, accept.valid else { return nil }
    var permission: GuiPermission? = nil
    if let value = r["permission"], value != .null {
      guard let parsed = value.string.flatMap(GuiPermission.init(rawValue:)) else { return nil }
      permission = parsed
    }
    return IssueWatchProjectDraft(
      enabled: enabled, mode: mode, label: label, agent: agent, ui: ui, model: model.text, permission: permission,
      accept: accept.text)
  }

  public static func parseAcceptance(_ raw: OrderedJSON?) -> IssueAcceptance? {
    guard let r = raw?.object, let at = JSCheck.time(r["at"]), let rounds = count(r["rounds"], 0, Double(maxFixRounds)),
      let command = line(r["command"], maxAcceptCommand), let passed = r["passed"]?.bool
    else { return nil }
    var output: String? = nil
    if let value = r["output"] {
      guard let s = value.string, s.utf16.count <= maxAcceptOutput else { return nil }
      output = s.isEmpty ? nil : s
    }
    return IssueAcceptance(passed: passed, command: command, at: at, output: output, rounds: rounds)
  }

  /// `/^[0-9a-f]{7,64}$/i`.
  static func isMergeHash(_ s: String) -> Bool {
    JSCheck.matches(
      s, all: { JSCheck.isDigit($0) || (0x61...0x66).contains($0) || (0x41...0x46).contains($0) }, min: 7, max: 64)
  }

  public static func parseApproval(_ raw: OrderedJSON?) -> IssueApproval? {
    guard let r = raw?.object, let merge = r["merge"]?.string, isMergeHash(merge),
      let commits = count(r["commits"], 0, 100_000), let at = JSCheck.time(r["at"])
    else { return nil }
    return IssueApproval(merge: merge, commits: commits, at: at)
  }

  public static func parseIssueRecord(_ raw: OrderedJSON?) -> IssueRecord? {
    guard let r = raw?.object, isIssueKey(r["key"]), isIssueRepo(r["repo"]), let key = r["key"]?.string,
      let repo = r["repo"]?.string
    else { return nil }
    guard let projectId = line(r["projectId"], maxToken), let title = line(r["title"], maxTitle),
      let url = r["url"]?.string, isIssueUrl(url), let author = line(r["author"], 100),
      let number = count(r["number"], 1, 1e9), let createdAt = JSCheck.time(r["createdAt"]),
      let claimedAt = JSCheck.time(r["claimedAt"]), let rounds = count(r["rounds"], 0, Double(maxFixRounds))
    else { return nil }
    guard let state = r["state"]?.string.flatMap(IssueState.init(rawValue:)) else { return nil }
    var record = IssueRecord(
      key: key, projectId: projectId, repo: repo, number: number, title: title, url: url, author: author,
      createdAt: createdAt, claimedAt: claimedAt, state: state, rounds: rounds)
    if let value = r["sessionId"] {
      guard let sessionId = line(value, 100) else { return nil }
      record.sessionId = sessionId
    }
    if let value = r["worktree"] {
      guard let worktree = absolutePath(value) else { return nil }
      record.worktree = worktree
    }
    if let value = r["fixSentAt"] {
      guard let fixSentAt = JSCheck.time(value) else { return nil }
      record.fixSentAt = fixSentAt
    }
    if let value = r["acceptance"] {
      guard let acceptance = parseAcceptance(value) else { return nil }
      record.acceptance = acceptance
    }
    if let value = r["approval"] {
      guard let approval = parseApproval(value) else { return nil }
      record.approval = approval
    }
    record.droppedBy = r["droppedBy"]?.string.flatMap(IssueDropReason.init(rawValue:))
    record.authorCanWrite = r["authorCanWrite"]?.bool
    return record
  }

  public static func parseFile(_ raw: OrderedJSON?) -> IssueWatchFileData {
    let r = raw?.object
    let projects = (r?["projects"]?.array ?? []).compactMap(parseProject)
    var seen = Set<[UInt16]>()
    var issues: [IssueRecord] = []
    for item in r?["issues"]?.array ?? [] {
      guard let issue = parseIssueRecord(item), seen.insert(Array(issue.key.utf16)).inserted else { continue }
      issues.append(issue)
    }
    return IssueWatchFileData(
      settings: parseSettings(r?["settings"]), projects: projects, issues: Array(issues.prefix(maxIssues)))
  }

  /// Validates the window's report; nil when anything is off.
  public static func parseReport(_ raw: OrderedJSON?) -> IssueWatchReport? {
    guard let r = raw?.object, isIssueKey(r["key"]), let key = r["key"]?.string else { return nil }
    switch r["type"]?.string {
    case "opened":
      guard let sessionId = line(r["sessionId"], 100) else { return nil }
      var worktree: String? = nil
      if let value = r["worktree"] {
        guard let path = absolutePath(value) else { return nil }
        worktree = path
      }
      return .opened(key: key, sessionId: sessionId, worktree: worktree)
    case "awaiting": return .awaiting(key: key)
    case "fix-done": return .fixDone(key: key)
    case "fix-sent": return .fixSent(key: key)
    case "approved":
      guard let merge = r["merge"]?.string, isMergeHash(merge), let commits = count(r["commits"], 0, 100_000) else {
        return nil
      }
      return .approved(key: key, merge: merge, commits: commits)
    case "merged": return .merged(key: key)
    case "dropped": return .dropped(key: key)
    default: return nil
    }
  }

  /// Validates 验收's request: the key, the project root and the session's worktree.
  public static func parseAcceptRequest(_ raw: OrderedJSON?) -> IssueWatchAcceptRequest? {
    guard let r = raw?.object, isIssueKey(r["key"]), let key = r["key"]?.string,
      let root = absolutePath(r["root"]), let worktree = absolutePath(r["worktree"])
    else { return nil }
    return IssueWatchAcceptRequest(key: key, root: root, worktree: worktree)
  }
}

// MARK: - JSON in the TS module's key order

extension IssueWatchSettings {
  public var json: OrderedJSON {
    .object(
      JSONObject([
        ("intervalMinutes", .number(Double(intervalMinutes))), ("concurrent", .number(Double(concurrent))),
        ("daily", .number(Double(daily))),
      ]))
  }
}

extension IssueWatchProjectDraft {
  /// `{ enabled, mode, label, agent, ui, model?, permission?, accept? }`.
  public var json: OrderedJSON { .fields(fields) }

  var fields: [(String, OrderedJSON?)] {
    [
      ("enabled", .bool(enabled)), ("mode", .string(mode.rawValue)), ("label", .string(label)),
      ("agent", .string(agent.rawValue)), ("ui", .string(ui.rawValue)), ("model", model.map(OrderedJSON.string)),
      ("permission", permission.map { .string($0.rawValue) }), ("accept", accept.map(OrderedJSON.string)),
    ]
  }
}

extension IssueWatchProjectSettings {
  /// `{ ...draft, projectId, enabledAt }`.
  public var json: OrderedJSON {
    .fields(
      draft.fields + [("projectId", .string(projectId)), ("enabledAt", enabledAt.map(OrderedJSON.number) ?? .null)])
  }
}

extension IssueAcceptance {
  public var json: OrderedJSON {
    .fields([
      ("passed", .bool(passed)), ("command", .string(command)), ("at", .number(at)),
      ("rounds", .number(Double(rounds))),
      ("output", output.map(OrderedJSON.string)),
    ])
  }
}

extension IssueApproval {
  public var json: OrderedJSON {
    .object(JSONObject([("merge", .string(merge)), ("commits", .number(Double(commits))), ("at", .number(at))]))
  }
}

extension IssueRecord {
  public var json: OrderedJSON {
    .fields([
      ("key", .string(key)), ("projectId", .string(projectId)), ("repo", .string(repo)),
      ("number", .number(Double(number))), ("title", .string(title)), ("url", .string(url)),
      ("author", .string(author)), ("createdAt", .number(createdAt)), ("claimedAt", .number(claimedAt)),
      ("state", .string(state.rawValue)), ("rounds", .number(Double(rounds))),
      ("sessionId", sessionId.map(OrderedJSON.string)), ("worktree", worktree.map(OrderedJSON.string)),
      ("fixSentAt", fixSentAt.map(OrderedJSON.number)), ("acceptance", acceptance?.json), ("approval", approval?.json),
      ("droppedBy", droppedBy.map { .string($0.rawValue) }), ("authorCanWrite", authorCanWrite.map(OrderedJSON.bool)),
    ])
  }
}

extension DiscoveredIssue {
  public var json: OrderedJSON {
    .object(
      JSONObject([
        ("number", .number(Double(number))), ("title", .string(title)), ("url", .string(url)),
        ("author", .string(author)), ("labels", .strings(labels)), ("assignees", .strings(assignees)),
        ("createdAt", .number(createdAt)), ("updatedAt", .number(updatedAt)),
      ]))
  }
}

extension IssueWatchReport {
  public var json: OrderedJSON {
    switch self {
    case .opened(let key, let sessionId, let worktree):
      .fields([
        ("key", .string(key)), ("type", .string("opened")), ("sessionId", .string(sessionId)),
        ("worktree", worktree.map(OrderedJSON.string)),
      ])
    case .awaiting(let key): Self.plain(key, "awaiting")
    case .fixDone(let key): Self.plain(key, "fix-done")
    case .fixSent(let key): Self.plain(key, "fix-sent")
    case .approved(let key, let merge, let commits):
      .object(
        JSONObject([
          ("key", .string(key)), ("type", .string("approved")), ("merge", .string(merge)),
          ("commits", .number(Double(commits))),
        ]))
    case .merged(let key): Self.plain(key, "merged")
    case .dropped(let key): Self.plain(key, "dropped")
    }
  }

  private static func plain(_ key: String, _ type: String) -> OrderedJSON {
    .object(JSONObject([("key", .string(key)), ("type", .string(type))]))
  }
}

extension IssueWatchAcceptRequest {
  public var json: OrderedJSON {
    .object(JSONObject([("key", .string(key)), ("root", .string(root)), ("worktree", .string(worktree))]))
  }
}
