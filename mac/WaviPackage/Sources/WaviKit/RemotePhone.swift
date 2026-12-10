// The pure parts of the phone server's helpers (PRD F22), ported from src/main/remote: what the feed sends
// (feed.ts `forPhone`), photo types (photos.ts), a GUI session's prompts on the phone (gui-prompts.ts, with
// src/main/gui/status.ts `toolInputOf`), 交给 agent's answer (github-start.ts), the prompt list's ordering
// (prompt-push.ts) and the paired-device file's reading (devices.ts). Replayed against Vectors/remote-main.json.
import CryptoKit
import Foundation

// MARK: - Messages

extension Remote {
  /// A request that did not validate.
  public static func invalidRequest(_ lang: Lang) -> String { localized("无效的请求", lang) }
  /// A request whose handler failed.
  public static func requestFailed(_ lang: Lang) -> String { localized("处理请求时出错", lang) }

  /// base64url → bytes of exactly `count` (any length when nil), or nil (crypto.ts `fromB64u`).
  public static func fromBase64url(_ text: String?, count: Int? = nil) -> Data? {
    guard let text, text.utf16.count <= 4096, text.utf16.allSatisfy(JSCheck.alnum(or: "_-")) else { return nil }
    let bytes = decodeBase64(text)
    return count == nil || bytes.count == count ? bytes : nil
  }
}

// MARK: - Feed

extension TranscriptChat {
  /// Items as the phone gets them: a tool's full command stays on the Mac (the phone shows `arg`), and the pictures
  /// an agent returned (local files of this Mac) are not sent.
  public static func forPhone(_ items: some Sequence<ChatItem>) -> [ChatItem] {
    items.map { item in
      switch item {
      case .text(let id, let at, let text, let parent, .some):
        return .text(id: id, at: at, text: text, parent: parent, images: nil)
      case .tool(var tool) where tool.input != nil || tool.images != nil:
        tool.input = nil
        tool.images = nil
        return .tool(tool)
      default:
        return item
      }
    }
  }
}

// MARK: - Photos

public enum PhotoType: String, Hashable, Sendable {
  case jpg, png, gif, webp, heic
}

public enum PhotoProblem: Error, Hashable, Sendable {
  case tooLarge, unsupported, heic

  public func message(_ lang: Lang) -> String {
    switch self {
    case .tooLarge: localized("照片太大", lang)
    case .unsupported: localized("不支持这种图片格式", lang)
    case .heic: localized("没能把 HEIC 照片转成 JPEG", lang)
    }
  }
}

extension Remote {
  static let heicBrands: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"]

  /// A photo's type from its bytes (iOS sends HEIC, or no type at all).
  public static func sniffPhoto(_ data: Data) -> PhotoType? {
    let b = [UInt8](data.prefix(12))
    func latin1(_ from: Int, _ to: Int) -> String { String(b[from..<to].map { Character(Unicode.Scalar($0)) }) }
    if b.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return .jpg }
    if b.count >= 8 && b[0..<8].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
    if b.count >= 6 && (latin1(0, 6) == "GIF87a" || latin1(0, 6) == "GIF89a") { return .gif }
    if b.count >= 12 && latin1(0, 4) == "RIFF" && latin1(8, 12) == "WEBP" { return .webp }
    if b.count >= 12 && latin1(4, 8) == "ftyp" && heicBrands.contains(latin1(8, 12)) { return .heic }
    return nil
  }
}

// MARK: - GUI prompts

public typealias GuiQuestion = AgentQuestion

/// One way to answer a permission request, as the agent offers it.
public struct GuiPermissionOption: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case allowOnce = "allow_once"
    case allowAlways = "allow_always"
    case rejectOnce = "reject_once"
    case rejectAlways = "reject_always"
  }

  public var id: String
  public var label: String
  public var kind: Kind

  public init(id: String, label: String, kind: Kind) {
    self.id = id
    self.label = label
    self.kind = kind
  }
}

/// Something a GUI session's agent waits on (the fields the phone reads; src/shared/gui-chat.ts `GuiPrompt`).
public enum GuiPrompt: Hashable, Sendable {
  case permission(id: String, tool: String, detail: String, options: [GuiPermissionOption])
  case question(id: String, questions: [GuiQuestion])
  case plan(id: String, plan: String)

  /// The driver's own id (a number a driver hands out is written as `String(n)`).
  public var id: String {
    switch self {
    case .permission(let id, _, _, _), .question(let id, _), .plan(let id, _): id
    }
  }
}

/// The answer the desktop card would send back to the driver.
public enum GuiAnswer: Hashable, Sendable {
  case permission(id: String, optionId: String, message: String?)
  case question(id: String, answers: JSRecord<String>)
  case plan(id: String, decision: PlanDecision, message: String?)

  public var json: OrderedJSON {
    switch self {
    case .permission(let id, let optionId, let message):
      .fields([
        ("kind", .string("permission")), ("id", .string(id)), ("optionId", .string(optionId)),
        ("message", message.map(OrderedJSON.string)),
      ])
    case .question(let id, let answers):
      .fields([("kind", .string("question")), ("id", .string(id)), ("answers", answers.json { .string($0) })])
    case .plan(let id, let decision, let message):
      .fields([
        ("kind", .string("plan")), ("id", .string(id)), ("decision", .string(decision.rawValue)),
        ("message", message.map(OrderedJSON.string)),
      ])
    }
  }
}

extension AgentQuestion {
  var guiJSON: OrderedJSON {
    .fields([
      ("question", .string(question)), ("header", header.map(OrderedJSON.string)),
      (
        "options",
        .array(
          options.map {
            .fields([("label", .string($0.label)), ("description", $0.description.map(OrderedJSON.string))])
          })
      ),
      ("multiSelect", .bool(multiSelect)),
    ])
  }
}

/// A prompt as the phone gets it: `answerable` while an answer from the phone would reach the agent.
public enum RemotePrompt: Hashable, Sendable {
  /// `input`: the tool input as `current-action.ts` reads it; `allowAlways`: a hook prompt's scope, passed through.
  case permission(
    id: String, sessionId: String, tool: String, input: OrderedJSON, summary: String, canAllowAlways: Bool,
    allowAlways: OrderedJSON?, createdAt: Double, answerable: Bool)
  case question(id: String, sessionId: String, questions: [AgentQuestion], createdAt: Double, answerable: Bool)
  case plan(id: String, sessionId: String, plan: String, createdAt: Double, answerable: Bool)

  public var id: String {
    switch self {
    case .permission(let id, _, _, _, _, _, _, _, _), .question(let id, _, _, _, _), .plan(let id, _, _, _, _): id
    }
  }

  public var sessionId: String {
    switch self {
    case .permission(_, let s, _, _, _, _, _, _, _), .question(_, let s, _, _, _), .plan(_, let s, _, _, _): s
    }
  }

  public var createdAt: Double {
    switch self {
    case .permission(_, _, _, _, _, _, _, let at, _), .question(_, _, _, let at, _), .plan(_, _, _, let at, _): at
    }
  }

  public var json: OrderedJSON {
    switch self {
    case .permission(
      let id, let sessionId, let tool, let input, let summary, let canAllowAlways, let allowAlways,
      let createdAt, let answerable):
      .fields([
        ("kind", .string("permission")), ("id", .string(id)), ("sessionId", .string(sessionId)),
        ("tool", .string(tool)), ("input", input), ("summary", .string(summary)),
        ("canAllowAlways", .bool(canAllowAlways)), ("allowAlways", allowAlways), ("createdAt", .number(createdAt)),
        ("answerable", .bool(answerable)),
      ])
    case .question(let id, let sessionId, let questions, let createdAt, let answerable):
      .fields([
        ("kind", .string("question")), ("id", .string(id)), ("sessionId", .string(sessionId)),
        ("questions", .array(questions.map(\.guiJSON))), ("createdAt", .number(createdAt)),
        ("answerable", .bool(answerable)),
      ])
    case .plan(let id, let sessionId, let plan, let createdAt, let answerable):
      .fields([
        ("kind", .string("plan")), ("id", .string(id)), ("sessionId", .string(sessionId)), ("plan", .string(plan)),
        ("createdAt", .number(createdAt)), ("answerable", .bool(answerable)),
      ])
    }
  }
}

public enum GuiPromptsLogic {
  /// The tool input the 当前动作 line reads, rebuilt from a chat item's name and argument (gui/status.ts).
  public static func toolInputOf(_ tool: String, _ arg: String) -> OrderedJSON {
    guard !arg.isEmpty else { return .object(JSONObject()) }
    let key =
      switch tool {
      case "Bash": "command"
      case "Read", "Edit", "Write", "Delete", "Move": "file_path"
      case "Search", "Grep", "Glob": "pattern"
      case "WebSearch": "query"
      case "Fetch", "WebFetch": "url"
      default: "description"
      }
    return .object(JSONObject([(key, .string(arg))]))
  }

  /// The id the phone knows a GUI session's prompt by: the session and a digest of the driver's whole id (22
  /// base64url characters), unique across sessions and always a valid prompt id.
  public static func remotePromptId(_ sessionId: String, _ promptId: String) -> String {
    let digest = Data(SHA256.hash(data: Data(promptId.utf8)))
    return "\(sessionId):\(Remote.base64url(digest).prefix(22))"
  }

  /// A GUI prompt in the phone's list.
  public static func remotePromptOf(_ prompt: GuiPrompt, sessionId: String, createdAt: Double) -> RemotePrompt {
    let id = remotePromptId(sessionId, prompt.id)
    switch prompt {
    case .question(_, let questions):
      return .question(id: id, sessionId: sessionId, questions: questions, createdAt: createdAt, answerable: true)
    case .plan(_, let plan):
      return .plan(id: id, sessionId: sessionId, plan: plan, createdAt: createdAt, answerable: true)
    case .permission(_, let tool, let detail, let options):
      return .permission(
        id: id, sessionId: sessionId, tool: tool, input: toolInputOf(tool, detail), summary: detail,
        canAllowAlways: options.contains { $0.kind == .allowAlways }, allowAlways: nil, createdAt: createdAt,
        answerable: true)
    }
  }

  /// The option the phone's button picks, or nil when the agent offered none of that kind.
  public static func optionFor(_ prompt: GuiPrompt, _ decision: PermissionDecision) -> String? {
    guard case .permission(_, _, _, let options) = prompt else { return nil }
    let kind: GuiPermissionOption.Kind =
      switch decision {
      case .allowOnce: .allowOnce
      case .allowAlways: .allowAlways
      case .deny: .rejectOnce
      }
    return options.first { $0.kind == kind }?.id
  }

  static func questionKey(_ text: String) -> [UInt16] { text.jsTrimmed.jsSlice(0, Remote.Limits.answerChars).jsKey }

  /// The phone's answers as a `GuiAnswer`: every open question must have one; keys are compared trimmed.
  public static func questionAnswer(_ prompt: GuiPrompt, _ answers: JSRecord<String>) -> GuiAnswer? {
    guard case .question(let id, let questions) = prompt, !questions.isEmpty else { return nil }
    var known: [[UInt16]: String] = [:]
    for q in questions { known[questionKey(q.question)] = q.question }
    var kept = JSRecord<String>()
    for entry in answers.entries {
      if let question = known[questionKey(entry.key)] { kept[question] = entry.value }
    }
    return questions.allSatisfy({ kept[$0.question] != nil }) ? .question(id: id, answers: kept) : nil
  }

  /// The phone's three plan buttons as a `GuiAnswer`; the message only travels with 继续规划.
  public static func planAnswer(_ prompt: GuiPrompt, _ decision: PlanDecision, message: String? = nil) -> GuiAnswer? {
    guard case .plan(let id, _) = prompt else { return nil }
    let kept = decision == .keepPlanning ? message.flatMap { $0.isEmpty ? nil : $0 } : nil
    return .plan(id: id, decision: decision, message: kept)
  }
}

/// What each GUI session waits on now, by session and by the phone's prompt id.
public struct GuiPrompts: Sendable {
  struct Open: Sendable {
    var prompt: GuiPrompt
    var remote: RemotePrompt
  }

  /// In the order the sessions first reported (a JavaScript Map's).
  private var sessions: [(id: String, opens: [Open])] = []
  private var byId: [String: (sessionId: String, open: Open)] = [:]

  public init() {}

  /// The session's whole open set, each time it changes; `at` dates a prompt seen first now.
  public mutating func set(_ sessionId: String, _ prompts: [GuiPrompt], at: Double) {
    let index = sessions.firstIndex { $0.id.jsEquals(sessionId) }
    var before: [[UInt16]: Open] = [:]
    for open in index.map({ sessions[$0].opens }) ?? [] { before[open.prompt.id.jsKey] = open }
    var next: [Open] = []
    for prompt in prompts {
      // The same ask, seen again: it keeps the moment the phone first saw it.
      let createdAt = before[prompt.id.jsKey]?.remote.createdAt ?? at
      next.append(
        Open(prompt: prompt, remote: GuiPromptsLogic.remotePromptOf(prompt, sessionId: sessionId, createdAt: createdAt))
      )
    }
    for open in before.values where !next.contains(where: { $0.prompt.id.jsEquals(open.prompt.id) }) {
      byId[open.remote.id] = nil
    }
    for open in next { byId[open.remote.id] = (sessionId, open) }
    switch (index, next.isEmpty) {
    case (let i?, false): sessions[i].opens = next
    case (nil, false): sessions.append((sessionId, next))
    case (let i?, true): sessions.remove(at: i)
    case (nil, true): break
    }
  }

  /// The session ended: nothing waits on it.
  public mutating func clear(_ sessionId: String) {
    guard let i = sessions.firstIndex(where: { $0.id.jsEquals(sessionId) }) else { return }
    for open in sessions[i].opens { byId[open.remote.id] = nil }
    sessions.remove(at: i)
  }

  /// What the phone's prompt list gets, oldest first; `known` drops the sessions the phone no longer has.
  public func list(known: (String) -> Bool) -> [RemotePrompt] {
    let out = sessions.filter { known($0.id) }.flatMap { $0.opens.map(\.remote) }
    // A stable sort, like Array.prototype.sort.
    return out.enumerated().sorted { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) }.map(
      \.element)
  }

  /// The prompt the phone names, while it is open.
  public func get(_ id: String) -> (sessionId: String, prompt: GuiPrompt)? {
    byId[id].map { ($0.sessionId, $0.open.prompt) }
  }
}

// MARK: - 交给 agent

/// What 交给 agent's form needs for an item (src/shared/github-board.ts `BoardStart`).
public struct BoardStart: Hashable, Sendable {
  public var link: GitHubLink
  public var title: String
  public var prompt: String
  public var branch: String
  /// A PR's base branch; nil = the project's default.
  public var base: String?
  /// A PR's head, where the worktree starts.
  public var startAt: String?

  public var json: OrderedJSON {
    .fields([
      ("link", link.remoteJSON), ("title", .string(title)), ("prompt", .string(prompt)), ("branch", .string(branch)),
      ("base", base.map(OrderedJSON.string) ?? .null), ("startAt", startAt.map(OrderedJSON.string)),
    ])
  }
}

extension GitHubBoard {
  /// The phone's 交给 agent answer: `pr` is a PR's fetched head (nil for an issue); `taken` are the project's local
  /// branch names, which a same-repository PR's head branch must not already be among.
  public static func startItem(
    _ detail: BoardDetail, pr: (startAt: String, baseRef: String, headRef: String?)?, prefix: String,
    taken: Set<String>, lang: Lang
  ) -> BoardStart {
    // A fork's PR has no head branch to push back to: the task says to commit to the branch it starts on.
    let forkPr = pr != nil && pr?.headRef == nil
    return BoardStart(
      link: GitHubLink(
        repo: PullRequests.repoArg(detail.repo), kind: detail.kind == .issue ? .issue : .pr, number: detail.number),
      title: itemTitle(number: detail.number, title: detail.title),
      prompt: taskPrompt(detail, forkPr: forkPr, lang: lang),
      branch: startBranch(
        prefix: prefix, kind: detail.kind, number: detail.number, title: detail.title, headRef: pr?.headRef ?? nil,
        taken: taken),
      base: pr?.baseRef, startAt: pr?.startAt)
  }
}

// MARK: - The prompt list's pushes

/// Pushes a freshly built value: the newest build started wins, and the same value as last time is not pushed again
/// (prompt-push.ts). An actor, so a build that awaits lets a newer one start, as in JavaScript.
public actor PromptPusher<Value: Sendable> {
  private var started = 0
  private var sent: String?
  private let send: @Sendable (Value) -> Void
  private let key: @Sendable (Value) -> String

  public init(send: @escaping @Sendable (Value) -> Void, key: @escaping @Sendable (Value) -> String) {
    self.send = send
    self.key = key
  }

  /// Builds it, then pushes it unless a newer build started meanwhile (or it equals the last value pushed).
  public func push(_ build: @Sendable () async -> Value) async {
    started += 1
    let run = started
    let value = await build()
    guard run == started else { return }
    let k = key(value)
    guard k != sent else { return }
    sent = k
    send(value)
  }

  /// Nothing stands between phones any more: the next list goes out whatever it says.
  public func reset() { sent = nil }
}

// MARK: - Paired devices

/// A paired phone as the device file keeps it (devices.ts `StoredDevice`).
public struct StoredDevice: Hashable, Sendable {
  public var id: String
  public var name: String
  /// base64url of 32 bytes.
  public var secret: String
  public var lastSeenAt: Double?

  public init(id: String, name: String, secret: String, lastSeenAt: Double?) {
    self.id = id
    self.name = name
    self.secret = secret
    self.lastSeenAt = lastSeenAt
  }

  public var json: OrderedJSON {
    .fields([
      ("id", .string(id)), ("name", .string(name)), ("secret", .string(secret)),
      ("lastSeenAt", lastSeenAt.map(OrderedJSON.number) ?? .null),
    ])
  }

  public static let maxDevices = 20

  /// The device file's JSON → devices; an entry that is off is left out, at most `maxDevices`.
  public static func parseList(_ raw: OrderedJSON?) -> [StoredDevice] {
    var out: [StoredDevice] = []
    for item in raw?.array ?? [] {
      guard let d = item.object, let id = d["id"]?.string,
        JSCheck.matches(id, all: JSCheck.alnum(or: "_-"), min: 8, max: 64), let name = d["name"]?.string,
        let secret = d["secret"]?.string, Remote.fromBase64url(secret, count: 32) != nil
      else { continue }
      out.append(StoredDevice(id: id, name: name.jsSlice(0, 80), secret: secret, lastSeenAt: d["lastSeenAt"]?.number))
    }
    return Array(out.prefix(maxDevices))
  }

  /// A new phone's name: trimmed, at most 80 units, `iPhone` when empty.
  public static func deviceName(_ name: String) -> String {
    let kept = name.jsTrimmed.jsSlice(0, 80)
    return kept.isEmpty ? "iPhone" : kept
  }
}
