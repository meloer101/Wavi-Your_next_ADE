// 手机远程 (PRD F22): what the phone and Wavi say to each other and the validation applied to everything the phone
// sends. The port of src/shared/remote.ts (the window's session list is in RemoteSessions.swift); replayed against
// Tests/WaviKitTests/Vectors/remote.json. The transport and its encryption are WaviCore's (RemoteServer, RemoteCrypto).
import Foundation

public enum Remote {
  /// Default port of the phone server (设置 · 手机); one per Mac, the dev profile included.
  public static let defaultPort = 7429
  /// What the phone and the Mac speak: bumped when a change would break the other side. A Mac without it in hello
  /// speaks 1.
  public static let protocolVersion = 1

  public enum Limits {
    /// A pairing code is good for this long and this many wrong tries.
    public static let codeMs = 5 * 60_000
    public static let codeTries = 5
    public static let textChars = 32_000
    public static let photos = 6
    public static let photoBytes = 10 * 1024 * 1024
    /// One WebSocket message, photos included (base64 adds a third).
    public static let frameBytes = 90 * 1024 * 1024
    /// Feed items per page.
    public static let feedPage = 200
    /// The window must answer a forwarded request within this.
    public static let windowAnswerMs = 8_000
    public static let answers = 8
    public static let answerChars = 2_000
    /// An instruction file the phone edits (InstructionFileService's own cap is 4 MiB of UTF-8).
    public static let instructionChars = 4 * 1024 * 1024
  }

  /// Letters and digits nobody misreads (no 0/O, 1/I/L).
  public static let pairingAlphabet = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"
  public static let pairingCodeLength = 6

  /// `4KX92Q` → `4KX-92Q`, how 设置 · 手机 shows it.
  public static func formatPairingCode(_ code: String) -> String {
    code.jsLength == 6 ? "\(code.jsSlice(0, 3))-\(code.jsSlice(3))" : code
  }

  /// base64url without padding (`Buffer.toString('base64url')`).
  public static func base64url(_ data: Data) -> String {
    var text = data.base64EncodedString()
    text = text.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    while text.hasSuffix("=") { text.removeLast() }
    return text
  }

  /// What the QR code holds: `wavi://pair?d=` and the offer's JSON in base64url.
  public static func pairingLink(_ offer: PairingOffer) -> String {
    "wavi://pair?d=\(base64url(Data(offer.json.stringify().utf8)))"
  }

  /// `Buffer.from(text, 'base64')`: Node's lenient decoder. Characters outside the alphabet are skipped (`-` and `_`
  /// read as `+` and `/`), it stops at the first `=`, and a last group of one character is dropped.
  public static func decodeBase64(_ text: String) -> Data {
    var values: [UInt8] = []
    values.reserveCapacity(text.utf8.count)
    for byte in text.utf8 {
      switch byte {
      case UInt8(ascii: "A")...UInt8(ascii: "Z"): values.append(byte - UInt8(ascii: "A"))
      case UInt8(ascii: "a")...UInt8(ascii: "z"): values.append(byte - UInt8(ascii: "a") + 26)
      case UInt8(ascii: "0")...UInt8(ascii: "9"): values.append(byte - UInt8(ascii: "0") + 52)
      case UInt8(ascii: "+"), UInt8(ascii: "-"): values.append(62)
      case UInt8(ascii: "/"), UInt8(ascii: "_"): values.append(63)
      case UInt8(ascii: "="): break
      default: continue
      }
      if byte == UInt8(ascii: "=") { break }
    }
    var out = Data(capacity: values.count * 3 / 4)
    var i = 0
    while i + 4 <= values.count {
      let n = UInt32(values[i]) << 18 | UInt32(values[i + 1]) << 12 | UInt32(values[i + 2]) << 6 | UInt32(values[i + 3])
      out.append(UInt8(n >> 16))
      out.append(UInt8(n >> 8 & 0xFF))
      out.append(UInt8(n & 0xFF))
      i += 4
    }
    let rest = values.count - i
    if rest >= 2 {
      out.append(values[i] << 2 | values[i + 1] >> 4)
      if rest == 3 { out.append((values[i + 1] & 0x0F) << 4 | values[i + 2] >> 2) }
    }
    return out
  }
}

/// What the QR code carries: where to connect, the one-time code and the Mac's public key (X25519, base64url).
public struct PairingOffer: Hashable, Sendable {
  public var name: String
  public var urls: [String]
  public var code: String
  public var key: String

  public init(name: String, urls: [String], code: String, key: String) {
    self.name = name
    self.urls = urls
    self.code = code
    self.key = key
  }

  public var json: OrderedJSON {
    .fields([
      ("v", .number(1)), ("name", .string(name)), ("urls", .strings(urls)), ("code", .string(code)),
      ("key", .string(key)),
    ])
  }
}

// MARK: - Phone → Wavi

public enum RemoteExitKind: String, Hashable, Sendable {
  case main, pr
  case pushPr = "push-pr"
  case pushBase = "push-base"
}

public enum RemoteShipField: String, Hashable, Sendable {
  case commit, title, body, draft
}

/// What the phone may do to an exit (the Ship block's buttons).
public enum RemoteShipAction: Hashable, Sendable {
  case start(exit: RemoteExitKind)
  /// Only the texts the phone sent.
  case edit(commit: String?, title: String?, body: String?, draft: Bool?)
  case submit, retry, cancel, conflicts
  case switchPr

  public var json: OrderedJSON {
    switch self {
    case .start(let exit): .fields([("do", .string("start")), ("exit", .string(exit.rawValue))])
    case .edit(let commit, let title, let body, let draft):
      .fields([
        ("do", .string("edit")),
        (
          "texts",
          .fields([
            ("commit", commit.map(OrderedJSON.string)), ("title", title.map(OrderedJSON.string)),
            ("body", body.map(OrderedJSON.string)), ("draft", draft.map(OrderedJSON.bool)),
          ])
        ),
      ])
    case .submit: .fields([("do", .string("submit"))])
    case .retry: .fields([("do", .string("retry"))])
    case .cancel: .fields([("do", .string("cancel"))])
    case .conflicts: .fields([("do", .string("conflicts"))])
    case .switchPr: .fields([("do", .string("switch-pr"))])
    }
  }
}

/// 看板 · GitHub's 交给 agent: the item a new session works on.
public struct RemoteTask: Hashable, Sendable {
  public var link: GitHubLink
  /// `#139 结算页在 Safari 17 上白屏`: the session's title.
  public var title: String
  /// A PR's head, where the worktree starts.
  public var startAt: String?

  public var json: OrderedJSON {
    .fields([("link", link.remoteJSON), ("title", .string(title)), ("startAt", startAt.map(OrderedJSON.string))])
  }
}

extension GitHubLink {
  var remoteJSON: OrderedJSON {
    .fields([("repo", .string(repo)), ("kind", .string(kind.rawValue)), ("number", .number(Double(number)))])
  }
}

public enum RemoteWorkdir: String, Hashable, Sendable {
  case worktree, current
}

/// A photo, or a file picked in 文件 (Figma B5, C4), from the phone.
public struct RemotePhoto: Hashable, Sendable {
  /// base64 of the bytes as the phone has them.
  public var data: String
  /// A file's own name (no folder, not hidden, at most 120 UTF-16 units); a photo's bytes are sniffed instead.
  public var name: String?

  public init(data: String, name: String? = nil) {
    self.data = data
    self.name = name
  }

  var json: OrderedJSON { .fields([("data", .string(data)), ("name", name.map(OrderedJSON.string))]) }
}

/// 新建会话 from the phone.
public struct RemoteNewSession: Hashable, Sendable {
  public var project: String
  public var workdir: RemoteWorkdir
  public var agent: CliAgent
  public var base: String?
  public var branch: String?
  /// Present only when it has something besides whitespace.
  public var prompt: String?
  /// The agent's own model id, used when the session runs as GUI.
  public var model: String?
  /// 思考程度 (Figma B5): `^[a-z]{1,16}$`, one of the `agent-models` answer's efforts.
  public var effort: String?
  /// 模式 (Figma B5).
  public var permission: GuiPermission?
  /// The first message's photos and files.
  public var photos: [RemotePhoto] = []
  public var task: RemoteTask?
}

public enum PermissionDecision: String, Hashable, Sendable {
  case allowOnce = "allow-once"
  case allowAlways = "allow-always"
  case deny
}

public enum PlanDecision: String, Hashable, Sendable {
  case keepPlanning = "keep-planning"
  case approveAsk = "approve-ask"
  case approveAuto = "approve-auto"
}

public enum RemoteDiffScope: String, Hashable, Sendable {
  case uncommitted, committed
}

public enum PhoneCommand: Hashable, Sendable {
  case snapshot
  /// The phone opened a session (nil: left it).
  case watch(session: String?)
  /// The phone shows the watched session's terminal at this size, until it leaves the session.
  case terminal(session: String, cols: Int, rows: Int)
  case terminalKey(session: String, key: TerminalKey)
  /// Rows a full-screen program's own view scrolls by, up when negative.
  case terminalScroll(session: String, rows: Int)
  /// Starts a GUI session's agent again, after it could not start or ended (`RemoteGuiFeed.failure`).
  case restart(session: String)
  /// A page of the session's conversation ending before item `before` (the newest page without it).
  case feed(session: String, before: Int?)
  case send(session: String, text: String, photos: [RemotePhoto])
  case interrupt(session: String)
  case permission(prompt: String, decision: PermissionDecision, message: String?)
  case plan(prompt: String, decision: PlanDecision, message: String?)
  /// AskUserQuestion: question text → the chosen label (or what the user wrote).
  case answer(prompt: String, answers: JSRecord<String>)
  case newSessionInfo(project: String)
  case agentModels(agent: CliAgent)
  case newSession(RemoteNewSession)
  case githubBoard(scope: BoardScope, force: Bool)
  case githubDetail(project: String, kind: GitHubItemKind, number: Int)
  case githubStart(project: String, kind: GitHubItemKind, number: Int)
  case changes(session: String)
  /// The file a reply's chip names, as written.
  case file(session: String, path: String)
  case diff(session: String, path: String, scope: RemoteDiffScope, oldPath: String?, untracked: Bool)
  case exits(session: String)
  case ship(session: String, action: RemoteShipAction)
  case archive(session: String)
  case setSetting(session: String, kind: SettingKind, value: String)
  /// 标为已读 (PRD F22 v1.372 ④).
  case markRead(session: String)
  /// 重命名: at most 200 characters, not blank.
  case rename(session: String, title: String)
  /// 在 Mac 上打开: shown in front, as a click on its notification shows it.
  case showOnMac(session: String)
  /// 搜索 · 已归档: the archived worktrees (⌘K 历史's rows).
  case archived
  /// 恢复 an archived worktree; answers its first session.
  case restore(worktree: String)
  /// The session's / 命令 (Figma C4).
  case commands(session: String)
  /// 看板 · 任务 (PRD F24, Figma E6): the scheduled tasks.
  case schedules
  /// 新建 / 编辑定时任务 (Figma E7): a new task without `schedule`, else that task's edit.
  case scheduleSave(schedule: String?, draft: ScheduleDraft)
  /// A task's switch, 立即运行 or 删除.
  case scheduleAct(schedule: String, act: ScheduleAct)
  /// 设置 · 自动化 (Figma F7): the switches the phone shows, and one of them set.
  case macSettings
  case macSetting(key: MacSwitch, value: Bool)
  /// 设置 · 指令 (PRD F27, Figma F5 / F6): the user-level instruction files, one read, one written while it still holds
  /// `previous`.
  case instructions
  case instructionRead(agent: CliAgent)
  case instructionWrite(agent: CliAgent, text: String, previous: String)
  /// 起始端口 (Figma F11); the settings store clamps it.
  case portBase(value: Int)
  /// 设置 · 智能体 (Figma F4, F8, F9).
  case agents
  /// 领取规则 (PRD F26, Figma F12 / F13): every project's issue watch, one project's rules, the bounds.
  case issueRules
  case issueProject(project: String, draft: IssueWatchProjectDraft)
  case issueSettings(IssueWatchSettings)
  /// … · 文件 (Figma C5′): one folder of the session's folder ('' for its top).
  case files(session: String, dir: String)
  /// … · 让 <agent> 审阅改动 (PRD F13, Figma C5): a new session of `agent` in the session's worktree, sent its review.
  case review(session: String, agent: CliAgent)
}

/// A Mac setting the phone can switch (`MAC_SWITCHES`): `section.key` of the settings file.
public enum MacSwitch: String, CaseIterable, Hashable, Sendable {
  case dispatchTools = "dispatch.tools"
  case dispatchAutoApprove = "dispatch.autoApprove"
  case schedulesPaused = "schedules.paused"
  case schedulesWhileClosed = "schedules.whileClosed"
  case prWriteOnOpen = "pr.writeOnOpen"
  case prEvidence = "pr.evidence"
  case archiveAfterMerge = "archive.afterMerge"
  case keepAwake = "power.keepAwake"
  case usageAlerts = "alerts.usage"

  /// Where it lives in the settings file: `{ section: { key: value } }` is the patch that sets it.
  public var section: String { String(rawValue.prefix { $0 != "." }) }
  public var key: String { String(rawValue.drop { $0 != "." }.dropFirst()) }

  public func value(_ settings: AppSettings) -> Bool {
    switch self {
    case .dispatchTools: settings.dispatch.tools
    case .dispatchAutoApprove: settings.dispatch.autoApprove
    case .schedulesPaused: settings.schedules.paused
    case .schedulesWhileClosed: settings.schedules.whileClosed
    case .prWriteOnOpen: settings.pr.writeOnOpen
    case .prEvidence: settings.pr.evidence
    case .archiveAfterMerge: settings.archiveAfterMerge
    case .keepAwake: settings.keepAwake
    case .usageAlerts: settings.usageAlerts
    }
  }

  public func patch(_ value: Bool) -> OrderedJSON {
    .object(JSONObject([(section, .object(JSONObject([(key, .bool(value))])))]))
  }
}

/// What `schedule-act` does to a task.
public enum ScheduleAct: String, Hashable, Sendable {
  case on, off, run, remove
}

public struct PhoneRequest: Hashable, Sendable {
  public var id: Int
  public var command: PhoneCommand

  /// The TS `PhoneRequest` object, in its property order.
  public var json: OrderedJSON {
    let id: (String, OrderedJSON?) = ("id", .number(Double(self.id)))
    func of(_ type: String, _ fields: [(String, OrderedJSON?)] = []) -> OrderedJSON {
      .fields([id, ("type", .string(type))] + fields)
    }
    func str(_ s: String?) -> OrderedJSON? { s.map(OrderedJSON.string) }
    switch command {
    case .snapshot: return of("snapshot")
    case .watch(let session): return of("watch", [("session", session.map(OrderedJSON.string) ?? .null)])
    case .terminal(let session, let cols, let rows):
      return of(
        "terminal",
        [("session", .string(session)), ("cols", .number(Double(cols))), ("rows", .number(Double(rows)))])
    case .terminalKey(let session, let key):
      return of("terminal-key", [("session", .string(session)), ("key", .string(key.name))])
    case .terminalScroll(let session, let rows):
      return of("terminal-scroll", [("session", .string(session)), ("rows", .number(Double(rows)))])
    case .restart(let session): return of("restart", [("session", .string(session))])
    case .feed(let session, let before):
      return of("feed", [("session", .string(session)), ("before", before.map { .number(Double($0)) })])
    case .send(let session, let text, let photos):
      return of(
        "send",
        [
          ("session", .string(session)), ("text", .string(text)),
          ("photos", .array(photos.map(\.json))),
        ])
    case .interrupt(let session): return of("interrupt", [("session", .string(session))])
    case .permission(let prompt, let decision, let message):
      return of(
        "permission",
        [("prompt", .string(prompt)), ("decision", .string(decision.rawValue)), ("message", str(message))])
    case .plan(let prompt, let decision, let message):
      return of(
        "plan", [("prompt", .string(prompt)), ("decision", .string(decision.rawValue)), ("message", str(message))])
    case .answer(let prompt, let answers):
      return of("answer", [("prompt", .string(prompt)), ("answers", answers.json { .string($0) })])
    case .newSessionInfo(let project): return of("new-session-info", [("project", .string(project))])
    case .agentModels(let agent): return of("agent-models", [("agent", .string(agent.rawValue))])
    case .newSession(let s):
      return of(
        "new-session",
        [
          ("project", .string(s.project)), ("workdir", .string(s.workdir.rawValue)),
          ("agent", .string(s.agent.rawValue)),
          ("base", str(s.base)), ("branch", str(s.branch)), ("prompt", str(s.prompt)), ("model", str(s.model)),
          ("effort", str(s.effort)), ("permission", str(s.permission?.rawValue)),
          ("photos", s.photos.isEmpty ? nil : .array(s.photos.map(\.json))), ("task", s.task?.json),
        ])
    case .githubBoard(let scope, let force):
      return of("github-board", [("scope", .string(scope.rawValue)), ("force", force ? .bool(true) : nil)])
    case .githubDetail(let project, let kind, let number):
      return of(
        "github-detail",
        [("project", .string(project)), ("kind", .string(kind.rawValue)), ("number", .number(Double(number)))])
    case .githubStart(let project, let kind, let number):
      return of(
        "github-start",
        [("project", .string(project)), ("kind", .string(kind.rawValue)), ("number", .number(Double(number)))])
    case .changes(let session): return of("changes", [("session", .string(session))])
    case .file(let session, let path): return of("file", [("session", .string(session)), ("path", .string(path))])
    case .diff(let session, let path, let scope, let oldPath, let untracked):
      return of(
        "diff",
        [
          ("session", .string(session)), ("path", .string(path)), ("scope", .string(scope.rawValue)),
          ("oldPath", str(oldPath)), ("untracked", untracked ? .bool(true) : nil),
        ])
    case .exits(let session): return of("exits", [("session", .string(session))])
    case .ship(let session, let action): return of("ship", [("session", .string(session)), ("action", action.json)])
    case .archive(let session): return of("archive", [("session", .string(session))])
    case .setSetting(let session, let kind, let value):
      return of(
        "set-setting", [("session", .string(session)), ("kind", .string(kind.rawValue)), ("value", .string(value))])
    case .markRead(let session): return of("mark-read", [("session", .string(session))])
    case .rename(let session, let title):
      return of("rename", [("session", .string(session)), ("title", .string(title))])
    case .showOnMac(let session): return of("show-on-mac", [("session", .string(session))])
    case .archived: return of("archived")
    case .restore(let worktree): return of("restore", [("worktree", .string(worktree))])
    case .commands(let session): return of("commands", [("session", .string(session))])
    case .schedules: return of("schedules")
    case .scheduleSave(let schedule, let draft):
      return of("schedule-save", [("schedule", str(schedule)), ("draft", draft.json)])
    case .scheduleAct(let schedule, let act):
      return of("schedule-act", [("schedule", .string(schedule)), ("act", .string(act.rawValue))])
    case .macSettings: return of("mac-settings")
    case .macSetting(let key, let value):
      return of("mac-setting", [("key", .string(key.rawValue)), ("value", .bool(value))])
    case .instructions: return of("instructions")
    case .instructionRead(let agent): return of("instruction-read", [("agent", .string(agent.rawValue))])
    case .instructionWrite(let agent, let text, let previous):
      return of(
        "instruction-write",
        [("agent", .string(agent.rawValue)), ("text", .string(text)), ("previous", .string(previous))])
    case .portBase(let value): return of("port-base", [("value", .number(Double(value)))])
    case .agents: return of("agents")
    case .issueRules: return of("issue-rules")
    case .issueProject(let project, let draft):
      return of("issue-project", [("project", .string(project)), ("draft", draft.json)])
    case .issueSettings(let settings): return of("issue-settings", [("settings", settings.json)])
    case .files(let session, let dir): return of("files", [("session", .string(session)), ("dir", .string(dir))])
    case .review(let session, let agent):
      return of("review", [("session", .string(session)), ("agent", .string(agent.rawValue))])
    }
  }
}

// MARK: - Validation helpers (shared with RemoteSessions.swift)

enum RemoteCheck {
  /// `^[A-Za-z0-9_-]{1,128}$`.
  static func id(_ v: OrderedJSON?) -> String? {
    guard let s = v?.string, JSCheck.matches(s, all: JSCheck.alnum(or: "_-"), min: 1, max: 128) else { return nil }
    return s
  }

  /// A prompt id: a hook prompt's uuid, or a GUI prompt's `<sessionId>:<digest>`: `^[A-Za-z0-9_:-]{1,200}$`.
  static func promptId(_ v: OrderedJSON?) -> String? {
    guard let s = v?.string, JSCheck.matches(s, all: JSCheck.alnum(or: "_:-"), min: 1, max: 200) else { return nil }
    return s
  }

  /// An issue or PR number, as gh accepts it.
  static func itemNumber(_ v: OrderedJSON?) -> Int? {
    guard let n = safeInteger(v), n > 0, n < 1_000_000_000 else { return nil }
    return n
  }

  /// `typeof v === 'number' && Number.isSafeInteger(v)`.
  static func safeInteger(_ v: OrderedJSON?) -> Int? {
    guard let n = v?.number, JSCheck.isInteger(n), abs(n) <= 9_007_199_254_740_991 else { return nil }
    return Int(n)
  }

  /// `typeof v === 'string' && v.length <= max && !v.includes('\0')`.
  static func text(_ v: OrderedJSON?, _ max: Int) -> String? { JSCheck.text(v, max: max) }

  /// `v === undefined ? undefined : cleanText(v, max)`: `.absent`, `.invalid` or the text.
  static func optText(_ v: OrderedJSON?, _ max: Int) -> Opt<String> {
    guard let v else { return .absent }
    return text(v, max).map(Opt.value) ?? .invalid
  }

  /// `v === undefined ? undefined : typeof v === 'number' && Number.isFinite(v) ? v : null`.
  static func optTime(_ v: OrderedJSON?) -> Opt<Double> {
    guard let v else { return .absent }
    return JSCheck.finite(v).map(Opt.value) ?? .invalid
  }

  /// `^[A-Za-z0-9+/]*={0,2}$`.
  static func isBase64(_ s: String) -> Bool {
    var units = Array(s.utf16)
    var pad = 0
    while units.last == 0x3D && pad < 2 {
      units.removeLast()
      pad += 1
    }
    return units.allSatisfy(JSCheck.alnum(or: "+/"))
  }

  /// A file's own name, `^(?!\.)[^/\\\u0000-\u001f\u007f]{1,120}$`: no folder, no control characters, not hidden.
  static func isFileName(_ s: String) -> Bool {
    s.utf16.first != 0x2E
      && JSCheck.matches(s, all: { $0 != 0x2F && $0 != 0x5C && $0 >= 0x20 && $0 != 0x7F }, min: 1, max: 120)
  }

  /// `^[a-z]{1,16}$`.
  static func isEffort(_ s: String) -> Bool { JSCheck.matches(s, all: { $0 >= 0x61 && $0 <= 0x7A }, min: 1, max: 16) }

  /// `^[A-Za-z0-9._/-]{1,200}$`.
  static func isBranch(_ s: String) -> Bool { JSCheck.matches(s, all: JSCheck.alnum(or: "._/-"), min: 1, max: 200) }

  /// A path inside the worktree, as git prints it.
  static func relPath(_ v: OrderedJSON?) -> String? {
    guard let path = text(v, 4096), !path.isEmpty, !path.jsStarts(with: "/"), !path.jsSplit("/").contains("..")
    else { return nil }
    return path
  }

  /// An absolute path without `..` segments.
  static func absolute(_ v: OrderedJSON?) -> String? {
    guard let path = text(v, 4096), path.jsStarts(with: "/"), !path.jsSplit("/").contains("..") else { return nil }
    return path
  }
}

/// A TS optional field read as `undefined` (absent), `null` (present but invalid) or a value.
enum Opt<T> {
  case absent, invalid
  case value(T)

  var isInvalid: Bool {
    if case .invalid = self { return true }
    return false
  }

  var value: T? {
    if case .value(let v) = self { return v }
    return nil
  }
}

extension Remote {
  static let shipText = (commit: 20_000, title: 500, body: 60_000)

  static func photos(_ raw: OrderedJSON?) -> [RemotePhoto]? {
    guard let raw else { return [] }
    guard let list = raw.array, list.count <= Limits.photos else { return nil }
    var out: [RemotePhoto] = []
    for item in list {
      guard let data = item.object?["data"]?.string, !data.isEmpty,
        data.jsLength <= (Limits.photoBytes + 2) / 3 * 4, RemoteCheck.isBase64(data)
      else { return nil }
      let name = item.object?["name"]
      if let name, !(name.string.map(RemoteCheck.isFileName) ?? false) { return nil }
      out.append(RemotePhoto(data: data, name: name?.string))
    }
    return out
  }

  static func shipAction(_ raw: OrderedJSON?) -> RemoteShipAction? {
    guard let a = raw?.object else { return nil }
    switch a["do"]?.string {
    case "start":
      return a["exit"]?.string.flatMap(RemoteExitKind.init(rawValue:)).map { .start(exit: $0) }
    case "edit":
      guard let t = a["texts"]?.object else { return nil }
      var texts: [String?] = [nil, nil, nil]
      for (i, (key, max)) in [("commit", shipText.commit), ("title", shipText.title), ("body", shipText.body)]
        .enumerated()
      {
        guard let value = t[key] else { continue }
        guard let text = RemoteCheck.text(value, max) else { return nil }
        texts[i] = text
      }
      var draft: Bool?
      if let d = t["draft"] {
        guard let b = d.bool else { return nil }
        draft = b
      }
      guard texts.contains(where: { $0 != nil }) || draft != nil else { return nil }
      return .edit(commit: texts[0], title: texts[1], body: texts[2], draft: draft)
    case "submit": return .submit
    case "retry": return .retry
    case "cancel": return .cancel
    case "conflicts": return .conflicts
    case "switch-pr": return .switchPr
    default: return nil
    }
  }

  static func answers(_ raw: OrderedJSON?) -> JSRecord<String>? {
    // None at all is 跳过 (Figma C10): the whole question set goes unanswered, as the desktop card's 跳过.
    guard let a = raw?.object, a.count <= Limits.answers else { return nil }
    var out = JSRecord<String>()
    for (question, answer) in a.entries {
      guard let q = RemoteCheck.text(.string(question), Limits.answerChars), !q.isEmpty,
        let v = RemoteCheck.text(answer, Limits.answerChars), !v.jsTrimmed.isEmpty
      else { return nil }
      out[q] = v
    }
    return out
  }

  /// `.absent`: not sent; `.invalid`: present but off.
  static func task(_ raw: OrderedJSON?) -> Opt<RemoteTask> {
    guard let raw else { return .absent }
    let t = raw.object
    let link = GitHubLink.parse(t?["link"])
    let title = RemoteCheck.text(t?["title"], 300)
    let startAt: Opt<String> =
      t?["startAt"] == nil ? .absent : RemoteCheck.text(t?["startAt"], 500).map(Opt.value) ?? .invalid
    guard t != nil, let link, let title, !title.isEmpty, !startAt.isInvalid else { return .invalid }
    if let ref = startAt.value, !NewSession.isStartAt(ref) { return .invalid }
    let kept = startAt.value.flatMap { $0.isEmpty ? nil : $0 }
    return .value(RemoteTask(link: link, title: title, startAt: kept))
  }

  /// A decrypted message from the phone → a request, or nil when anything about it is off.
  public static func parsePhoneRequest(_ raw: OrderedJSON?) -> PhoneRequest? {
    guard let v = raw?.object, let id = RemoteCheck.safeInteger(v["id"]), id >= 0 else { return nil }
    guard let command = command(v) else { return nil }
    return PhoneRequest(id: id, command: command)
  }

  private static func command(_ v: JSONObject) -> PhoneCommand? {
    let session = RemoteCheck.id(v["session"])
    switch v["type"]?.string {
    case "snapshot": return .snapshot
    case "watch":
      if v["session"] == .null { return .watch(session: nil) }
      return session.map { .watch(session: $0) }
    case "terminal":
      guard let session, let cols = RemoteTerminal.size(v["cols"]), let rows = RemoteTerminal.size(v["rows"]) else {
        return nil
      }
      return .terminal(session: session, cols: cols, rows: rows)
    case "terminal-key":
      guard let session, let key = v["key"]?.string.flatMap(TerminalKey.init(name:)) else { return nil }
      return .terminalKey(session: session, key: key)
    case "terminal-scroll":
      guard let session, let rows = RemoteTerminal.whole(v["rows"]), rows != 0, (-100...100).contains(rows)
      else { return nil }
      return .terminalScroll(session: session, rows: rows)
    case "restart": return session.map { .restart(session: $0) }
    case "feed":
      guard let session else { return nil }
      guard let before = v["before"] else { return .feed(session: session, before: nil) }
      guard let n = RemoteCheck.safeInteger(before), n >= 0 else { return nil }
      return .feed(session: session, before: n)
    case "send":
      let raw: OrderedJSON = v["text"] == nil || v["text"] == .null ? .string("") : v["text"]!
      guard let session, let text = RemoteCheck.text(raw, Limits.textChars), let list = photos(v["photos"]),
        !(text.jsTrimmed.isEmpty && list.isEmpty)
      else { return nil }
      return .send(session: session, text: text, photos: list)
    case "interrupt": return session.map { .interrupt(session: $0) }
    case "set-setting":
      guard let session, let kind = v["kind"]?.string.flatMap(SettingKind.init(rawValue:)),
        let value = SessionSettings.settingValue(v["value"])
      else { return nil }
      return .setSetting(session: session, kind: kind, value: value)
    case "permission":
      guard let prompt = RemoteCheck.promptId(v["prompt"]),
        let decision = v["decision"]?.string.flatMap(PermissionDecision.init(rawValue:))
      else { return nil }
      let message = RemoteCheck.optText(v["message"], Limits.answerChars)
      if message.isInvalid { return nil }
      return .permission(prompt: prompt, decision: decision, message: message.value.flatMap { $0.isEmpty ? nil : $0 })
    case "plan":
      guard let prompt = RemoteCheck.promptId(v["prompt"]),
        let decision = v["decision"]?.string.flatMap(PlanDecision.init(rawValue:))
      else { return nil }
      let message = RemoteCheck.optText(v["message"], Limits.answerChars)
      if message.isInvalid { return nil }
      return .plan(prompt: prompt, decision: decision, message: message.value.flatMap { $0.isEmpty ? nil : $0 })
    case "answer":
      guard let prompt = RemoteCheck.promptId(v["prompt"]), let a = answers(v["answers"]) else { return nil }
      return .answer(prompt: prompt, answers: a)
    case "new-session-info": return RemoteCheck.id(v["project"]).map { .newSessionInfo(project: $0) }
    case "agent-models": return v["agent"]?.string.flatMap(CliAgent.init(rawValue:)).map { .agentModels(agent: $0) }
    case "new-session": return newSession(v).map(PhoneCommand.newSession)
    case "github-board":
      guard let scope = v["scope"]?.string.flatMap(BoardScope.init(rawValue:)) else { return nil }
      if let force = v["force"], force.bool == nil { return nil }
      return .githubBoard(scope: scope, force: v["force"] == .bool(true))
    case "github-detail", "github-start":
      guard let project = RemoteCheck.id(v["project"]),
        let kind = v["kind"]?.string.flatMap(GitHubItemKind.init(rawValue:)),
        let number = RemoteCheck.itemNumber(v["number"])
      else { return nil }
      return v["type"] == .string("github-detail")
        ? .githubDetail(project: project, kind: kind, number: number)
        : .githubStart(project: project, kind: kind, number: number)
    case "changes": return session.map { .changes(session: $0) }
    case "diff":
      let path = RemoteCheck.relPath(v["path"])
      let oldPath: Opt<String> =
        v["oldPath"] == nil ? .absent : RemoteCheck.relPath(v["oldPath"]).map(Opt.value) ?? .invalid
      guard let session, let path, !oldPath.isInvalid,
        let scope = v["scope"]?.string.flatMap(RemoteDiffScope.init(rawValue:))
      else { return nil }
      if let untracked = v["untracked"], untracked.bool == nil { return nil }
      return .diff(
        session: session, path: path, scope: scope, oldPath: oldPath.value, untracked: v["untracked"] == .bool(true))
    case "file":
      guard let session, let path = RemoteCheck.text(v["path"], 1000), !path.isEmpty else { return nil }
      return .file(session: session, path: path)
    case "exits": return session.map { .exits(session: $0) }
    case "ship":
      guard let session, let action = shipAction(v["action"]) else { return nil }
      return .ship(session: session, action: action)
    case "archive": return session.map { .archive(session: $0) }
    case "mark-read": return session.map { .markRead(session: $0) }
    case "rename":
      guard let session, let title = RemoteCheck.text(v["title"], 200), !title.jsTrimmed.isEmpty else { return nil }
      return .rename(session: session, title: title)
    case "show-on-mac": return session.map { .showOnMac(session: $0) }
    case "archived": return .archived
    case "restore": return RemoteCheck.id(v["worktree"]).map { .restore(worktree: $0) }
    case "commands": return session.map { .commands(session: $0) }
    case "schedules": return .schedules
    case "schedule-save":
      let schedule: Opt<String> =
        v["schedule"] == nil ? .absent : RemoteCheck.id(v["schedule"]).map(Opt.value) ?? .invalid
      guard let draft = ScheduleDraft.parse(v["draft"]), !schedule.isInvalid else { return nil }
      return .scheduleSave(schedule: schedule.value, draft: draft)
    case "schedule-act":
      guard let schedule = RemoteCheck.id(v["schedule"]),
        let act = v["act"]?.string.flatMap(ScheduleAct.init(rawValue:))
      else { return nil }
      return .scheduleAct(schedule: schedule, act: act)
    case "mac-settings": return .macSettings
    case "mac-setting":
      guard let key = v["key"]?.string.flatMap(MacSwitch.init(rawValue:)), let value = v["value"]?.bool else {
        return nil
      }
      return .macSetting(key: key, value: value)
    case "instructions": return .instructions
    case "instruction-read":
      return v["agent"]?.string.flatMap(CliAgent.init(rawValue:)).map { .instructionRead(agent: $0) }
    case "instruction-write":
      guard let agent = v["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
        let text = RemoteCheck.text(v["text"], Limits.instructionChars),
        let previous = RemoteCheck.text(v["previous"], Limits.instructionChars)
      else { return nil }
      return .instructionWrite(agent: agent, text: text, previous: previous)
    case "agents": return .agents
    case "issue-rules": return .issueRules
    case "review":
      guard let session, let agent = v["agent"]?.string.flatMap(CliAgent.init(rawValue:)) else { return nil }
      return .review(session: session, agent: agent)
    case "files":
      let dir = v["dir"] == .string("") ? "" : RemoteCheck.relPath(v["dir"])
      guard let session, let dir else { return nil }
      return .files(session: session, dir: dir)
    case "issue-project":
      guard let project = RemoteCheck.id(v["project"]), let draft = IssueWatch.parseProjectDraft(v["draft"]) else {
        return nil
      }
      return .issueProject(project: project, draft: draft)
    case "issue-settings":
      guard let r = v["settings"]?.object else { return nil }
      func count(_ key: String, _ min: Int, _ max: Int) -> Int? {
        guard let n = r[key]?.number, JSCheck.isInteger(n), n >= Double(min), n <= Double(max) else { return nil }
        return Int(n)
      }
      guard let interval = count("intervalMinutes", IssueWatch.minIntervalMinutes, IssueWatch.maxIntervalMinutes),
        let concurrent = count("concurrent", IssueWatch.minConcurrent, IssueWatch.maxConcurrent),
        let daily = count("daily", IssueWatch.minDaily, IssueWatch.maxDaily)
      else { return nil }
      return .issueSettings(IssueWatchSettings(intervalMinutes: interval, concurrent: concurrent, daily: daily))
    case "port-base":
      guard let n = v["value"]?.number, JSCheck.isInteger(n), n >= 1, n <= 65535 else { return nil }
      return .portBase(value: Int(n))
    default: return nil
    }
  }

  private static func newSession(_ v: JSONObject) -> RemoteNewSession? {
    guard let project = RemoteCheck.id(v["project"]),
      let workdir = v["workdir"]?.string.flatMap(RemoteWorkdir.init(rawValue:)),
      let agent = v["agent"]?.string.flatMap(CliAgent.init(rawValue:))
    else { return nil }
    if let model = v["model"], !(model.string.map(JSCheck.isModelName) ?? false) { return nil }
    if let base = v["base"], !(base.string.map(RemoteCheck.isBranch) ?? false) { return nil }
    if let branch = v["branch"], !(branch.string.map(RemoteCheck.isBranch) ?? false) { return nil }
    if let effort = v["effort"], !(effort.string.map(RemoteCheck.isEffort) ?? false) { return nil }
    if let permission = v["permission"], permission.string.flatMap(GuiPermission.init(rawValue:)) == nil { return nil }
    guard let photos = photos(v["photos"]) else { return nil }
    let prompt = RemoteCheck.optText(v["prompt"], Limits.textChars)
    if prompt.isInvalid { return nil }
    let task = task(v["task"])
    if task.isInvalid { return nil }
    return RemoteNewSession(
      project: project, workdir: workdir, agent: agent, base: v["base"]?.string, branch: v["branch"]?.string,
      prompt: prompt.value.flatMap { $0.jsTrimmed.isEmpty ? nil : $0 }, model: v["model"]?.string,
      effort: v["effort"]?.string, permission: v["permission"]?.string.flatMap(GuiPermission.init(rawValue:)),
      photos: photos, task: task.value)
  }
}

// MARK: - Wavi → phone

/// A window's (or the handler's) answer to a request.
public enum RemoteResult: Hashable, Sendable {
  case ok(OrderedJSON?)
  case failed(String)

  public var json: OrderedJSON {
    switch self {
    case .ok(let data): .fields([("ok", .bool(true)), ("data", data)])
    case .failed(let error): .fields([("ok", .bool(false)), ("error", .string(error))])
    }
  }

  /// `{ re, ...result }`: the answer to the phone's request `id`.
  public func response(to id: Int) -> OrderedJSON {
    guard case .object(let fields) = json else { return json }
    return .object(JSONObject([("re", .number(Double(id)))] + fields.entries.map { ($0.key, $0.value) }))
  }
}

extension Remote {
  /// A window's answer to a forwarded request → a result (anything else reads as a failure).
  public static func parseRemoteResult(_ raw: OrderedJSON?) -> RemoteResult? {
    guard let v = raw?.object else { return nil }
    if v["ok"] == .bool(true) { return .ok(v["data"]) }
    if v["ok"] == .bool(false), let error = v["error"]?.string { return .failed(error.jsSlice(0, 500)) }
    return nil
  }
}
