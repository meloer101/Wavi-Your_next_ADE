// What the phone and Wavi say to each other (PRD F22): the Swift side of src/shared/remote.ts and the shared types it
// uses (transcript-chat ChatItem, agent-events PendingPrompt, git-graph GitChanges, new-session NewSessionInfo). Field
// names are the JSON's; anything the Mac adds later is ignored, an unknown status reads as idle.
import Foundation

enum SessionStatus: String, Codable, Hashable, Sendable {
  case running, needsYou = "needs_you", doneUnread = "done_unread", idle, error, exited

  init(from decoder: Decoder) throws {
    self = SessionStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .idle
  }

  var label: String { Shared.statusLabel(rawValue) ?? rawValue }
}

struct RemoteProject: Codable, Hashable, Sendable, Identifiable {
  let id: String
  let name: String
}

struct RemoteShip: Codable, Hashable, Sendable {
  enum Stage: String, Codable, Sendable { case writing, glance, running }
  enum StepState: String, Codable, Sendable { case pending, working, done, failed }
  struct Step: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let label: String
    let state: StepState
    let note: String?
  }
  struct Texts: Codable, Hashable, Sendable {
    var commit: String
    var title: String
    var body: String
    var draft: Bool
  }
  struct Failure: Codable, Hashable, Sendable {
    let step: String
    let message: String
    let output: String?
    let conflicts: Bool
    let pushRefused: Bool
  }
  let kind: String
  let title: String
  let agent: String
  let stage: Stage
  let steps: [Step]
  let texts: Texts
  /// The glance's editable fields, top to bottom: commit / title / body / draft.
  let fields: [String]
  let submitLabel: String
  let error: Failure?
}

struct RemoteSession: Codable, Hashable, Sendable, Identifiable {
  let id: String
  let projectId: String
  let title: String
  let agent: String
  let status: SessionStatus
  let action: String?
  /// Epoch ms the status began.
  let since: Double?
  let activity: Double
  let branch: String?
  let reply: String?
  let ship: RemoteShip?
  let shipNotice: String?
  /// Model, effort and permission for this session (src/shared/session-settings.ts, Figma 64B–64F).
  var settings: SessionSettings? = nil
  /// What the agent ran this turn: 看板 · 进度's checks line (src/shared/turn-checks.ts).
  var checks: RemoteChecks? = nil
  /// The worktree's `+N −M` against its base; absent when both are 0 or unknown.
  var stat: RemoteStat? = nil
  /// The issue or PR the session works on (看板 · GitHub · 交给 agent).
  var github: GitHubLink? = nil
  /// The context window as the desktop's ring shows it (PRD F22 v1.230 ④); absent when the session has no reading.
  var context: RemoteContext? = nil
  /// The vendor (claude / codex) whose plan windows in `RemoteSessionList.usage` apply to this session, as the Mac picks it;
  /// absent when none applies, so the sheet shows no plan windows.
  var usageVendor: String? = nil
  /// The members folded under this session, counted on the Mac; the phone never counts. A group this phone cannot read
  /// is left off (decoded with `try?`): the session still shows.
  var group: RemoteGroup? = nil
  /// A terminal session with no conversation to read: its page is its terminal.
  var terminal: Bool? = nil

  private enum CodingKeys: String, CodingKey {
    case id, projectId, title, agent, status, action, since, activity, branch, reply, ship, shipNotice, settings, checks, stat, github, context, usageVendor, group, terminal
  }
}

// In an extension so the struct keeps its memberwise initializer.
extension RemoteSession {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    projectId = try c.decode(String.self, forKey: .projectId)
    title = try c.decode(String.self, forKey: .title)
    agent = try c.decode(String.self, forKey: .agent)
    status = try c.decode(SessionStatus.self, forKey: .status)
    action = try c.decodeIfPresent(String.self, forKey: .action)
    since = try c.decodeIfPresent(Double.self, forKey: .since)
    activity = try c.decode(Double.self, forKey: .activity)
    branch = try c.decodeIfPresent(String.self, forKey: .branch)
    reply = try c.decodeIfPresent(String.self, forKey: .reply)
    ship = try c.decodeIfPresent(RemoteShip.self, forKey: .ship)
    shipNotice = try c.decodeIfPresent(String.self, forKey: .shipNotice)
    settings = try c.decodeIfPresent(SessionSettings.self, forKey: .settings)
    checks = try c.decodeIfPresent(RemoteChecks.self, forKey: .checks)
    stat = try c.decodeIfPresent(RemoteStat.self, forKey: .stat)
    github = try c.decodeIfPresent(GitHubLink.self, forKey: .github)
    context = try c.decodeIfPresent(RemoteContext.self, forKey: .context)
    usageVendor = try c.decodeIfPresent(String.self, forKey: .usageVendor)
    group = try? c.decodeIfPresent(RemoteGroup.self, forKey: .group)
    terminal = try c.decodeIfPresent(Bool.self, forKey: .terminal)
  }
}

/// A session's members (src/shared/remote.ts `RemoteGroup`): direct ones in the group's order, `total` and `counts` at any depth.
struct RemoteGroup: Codable, Hashable, Sendable {
  let total: Int
  /// Most urgent status first; statuses with none are left out.
  let counts: [Count]
  let members: [RemoteMember]

  struct Count: Codable, Hashable, Sendable {
    let status: SessionStatus
    let count: Int
  }
}

struct RemoteMember: Codable, Hashable, Sendable, Identifiable {
  /// session / subagent / teammate / workflow; one this phone does not know reads as a subagent (a line, not tappable).
  enum Kind: String, Codable, Hashable, Sendable {
    case session, subagent, teammate, workflow

    init(from decoder: Decoder) throws {
      self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .subagent
    }
  }

  /// A `session` member's id is a session id in the same list.
  let id: String
  let kind: Kind
  let title: String
  let status: SessionStatus
  /// The model of a subagent / teammate, the phase of a workflow run.
  let meta: String?
}

/// One session's context window (src/shared/remote.ts `RemoteContext`). `high` is worked out on the Mac; the phone never
/// re-derives the 20k / 80 % rule.
struct RemoteContext: Codable, Hashable, Sendable {
  /// 0–100.
  let percent: Double
  let usedTokens: Double?
  let windowTokens: Double?
  /// The agent's compaction point on the 0–100 scale; absent when it is not known.
  let markPercent: Double?
  let high: Bool
}

/// A vendor's plan windows (`RemoteVendorUsage`): the phone matches a session to it by its agent (`usageVendor`).
struct RemoteVendorUsage: Codable, Hashable, Sendable {
  struct Window: Codable, Hashable, Sendable, Identifiable {
    let minutes: Int
    let scope: String?
    /// 0–100.
    let percent: Double
    /// Epoch ms.
    let resetsAt: Double?

    var id: String { scope.map { "\(minutes):\($0)" } ?? String(minutes) }
  }
  /// claude / codex
  let vendor: String
  let plan: String?
  let windows: [Window]
}

/// 这一轮跑过的检查 as the phone shows it (turn-checks.ts `TurnCheckView`): the turns, without the runs.
struct RemoteChecks: Codable, Hashable, Sendable {
  enum Turn: String, Codable, Sendable { case current, previous }
  struct Kind: Codable, Hashable, Sendable {
    /// test / lint / typecheck / build
    let kind: String
    /// pass / fail / unknown / not-run
    let status: String
  }
  let turn: Turn
  let kinds: [Kind]
}

struct RemoteStat: Codable, Hashable, Sendable {
  let added: Int
  let removed: Int
}

/// An issue or PR of a repository (`host/owner/name`); src/shared/types.ts `GitHubLink`.
struct GitHubLink: Codable, Hashable, Sendable {
  let repo: String
  /// issue / pr
  let kind: String
  let number: Int
}

/// 看板 · GitHub's 交给 agent (PRD F22 v1.229 ⑤): the item a new session works on.
struct GitHubTask: Codable, Hashable, Sendable {
  let link: GitHubLink
  let title: String
  /// A PR's head: where its worktree starts.
  let startAt: String?
}

struct SessionSettings: Codable, Hashable, Sendable {
  struct Value: Codable, Hashable, Sendable {
    let value: String
    let label: String
  }

  struct Item: Codable, Hashable, Sendable {
    /// model / effort / permission
    let kind: String
    let current: String
    let values: [Value]
    var currentLabel: String { values.first { $0.value == current }?.label ?? current }
  }

  let items: [Item]
  /// "running": the agent is mid-turn in its terminal, nothing changes until it stops (64E).
  let locked: String?
  /// Shown, never changed (64F).
  let readOnly: Bool?
}

struct RemoteSessionList: Codable, Hashable, Sendable {
  var projects: [RemoteProject]
  var sessions: [RemoteSession]
  /// The plan windows of each vendor that has any (PRD F22 v1.230 ④).
  var usage: [RemoteVendorUsage]? = nil
  static let empty = RemoteSessionList(projects: [], sessions: [])
}

struct RemoteExit: Codable, Hashable, Sendable {
  /// main / pr / push-pr / open-pr
  let kind: String
  let label: String
  let blocker: String?
  let url: String?
}

struct RemoteExits: Codable, Hashable, Sendable {
  struct PR: Codable, Hashable, Sendable {
    let number: Int
    let state: String
    let url: String
  }
  struct Archive: Codable, Hashable, Sendable { let blocker: String? }
  let primary: RemoteExit?
  let secondary: RemoteExit?
  let pr: PR?
  let base: String?
  let baseProtected: Bool?
  let archive: Archive
}

struct DiffHunk: Codable, Hashable, Sendable {
  let oldStart: Int
  let newStart: Int
  let lines: [String]
}

struct ToolDiff: Codable, Hashable, Sendable {
  let path: String
  let hunks: [DiffHunk]
  let added: Int
  let removed: Int
  let truncated: Bool
}

/// One item of a session's conversation (transcript-chat.ts): `kind` is user / text / thinking / tool / system / unknown.
/// One item of an agent's task list: `status` is pending / in_progress / completed.
struct ChatTodo: Codable, Hashable, Sendable {
  let text: String
  let status: String
}

struct ChatItem: Codable, Hashable, Sendable, Identifiable {
  let kind: String
  let id: String
  let at: Double
  var text: String? = nil
  var images: Int? = nil
  /// The phone's own, never sent by the Mac: the files (not photos) a message still being sent carries, by name.
  var attached: [String]? = nil
  var ms: Double? = nil
  var name: String? = nil
  var arg: String? = nil
  /// running / ok / error
  var state: String? = nil
  var output: String? = nil
  /// A shell call's exit code, when the agent reports one (Codex; Claude does not).
  var exit: Int? = nil
  var diff: ToolDiff? = nil
  /// A change to more than one file: every file, `diff` being the first.
  var files: [ToolDiff]? = nil
  /// A subagent's own item: the id of the call that started it.
  var parent: String? = nil
  /// A task-list call (TodoWrite, a plan): the whole list after it.
  var todos: [ChatTodo]? = nil

  /// Every file a call changed.
  var changes: [ToolDiff] { files ?? diff.map { [$0] } ?? [] }
}

struct PermissionRule: Codable, Hashable, Sendable {
  let tool: String
  let content: String?
}

struct AllowAlwaysScope: Codable, Hashable, Sendable {
  let scope: String
  let rules: [PermissionRule]
}

struct QuestionOption: Codable, Hashable, Sendable {
  let label: String
  let description: String?
}

struct AgentQuestion: Codable, Hashable, Sendable {
  let question: String
  let multiSelect: Bool
  let options: [QuestionOption]
}

/// A permission request, an AskUserQuestion or a plan a GUI session waits on; `answerable` while an answer from the phone
/// reaches it.
struct RemotePrompt: Codable, Hashable, Sendable, Identifiable {
  /// permission / question / plan
  let kind: String
  let id: String
  let sessionId: String
  let createdAt: Double
  let answerable: Bool
  var tool: String? = nil
  var input: [String: JSONValue]? = nil
  var summary: String? = nil
  var canAllowAlways: Bool? = nil
  var allowAlways: AllowAlwaysScope? = nil
  var questions: [AgentQuestion]? = nil
  /// The plan, as Markdown (a GUI session's plan; the phone's sheet is Figma 100, not drawn yet).
  var plan: String? = nil
}

struct GitFileChange: Codable, Hashable, Sendable {
  let path: String
  let oldPath: String?
  /// M / A / D / R / C / U / T
  let status: String
  let added: Int?
  let removed: Int?
  let untracked: Bool?
  let nested: Bool?
  let tooLarge: Bool?
}

struct GitChanges: Codable, Hashable, Sendable {
  let branch: String?
  let base: String?
  let ahead: Int
  let behind: Int
  let uncommitted: [GitFileChange]
  let committed: [GitFileChange]
}

struct NewSessionBranch: Codable, Hashable, Sendable {
  let name: String
  let remote: Bool
}

struct NewSessionInfo: Codable, Hashable, Sendable {
  let repo: Bool
  let currentBranch: String?
  let defaultBranch: String?
  let branches: [NewSessionBranch]
  let prefix: String
}

// MARK: - 看板 · GitHub (PRD F22 v1.229 ⑤, src/shared/github-board.ts)

/// `host/owner/name`, as gh and the branch names have it.
struct GitHubRepo: Codable, Hashable, Sendable {
  let host: String
  let owner: String
  let name: String
}

struct CheckSummaryFailure: Codable, Hashable, Sendable {
  let name: String
}

/// What a list row says about a PR's checks (pull-requests.ts `ChecksSummary`).
struct ChecksSummary: Codable, Hashable, Sendable {
  /// none / pending / passing / failing
  let state: String
  let total: Int
  let pending: Int
  let failing: [CheckSummaryFailure]
}

/// One row of a project's GitHub list (issue or PR).
struct BoardItem: Codable, Hashable, Sendable {
  /// issue / pr
  let kind: String
  let number: Int
  let title: String
  let author: String
  let labels: [String]
  let comments: Int
  /// Epoch ms.
  let updatedAt: Double
}

/// A PR row: an item plus what only a PR has.
struct BoardPr: Codable, Hashable, Sendable {
  let kind: String
  let number: Int
  let title: String
  let author: String
  let labels: [String]
  let comments: Int
  let updatedAt: Double
  let draft: Bool
  /// approved / changes-requested / review-required; null when GitHub has no verdict.
  let review: String?
  /// The gh user is among the requested reviewers.
  let reviewRequestedFromMe: Bool
  let checks: ChecksSummary
}

/// One project's board: `state` is ok / not-github / error (an error carries `message`).
struct BoardProject: Codable, Hashable, Sendable {
  let state: String
  let repo: GitHubRepo?
  let issues: [BoardItem]?
  let prs: [BoardPr]?
  let message: String?
}

/// The `github-board` answer: gh's own state when it cannot answer at all (not installed, signed out), else each
/// project's board in the session list's order.
struct GitHubBoard: Codable, Hashable, Sendable {
  struct Project: Codable, Hashable, Sendable {
    let project: String
    let board: BoardProject
  }
  /// ready / checking / missing / signed-out
  let gh: String
  let projects: [Project]?
}

struct BoardComment: Codable, Hashable, Sendable {
  let author: String
  /// Epoch ms.
  let createdAt: Double
  /// Markdown as written on GitHub, capped. Untrusted.
  let body: String
}

/// A PR's branched side of a detail (github-board.ts `BoardDetail.pr`).
struct BoardDetailPr: Codable, Hashable, Sendable {
  struct Check: Codable, Hashable, Sendable {
    let name: String
    /// passed / failed / pending
    let verdict: String
    let startedAt: Double?
    let completedAt: Double?
  }
  let draft: Bool
  let headRef: String
  let baseRef: String
  /// The PR comes from a fork: nothing is pushed back to it.
  let crossRepo: Bool
  let additions: Int
  let deletions: Int
  let changedFiles: Int
  let review: String?
  let checks: [Check]
}

/// One item's body and comments (github-board.ts `BoardDetail`).
struct BoardDetail: Codable, Hashable, Sendable {
  /// issue / pr
  let kind: String
  let repo: GitHubRepo
  let number: Int
  let title: String
  let url: String
  /// open / closed / merged
  let state: String
  let author: String
  let createdAt: Double
  let labels: [String]
  let assignees: [String]
  let body: String
  /// The newest comments, oldest first.
  let comments: [BoardComment]
  let commentCount: Int
  let pr: BoardDetailPr?
}

/// The `github-detail` answer: `ok` with `detail`, or the reason it could not be read.
struct BoardDetailResult: Codable, Hashable, Sendable {
  let ok: Bool
  let detail: BoardDetail?
  let message: String?
}

/// The `github-start` answer: what the phone's 交给 agent form fills in.
/// 搜索 · 已归档's rows (PRD F22 v1.372 ④): one archived worktree, titled by its first session, else its branch.
struct RemoteArchived: Codable, Hashable, Sendable, Identifiable {
  let worktree: String
  let title: String
  let project: String
  let branch: String
  /// When it was archived (ms).
  let at: Double
  var id: String { worktree }
}

/// The answer to `archived`.
struct ArchivedList: Codable, Sendable { let items: [RemoteArchived] }

/// The answer to `restore`: the worktree's first session, opened on the phone.
struct Restored: Codable, Sendable { let session: String? }

struct GitHubStart: Codable, Hashable, Sendable {
  let link: GitHubLink
  /// `#139 …`: the session's title.
  let title: String
  /// The first message (`taskPrompt`), editable in the form.
  let prompt: String
  /// The branch the new worktree gets.
  let branch: String
  /// What it merges into: a PR's base; null = the project's default.
  let base: String?
  /// A PR's head, where the worktree starts.
  let startAt: String?
}

struct Hello: Codable, Sendable {
  let name: String
  /// REMOTE_PROTOCOL; absent from a Mac before it (that Mac speaks 1).
  let `protocol`: Int?
  let urls: [String]?
}

/// What a GUI session's conversation holds besides its items, whole in every page and push: what is absent is not so any
/// more. Never there for a conversation the Mac reads from a transcript.
struct FeedNow: Equatable, Sendable {
  struct Live: Codable, Equatable, Sendable {
    /// text / thinking
    let kind: String
    let text: String
  }
  struct Queued: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let text: String
  }
  /// What the agent is writing, not an item yet.
  var live: Live?
  /// Messages waiting on the Mac for the running turn to end, oldest first.
  var queued: [Queued] = []
  /// Why the agent could not start, or ended.
  var failure: String?
  /// The agent is starting (or reading its conversation back).
  var starting = false
}

struct FeedUpdate: Codable, Sendable {
  let session: String
  let items: [ChatItem]
  let start: Int
  let reset: Bool?
  var live: FeedNow.Live? = nil
  var queued: [FeedNow.Queued]? = nil
  var failure: String? = nil
  var starting: Bool? = nil

  var now: FeedNow { FeedNow(live: live, queued: queued ?? [], failure: failure, starting: starting ?? false) }
}

/// A piece of a terminal row in one style (src/shared/remote.ts `RemoteTerminalRun`).
struct TerminalRun: Codable, Equatable, Sendable {
  enum Color: Codable, Equatable, Sendable {
    /// ANSI, 0–255
    case ansi(Int)
    /// `#rrggbb`
    case hex(String)

    init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let code = try? value.decode(Int.self) { self = .ansi(code) } else { self = .hex(try value.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
      var value = encoder.singleValueContainer()
      switch self {
      case .ansi(let code): try value.encode(code)
      case .hex(let hex): try value.encode(hex)
      }
    }
  }

  let t: String
  var f: Color? = nil
  var b: Color? = nil
  /// 1 bold, 2 dim, 4 italic, 8 underline, 16 inverse, 32 struck through, 64 every character two cells wide
  var s: Int? = nil

  func has(_ bit: Int) -> Bool { (s ?? 0) & bit != 0 }
}

/// A terminal's screen and recent lines, the rows this phone does not have (src/shared/remote.ts `RemoteTerminal`).
struct TerminalUpdate: Codable, Sendable {
  struct Row: Codable, Sendable {
    let at: Int
    let runs: [TerminalRun]
  }
  struct Cursor: Codable, Equatable, Sendable {
    let at: Int
    let col: Int
  }
  let session: String
  let start: Int
  let end: Int
  let cols: Int
  var reset: Bool? = nil
  let rows: [Row]
  var cursor: Cursor? = nil
  /// A full-screen program: it scrolls its own view.
  var full: Bool? = nil
}

struct RemotePhoto: Codable, Hashable, Sendable {
  /// A photo's made-up name, or a file's own (文件, Figma B5 / C4): the Mac keeps a file's name, so its type shows.
  let name: String
  /// base64 of the file
  let data: String
}

/// One / 命令 entry (Figma C4): a command or a skill the session's agent reported.
struct RemoteCommand: Codable, Hashable, Sendable, Identifiable {
  let name: String
  let description: String
  var hint: String? = nil
  let skill: Bool
  var id: String { "\(skill ? "s" : "c"):\(name)" }
}

/// The answer to `commands`.
struct CommandList: Codable, Sendable { let items: [RemoteCommand] }

// MARK: - 看板 · 任务 (PRD F24, src/shared/schedule.ts)

/// When a task runs: `interval` (`minutes`), `daily` / `weekdays` (`time`, local HH:mm), `weekly` (`days`, 0 = Sunday,
/// and `time`) or `once` (`at`, ms).
struct ScheduleTiming: Codable, Hashable, Sendable {
  var kind: String
  var minutes: Int? = nil
  var days: [Int]? = nil
  var time: String? = nil
  var at: Double? = nil
}

/// 每次开新会话 (`new`: a worktree of the project from `base`, with the agent) or 发给已有会话 (`send`). The phone edits
/// the fields its sheet shows and hands the rest back as the Mac sent them.
struct ScheduleAction: Codable, Hashable, Sendable {
  var kind: String
  var projectId: String? = nil
  var base: String? = nil
  var agent: String? = nil
  var ui: String? = nil
  var autoArchive: Bool? = nil
  var model: String? = nil
  var permission: String? = nil
  var precheck: String? = nil
  var sessionId: String? = nil
}

/// What the Mac's sheet sends for a task (schedule.ts `ScheduleDraft`).
struct ScheduleDraft: Codable, Hashable, Sendable {
  var name: String
  var enabled: Bool
  var action: ScheduleAction
  var prompt: String
  var timing: ScheduleTiming
  /// `catch-up` / `skip`: what happens to a time the Mac missed.
  var missed: String
  /// Last day it may run (local YYYY-MM-DD).
  var until: String? = nil
}

/// One run of a task: `outcome` is running / opened / sent / archived / skipped / failed, `text` the Mac's own words.
struct RemoteScheduleRun: Codable, Hashable, Sendable {
  let planned: Double
  let at: Double
  let outcome: String
  let text: String
  var sessionId: String? = nil
}

/// One task of 看板 · 任务: its draft, `paused` when it turned itself off after failures, `next` (ms) while it will run.
struct RemoteSchedule: Codable, Hashable, Sendable, Identifiable {
  let id: String
  let name: String
  var enabled: Bool
  let action: ScheduleAction
  let prompt: String
  let timing: ScheduleTiming
  let missed: String
  var until: String? = nil
  var paused: Bool? = nil
  var next: Double? = nil
  let runs: [RemoteScheduleRun]

  var draft: ScheduleDraft {
    ScheduleDraft(name: name, enabled: enabled, action: action, prompt: prompt, timing: timing, missed: missed, until: until)
  }
}

// MARK: - 设置 · 自动化 and 指令 (PRD F22 v1.372, F27)

/// The answer to `mac-settings`: `section.key` of the Mac's settings file → on.
struct MacSwitches: Codable, Sendable {
  var switches: [String: Bool]
  /// 起始端口 (Figma F11); absent from a Mac before it.
  var portBase: Int? = nil
}

/// One CLI of 设置 · 智能体 (Figma F4, F8, F9): `precise` when Wavi knows its state exactly, `upgrade` the version that
/// would make it so, `install` the vendor's command.
struct RemoteAgentInfo: Codable, Hashable, Sendable, Identifiable {
  let agent: String
  let installed: Bool
  var version: String? = nil
  var precise: Bool? = nil
  var upgrade: String? = nil
  let install: String
  var id: String { agent }
}

struct AgentInfoList: Codable, Sendable { let items: [RemoteAgentInfo] }

/// The answer to `files` (… · 文件): one folder's entries, folders first.
struct DirListing: Codable, Sendable {
  struct Entry: Codable, Hashable, Sendable {
    let name: String
    let dir: Bool
  }
  let entries: [Entry]
}

// MARK: - 领取规则 (PRD F26, src/shared/issue-watch.ts)

/// What a project's issue watch is set to, as the Mac's settings row sends it. `mode`: members / all; `ui`: gui / cli.
struct IssueWatchDraft: Codable, Hashable, Sendable {
  var enabled: Bool
  var mode: String
  var label: String
  var agent: String
  var ui: String
  var model: String? = nil
  var permission: String? = nil
  var accept: String? = nil
}

/// 检查间隔 (minutes), 每个项目同时处理, 每个项目每天最多领.
struct IssueWatchBounds: Codable, Hashable, Sendable {
  var intervalMinutes: Int
  var concurrent: Int
  var daily: Int
}

/// One project of 领取规则: `github` is unknown / ok / not-github / error; `permissions` what its agent offers in its 界面
/// (no `value`: 默认).
struct RemoteIssueProject: Codable, Hashable, Sendable, Identifiable {
  struct Choice: Codable, Hashable, Sendable {
    var value: String? = nil
    let label: String
  }
  let project: String
  var draft: IssueWatchDraft
  let github: String
  var repo: String? = nil
  var error: String? = nil
  let today: Int
  let full: Bool
  let permissions: [Choice]
  var id: String { project }
}

/// The answer to `issue-rules`: the bounds, the installed agents with the 界面 each can be watched in, every project.
struct RemoteIssueRules: Codable, Sendable {
  struct Agent: Codable, Hashable, Sendable {
    let agent: String
    let gui: Bool
    let cli: Bool
  }
  var settings: IssueWatchBounds
  let agents: [Agent]
  var projects: [RemoteIssueProject]
}

struct IssueProjectSaved: Codable, Sendable { let item: RemoteIssueProject }

/// One user-level instruction file: `~/…`, whether it exists, the installed agents that read it.
struct RemoteInstructionFile: Codable, Hashable, Sendable, Identifiable {
  let path: String
  let exists: Bool
  let agents: [String]
  var id: String { path }
}

struct InstructionFileList: Codable, Sendable { let items: [RemoteInstructionFile] }

/// The answer to `instruction-read`.
struct InstructionFileText: Codable, Hashable, Sendable {
  let path: String
  let exists: Bool
  let text: String
}

/// The answers to `schedules` and `schedule-save`.
struct ScheduleList: Codable, Sendable { let items: [RemoteSchedule] }
struct ScheduleSaved: Codable, Sendable { let item: RemoteSchedule }

/// A file inside a session's folder, as the Mac reads it for the phone (src/shared/worktree-files.ts `FilePreview`):
/// `kind` is text / binary / too-large / missing, and only text carries the file.
struct RemoteFilePreview: Codable, Hashable, Sendable {
  let kind: String
  var text: String? = nil
}

/// What the phone may do to an exit (the Ship block's buttons).
enum ShipAction: Sendable {
  case start(exit: String)
  case edit(RemoteShip.Texts)
  case submit, retry, cancel, conflicts, switchPr

  var json: JSONValue {
    switch self {
    case .start(let exit): return .object(["do": .string("start"), "exit": .string(exit)])
    case .edit(let t):
      return .object(["do": .string("edit"), "texts": .object(["commit": .string(t.commit), "title": .string(t.title), "body": .string(t.body), "draft": .bool(t.draft)])])
    case .submit: return .object(["do": .string("submit")])
    case .retry: return .object(["do": .string("retry")])
    case .cancel: return .object(["do": .string("cancel")])
    case .conflicts: return .object(["do": .string("conflicts")])
    case .switchPr: return .object(["do": .string("switch-pr")])
    }
  }
}

/// Phone → Wavi (src/shared/remote.ts `PhoneCommand`); main validates every field again.
enum PhoneCommand: Sendable {
  case snapshot
  case watch(session: String?)
  /// Shows the watched session's terminal at this phone's size, until the phone leaves the session.
  case terminal(session: String, cols: Int, rows: Int)
  case terminalKey(session: String, key: String)
  /// Rows a full-screen program's own view scrolls by, up when negative.
  case terminalScroll(session: String, rows: Int)
  /// Starts a GUI session's agent again, after it could not start or ended (`FeedNow.failure`).
  case restart(session: String)
  case feed(session: String, before: Int)
  case send(session: String, text: String, photos: [RemotePhoto])
  case interrupt(session: String)
  /// `message`: with a deny, why (the agent reads it, PRD F22 v1.372, Figma C9).
  case permission(prompt: String, decision: String, message: String? = nil)
  /// 继续规划 / 批准，编辑时问我 / 批准并自动接受编辑 a GUI session's plan (PRD F22 v1.220 ①, the phone's sheet is Figma 100).
  case plan(prompt: String, decision: String)
  case answer(prompt: String, answers: [String: String])
  case newSessionInfo(project: String)
  /// `effort`, `permission`: 思考程度 and 模式 (Figma B5); `photos`: the first message's photos and files.
  case newSession(project: String, workdir: String, agent: String, base: String?, branch: String?, prompt: String?, model: String?, task: GitHubTask?, effort: String? = nil, permission: String? = nil, photos: [RemotePhoto] = [])
  /// The same command without a 看板 · GitHub task (the phone's own 新建会话): what every call site but the board's uses.
  static func newSession(project: String, workdir: String, agent: String, base: String?, branch: String?, prompt: String?, model: String?, effort: String? = nil, permission: String? = nil, photos: [RemotePhoto] = []) -> PhoneCommand {
    .newSession(project: project, workdir: workdir, agent: agent, base: base, branch: branch, prompt: prompt, model: model, task: nil, effort: effort, permission: permission, photos: photos)
  }
  case agentModels(agent: String)
  case changes(session: String)
  case diff(session: String, path: String, scope: String, oldPath: String?, untracked: Bool)
  /// The file a reply's chip names (PRD F22 v1.230): the path as written, inside the session's folder.
  case file(session: String, path: String)
  case exits(session: String)
  case ship(session: String, action: ShipAction)
  case archive(session: String)
  case setSetting(session: String, kind: String, value: String)
  /// 看板 · GitHub (PRD F22 v1.229 ⑤): every project's open issues and PRs; `force` skips the Mac's minute of cache.
  case githubBoard(scope: String, force: Bool)
  /// One item's body, comments and (for a PR) branches, size and checks.
  case githubDetail(project: String, kind: String, number: Int)
  /// What 交给 agent's form needs for the item (GitHubStart); a PR's head is fetched first.
  case githubStart(project: String, kind: String, number: Int)
  /// 标为已读, 重命名, 在 Mac 上打开 (PRD F22 v1.372 ④, Figma B3): the Mac's own controls for the session.
  case markRead(session: String)
  case rename(session: String, title: String)
  case showOnMac(session: String)
  /// 搜索 · 已归档: `{ items: [RemoteArchived] }`; 恢复 answers `{ session }`, the worktree's first session.
  case archived
  case restore(worktree: String)
  /// / 命令 (Figma C4): `{ items: [RemoteCommand] }`, empty for a terminal session.
  case commands(session: String)
  /// 看板 · 任务 (Figma E6): `{ items: [RemoteSchedule] }`.
  case schedules
  /// 新建 / 编辑定时任务 (Figma E7): a new task without `schedule`; answers `{ item }`.
  case scheduleSave(schedule: String?, draft: ScheduleDraft)
  /// on / off / run (立即运行) / remove.
  case scheduleAct(schedule: String, act: String)
  /// 设置 · 自动化 (Figma F7): `{ switches }`; one switch set by its `section.key`.
  case macSettings
  case macSetting(key: String, value: Bool)
  /// 设置 · 指令 (Figma F5 / F6): the files, one read, one written while it still holds `previous`.
  case instructions
  case instructionRead(agent: String)
  case instructionWrite(agent: String, text: String, previous: String)
  /// 起始端口 (Figma F11).
  case portBase(Int)
  /// 设置 · 智能体: `{ items: [RemoteAgentInfo] }`.
  case agents
  /// 领取规则 (Figma F12 / F13): RemoteIssueRules; one project's rules (answers `{ item }`); the bounds.
  case issueRules
  case issueProject(project: String, draft: IssueWatchDraft)
  case issueSettings(IssueWatchBounds)
  /// … · 文件 (Figma C5′): one folder of the session's folder ('' for its top).
  case files(session: String, dir: String)
  /// 让 <agent> 审阅改动 (PRD F13, Figma C5): `{ session }`, the new session of `agent` in this one's worktree.
  case review(session: String, agent: String)

  /// A permission answer's decision, or `skip` for a question set answered with none (for the receipt it leaves).
  var decision: String? {
    switch self {
    case .permission(_, let d, _): d
    case .answer(_, let answers) where answers.isEmpty: "skip"
    default: nil
    }
  }

  var fields: [String: JSONValue] {
    switch self {
    case .snapshot: return ["type": .string("snapshot")]
    case .terminal(let s, let cols, let rows):
      return ["type": .string("terminal"), "session": .string(s), "cols": .number(Double(cols)), "rows": .number(Double(rows))]
    case .terminalKey(let s, let key): return ["type": .string("terminal-key"), "session": .string(s), "key": .string(key)]
    case .terminalScroll(let s, let rows):
      return ["type": .string("terminal-scroll"), "session": .string(s), "rows": .number(Double(rows))]
    case .restart(let s): return ["type": .string("restart"), "session": .string(s)]
    case .watch(let s): return ["type": .string("watch"), "session": s.map { .string($0) } ?? .null]
    case .feed(let s, let before): return ["type": .string("feed"), "session": .string(s), "before": .number(Double(before))]
    case .send(let s, let text, let photos): return ["type": .string("send"), "session": .string(s), "text": .string(text), "photos": .from(photos)]
    case .interrupt(let s): return ["type": .string("interrupt"), "session": .string(s)]
    case .permission(let p, let d, let m):
      var out: [String: JSONValue] = ["type": .string("permission"), "prompt": .string(p), "decision": .string(d)]
      if let m { out["message"] = .string(m) }
      return out
    case .plan(let p, let d): return ["type": .string("plan"), "prompt": .string(p), "decision": .string(d)]
    case .answer(let p, let a): return ["type": .string("answer"), "prompt": .string(p), "answers": .object(a.mapValues { .string($0) })]
    case .newSessionInfo(let p): return ["type": .string("new-session-info"), "project": .string(p)]
    case .newSession(let project, let workdir, let agent, let base, let branch, let prompt, let model, let task, let effort, let permission, let photos):
      var f: [String: JSONValue] = ["type": .string("new-session"), "project": .string(project), "workdir": .string(workdir), "agent": .string(agent)]
      if let base { f["base"] = .string(base) }
      if let branch { f["branch"] = .string(branch) }
      if let prompt { f["prompt"] = .string(prompt) }
      if let model { f["model"] = .string(model) }
      if let effort { f["effort"] = .string(effort) }
      if let permission { f["permission"] = .string(permission) }
      if !photos.isEmpty { f["photos"] = .from(photos) }
      if let task { f["task"] = .from(task) }
      return f
    case .agentModels(let agent): return ["type": .string("agent-models"), "agent": .string(agent)]
    case .changes(let s): return ["type": .string("changes"), "session": .string(s)]
    case .diff(let s, let path, let scope, let oldPath, let untracked):
      var f: [String: JSONValue] = ["type": .string("diff"), "session": .string(s), "path": .string(path), "scope": .string(scope)]
      if let oldPath { f["oldPath"] = .string(oldPath) }
      if untracked { f["untracked"] = .bool(true) }
      return f
    case .file(let s, let path): return ["type": .string("file"), "session": .string(s), "path": .string(path)]
    case .exits(let s): return ["type": .string("exits"), "session": .string(s)]
    case .ship(let s, let action): return ["type": .string("ship"), "session": .string(s), "action": action.json]
    case .archive(let s): return ["type": .string("archive"), "session": .string(s)]
    case .setSetting(let s, let kind, let value): return ["type": .string("set-setting"), "session": .string(s), "kind": .string(kind), "value": .string(value)]
    case .githubBoard(let scope, let force):
      var f: [String: JSONValue] = ["type": .string("github-board"), "scope": .string(scope)]
      if force { f["force"] = .bool(true) }
      return f
    case .githubDetail(let project, let kind, let number):
      return ["type": .string("github-detail"), "project": .string(project), "kind": .string(kind), "number": .number(Double(number))]
    case .githubStart(let project, let kind, let number):
      return ["type": .string("github-start"), "project": .string(project), "kind": .string(kind), "number": .number(Double(number))]
    case .markRead(let s): return ["type": .string("mark-read"), "session": .string(s)]
    case .rename(let s, let title): return ["type": .string("rename"), "session": .string(s), "title": .string(title)]
    case .showOnMac(let s): return ["type": .string("show-on-mac"), "session": .string(s)]
    case .archived: return ["type": .string("archived")]
    case .restore(let w): return ["type": .string("restore"), "worktree": .string(w)]
    case .commands(let s): return ["type": .string("commands"), "session": .string(s)]
    case .schedules: return ["type": .string("schedules")]
    case .scheduleSave(let id, let draft):
      var f: [String: JSONValue] = ["type": .string("schedule-save"), "draft": .from(draft)]
      if let id { f["schedule"] = .string(id) }
      return f
    case .scheduleAct(let id, let act): return ["type": .string("schedule-act"), "schedule": .string(id), "act": .string(act)]
    case .macSettings: return ["type": .string("mac-settings")]
    case .macSetting(let key, let value): return ["type": .string("mac-setting"), "key": .string(key), "value": .bool(value)]
    case .instructions: return ["type": .string("instructions")]
    case .instructionRead(let agent): return ["type": .string("instruction-read"), "agent": .string(agent)]
    case .instructionWrite(let agent, let text, let previous):
      return ["type": .string("instruction-write"), "agent": .string(agent), "text": .string(text), "previous": .string(previous)]
    case .portBase(let value): return ["type": .string("port-base"), "value": .number(Double(value))]
    case .agents: return ["type": .string("agents")]
    case .issueRules: return ["type": .string("issue-rules")]
    case .issueProject(let project, let draft): return ["type": .string("issue-project"), "project": .string(project), "draft": .from(draft)]
    case .issueSettings(let bounds): return ["type": .string("issue-settings"), "settings": .from(bounds)]
    case .files(let s, let dir): return ["type": .string("files"), "session": .string(s), "dir": .string(dir)]
    case .review(let s, let agent): return ["type": .string("review"), "session": .string(s), "agent": .string(agent)]
    }
  }
}

/// A request's answer: `data` on success, the reason otherwise (the Mac's, in the Mac's language for now: PRD v1.193).
enum RemoteResult: Sendable {
  case ok(JSONValue?)
  case failed(String)
  /// No answer within the time the request allowed.
  case timedOut

  var error: String? {
    switch self {
    case .ok: nil
    case .failed(let e): e
    case .timedOut: String(localized: "超时")
    }
  }

  func decode<T: Decodable>(_ type: T.Type) -> T? {
    if case .ok(let data) = self { return data?.decode(T.self) }
    return nil
  }
}
