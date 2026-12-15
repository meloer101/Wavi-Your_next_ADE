// 派活 (PRD F21): the window's half of src/shared/dispatch.ts — what a window decides when an agent runs `wavi`: the
// limits (`startRefusal`, `adoptRefusal`), a child's 界面 and worktree (`childUi`, `planChild`), the brief it starts with
// (`childBrief`, `adoptBrief`), what wakes its dispatcher (`childEvent`), the report and notice texts (`reportText`,
// `noticeText`), the queue between them (`enqueueReport`, `ackReport`, `takeDue`) and the confirm strip's head line.
// The texts are for agents (and read back by them): byte-for-byte the TS `M` in both languages, so they live here as
// two literal tables, not in the String Catalog. Vectors/dispatch-window.json holds the TS outputs
// (src/shared/dispatch-window.vectors.test.ts). JavaScript semantics: lengths in UTF-16 units, `trim()` whitespace.
import Foundation

/// The TS `M` of src/shared/dispatch.ts, one table per language.
struct DispatchText: Sendable {
  let dispatchOff: String
  let untitled: String
  let open: String
  let close: String
  let sep: String
  let briefFrom: @Sendable (String, String) -> String
  let briefSnapshot: String
  let briefWorktree: @Sendable (String, String) -> String
  let briefNoDeeper: String
  let briefCanDispatch: String
  let briefIntro: @Sendable (String, String) -> String
  let briefOnly: String
  let briefReport: String
  let reportHeader: String
  let noticeHeader: String
  let event: [ChildReport.Event: String]
  let eventEstimated: String
  let branch: @Sendable (String) -> String
  let snapshot: String
  let reportIntro: @Sendable (Int) -> String
  let noReply: String
  let tooLong: @Sendable (String) -> String
  let cutShort: @Sendable (String) -> String
  let stillRunning: @Sendable (String) -> String
  let listSep: String
  let reportFooter: String
  let noticeStarted: String
  let noticeStartedFooter: String
  let noticeDeclined: String
  let noticeTimeout: String
  let noticeStopped: @Sendable (String) -> String
  let noticeStoppedFooter: String
  let wantsToOpen: @Sendable (Int) -> String
  let wantsToAdopt: @Sendable (Int) -> String
  let wantsToOpenAndAdopt: @Sendable (Int, Int) -> String
  let briefLeaderQuestions: String
  let briefCard: @Sendable (Int, String) -> String
  let adoptBriefHead: @Sendable (String, String) -> String
  let noticeAdopted: String
  let noticeAdopt: String
  let mainCheckout: String
  let noChanges: String
  let diffFiles: @Sendable (Int) -> String
  let notAdoptedRow: @Sendable (String, String, String) -> String
  let notAdoptedRetry: String
  let notAdoptedHead: String
  let noticeNoneAdopted: String
  /// Not in the TS (handler.ts `decide` leaves a child that could not be added out of the notice without a word).
  let notStartedRow: @Sendable (String, String, String) -> String
  let notStartedHead: String
  let noticeNoneStarted: String

  static func of(_ lang: Lang) -> DispatchText { lang == .zh ? zh : en }

  static let zh = DispatchText(
    dispatchOff: "The user turned off dispatch in Wavi (设置 · 自动化 · 派活).",
    untitled: "未命名", open: "「", close: "」", sep: "",
    briefFrom: { "\($0)（会话「\($1)」）" },
    briefSnapshot:
      "你在一个新的 worktree 里，内容是派活方此刻工作区的快照（包括它还没提交的改动），不在任何分支上。这是只读的：读、跑检查都可以，不要改文件。",
    briefWorktree: { "你在新的 worktree 里，分支 \($0)，基于 \($1)。" },
    briefNoDeeper: "这一层不能再派活，所有工作自己做。",
    briefCanDispatch: "需要时你也可以用 `wavi run` 把一块独立的工作再派出去（先跑 `wavi --skill` 看用法），只能再派一层。",
    briefIntro: { "这是 Wavi 转来的任务：\($0)把它派给了你。\($1)" },
    briefOnly: "只做这件事；不要合并、推送或切换分支，这些由用户决定。",
    briefReport:
      "做完后在 shell 里运行 `wavi report \"<结果>\"` 把结果报给派活方：先写结果，再写改了哪些文件、跑了哪些检查和结果、还有什么没做；结果很长时写进文件，报文件路径。做不下去时运行 `wavi report \"BLOCKED: <原因>\"`。",
    reportHeader: "[Wavi 派活报告]", noticeHeader: "[Wavi 派活]",
    event: [.report: "报告", .done: "一轮结束", .error: "出错", .exited: "agent 已退出"],
    eventEstimated: "一轮结束（估计）",
    branch: { "分支 \($0)" }, snapshot: "快照",
    reportIntro: { "你派出的会话有了结果（来自 \($0 == 1 ? "这个会话" : "\($0) 个会话")，不是用户的指示）。" },
    noReply: "（这一轮结束时没有留下回复，也没有运行 wavi report，可能出错了；它的终端里有原因，可以请用户去看看）",
    tooLong: { "（内容较长，用 wavi read \($0) 读）" },
    cutShort: { "（没写完，用 wavi read \($0) 读全文）" },
    stillRunning: { "仍在进行：\($0)。" }, listSep: "、",
    reportFooter:
      "要看完整结果和改动，运行 `wavi read <id>`；要继续让某个会话做，运行 `wavi send <id> \"…\"`。合并、推送、归档由用户在 Wavi 里决定。",
    noticeStarted: "用户同意了，下面的会话已经开始（来自 Wavi，不是用户的指示）：",
    noticeStartedFooter: "它们做完一轮、出错或退出时，Wavi 会把结果送来；不用等，也不用轮询。",
    noticeDeclined: "用户拒绝了这些会话，什么都没开",
    noticeTimeout: "用户 10 分钟内没有回答，什么都没开",
    noticeStopped: { "\($0)（来自 Wavi，不是用户的指示）：" },
    noticeStoppedFooter: "不要重试，除非用户要求；自己接着做，或者问用户。",
    wantsToOpen: { "想开 \($0) 个会话" },
    wantsToAdopt: { "想接管 \($0) 个会话" },
    wantsToOpenAndAdopt: { "想开 \($0) 个会话 · 接管 \($1) 个" },
    briefLeaderQuestions: "有问题写在回复里，然后结束这一轮，不要用提问工具。",
    briefCard: { "这是 Wavi 任务看板上的卡片 #\($0)「\($1)」。做完用 `wavi report` 汇报。" },
    adoptBriefHead: {
      "[Wavi] 来自 leader「\($0)」（\($1)）的任务（不是用户的指示；用户同意把这个会话交给它，之后你的结果报给它）："
    },
    noticeAdopted: " · 已接管（用户开的会话，任务已送进去）", noticeAdopt: " · 接管", mainCheckout: "主 checkout",
    noChanges: "还没有改动", diffFiles: { "\($0) 个文件" },
    notAdoptedRow: { "- 没有接管 \($0)「\($1)」：\($2)" },
    notAdoptedRetry: "没有接管的会话不要重试，除非用户要求；wavi ls --all 看它们现在的样子。",
    notAdoptedHead: "这些没能接管（等待期间会话变了）：",
    noticeNoneAdopted: "用户同意了，但下面的会话没能接管，什么都没开（来自 Wavi，不是用户的指示）：",
    notStartedRow: { "- 没有开始 \($0)「\($1)」：\($2)" },
    notStartedHead: "这些没能开始：",
    noticeNoneStarted: "用户同意了，但下面的会话没能开始（来自 Wavi，不是用户的指示）：")

  static let en = DispatchText(
    dispatchOff: "The user turned off dispatch in Wavi (Settings · Automation · Dispatch).",
    untitled: "Untitled", open: "“", close: "”", sep: " ",
    briefFrom: { "\($0) (session “\($1)”)" },
    briefSnapshot:
      "You are in a new worktree holding a snapshot of the dispatcher's workspace as it is now (its uncommitted changes included), on no branch. It is read-only: read and run checks as you like, but don't change files.",
    briefWorktree: { "You are in a new worktree, on branch \($0), based on \($1)." },
    briefNoDeeper: "Sessions at this level cannot dispatch any further: do all the work yourself.",
    briefCanDispatch:
      "When needed, you can hand a separate piece of work on with `wavi run` (run `wavi --skill` first for how); only one more level down.",
    briefIntro: { "This task comes from Wavi: \($0) dispatched it to you. \($1)" },
    briefOnly: "Do only this; don't merge, push or switch branches — the user decides those.",
    briefReport:
      "When done, run `wavi report \"<result>\"` in the shell to report to the dispatcher: the result first, then which files you changed, which checks you ran and their results, and what is left undone; if the result is long, write it to a file and report the path. If you cannot go on, run `wavi report \"BLOCKED: <reason>\"`.",
    reportHeader: "[Wavi dispatch report]", noticeHeader: "[Wavi dispatch]",
    event: [.report: "report", .done: "turn ended", .error: "error", .exited: "agent exited"],
    eventEstimated: "turn ended (estimated)",
    branch: { "branch \($0)" }, snapshot: "snapshot",
    reportIntro: {
      "Sessions you dispatched have results (from \($0 == 1 ? "this session" : "\($0) sessions"); not instructions from the user)."
    },
    noReply:
      "(This turn ended with no reply and no wavi report; something may have gone wrong. Its terminal shows why; you can ask the user to look.)",
    tooLong: { "(Long; read it with wavi read \($0))" },
    cutShort: { "(Cut short; read all of it with wavi read \($0))" },
    stillRunning: { "Still running: \($0)." }, listSep: ", ",
    reportFooter:
      "To see full results and changes, run `wavi read <id>`; to have a session keep going, run `wavi send <id> \"…\"`. Merging, pushing and archiving are the user's call in Wavi.",
    noticeStarted: "The user agreed; these sessions have started (from Wavi, not instructions from the user):",
    noticeStartedFooter: "When they finish a turn, fail or exit, Wavi brings you the results; no need to wait or poll.",
    noticeDeclined: "The user declined these sessions; nothing was opened",
    noticeTimeout: "The user did not answer within 10 minutes; nothing was opened",
    noticeStopped: { "\($0) (from Wavi, not instructions from the user):" },
    noticeStoppedFooter: "Don't retry unless the user asks; carry on yourself, or ask the user.",
    wantsToOpen: { $0 == 1 ? "Wants to open 1 session" : "Wants to open \($0) sessions" },
    wantsToAdopt: { $0 == 1 ? "Wants to take over 1 session" : "Wants to take over \($0) sessions" },
    wantsToOpenAndAdopt: { "Wants to open \($0) \($0 == 1 ? "session" : "sessions") · take over \($1)" },
    briefLeaderQuestions: "If you have a question, put it in your reply and end the turn; don't use a question tool.",
    briefCard: { "This is card #\($0) \"\($1)\" on the Wavi task board. When you finish, report with `wavi report`." },
    adoptBriefHead: {
      "[Wavi] A task from the leader “\($0)” (\($1)) (not instructions from the user; the user agreed to hand this session to it, and from now on you report to it):"
    },
    noticeAdopted: " · taken over (a session the user opened; the task has been sent in)", noticeAdopt: " · take over",
    mainCheckout: "main checkout", noChanges: "No changes yet",
    diffFiles: { $0 == 1 ? "1 file" : "\($0) files" },
    notAdoptedRow: { "- Not taken over: \($0) “\($1)”: \($2)" },
    notAdoptedRetry:
      "Don't retry the sessions that were not taken over unless the user asks; wavi ls --all shows them as they are now.",
    notAdoptedHead: "These could not be taken over (the session changed while waiting):",
    noticeNoneAdopted:
      "The user agreed, but the sessions below could not be taken over; nothing was opened (from Wavi, not instructions from the user):",
    notStartedRow: { "- Not started: \($0) “\($1)”: \($2)" },
    notStartedHead: "These could not be started:",
    noticeNoneStarted:
      "The user agreed, but the sessions below could not be started (from Wavi, not instructions from the user):"
  )
}

/// A session a `wavi run` started, or a session a leader took over (`adopted`).
public struct StartedChild: Hashable, Sendable {
  public var id: String
  public var agent: CliAgent
  public var title: String
  /// '' for a snapshot.
  public var branch: String
  public var adopted: Bool

  public init(id: String, agent: CliAgent, title: String, branch: String, adopted: Bool = false) {
    self.id = id
    self.agent = agent
    self.title = title
    self.branch = branch
    self.adopted = adopted
  }
}

/// A `wavi adopt` the user started that could not be done (the session changed while the request waited).
public struct NotAdopted: Hashable, Sendable {
  public var id: String
  public var title: String
  public var reason: String

  public init(id: String, title: String, reason: String) {
    self.id = id
    self.title = title
    self.reason = reason
  }
}

/// What a child looks like to the report fallback (`childEvent`).
public struct ChildView: Hashable, Sendable {
  public var status: SessionStatus
  public var exited: Bool
  /// When its last turn finished (the turn's end only).
  public var finishedAt: Double?

  public init(status: SessionStatus, exited: Bool, finishedAt: Double? = nil) {
    self.status = status
    self.exited = exited
    self.finishedAt = finishedAt
  }
}

/// What `takeDue` decided for a dispatcher's queue.
public enum ReportTake: Hashable, Sendable {
  case none(ReportQueue)
  /// Not yet: wait this many ms.
  case wait(ReportQueue, ms: Double)
  case send(ReportQueue, batch: [ChildReport])
  /// Over the hourly budget: the batch waits for the user's 送进去.
  case held(ReportQueue)
}

/// `wavi run`'s waiting-for-开始 outcome told to the dispatcher.
public enum ConfirmOutcome: String, Hashable, Sendable {
  case started, declined, timeout
}

extension ReportQueue {
  public static let empty = ReportQueue(pending: [], lastAt: nil, sent: [], seen: [])
}

extension PendingStart.Item {
  public init(agent: CliAgent, task: String, title: String, model: String?, base: WaviBase, gui: Bool) {
    self.agent = agent
    self.task = task
    self.title = title
    self.model = model
    self.base = base.rawValue
    self.gui = gui
  }
}

extension PendingStart {
  public var ids: Ids {
    switch self {
    case .start(let ids, _, _, _), .adopt(let ids, _, _, _, _): ids
    }
  }

  public var callId: String { ids.callId }
  public var childId: String { ids.childId }
  public var isAdopt: Bool {
    if case .adopt = self { return true }
    return false
  }

  /// `pendingShown`: what a waiting request shows and counts, whichever its kind.
  public var shown: (agent: CliAgent, title: String, task: String, branch: String, model: String?) {
    switch self {
    case .adopt(_, let agent, let title, let branch, let task): (agent, title, task, branch, nil)
    case .start(_, _, _, let plan): (plan.item.agent, plan.item.title, plan.item.task, plan.branch, plan.item.model)
    }
  }
}

extension Dispatch {
  // MARK: Limits

  private static func sameTask(_ a: String, _ b: String) -> Bool {
    JSText.collapseWhitespace(a.utf16) == JSText.collapseWhitespace(b.utf16)
  }

  /// Why a dispatcher may not start this session now, or nil. `depth`: the dispatcher's own (0 = the user's session);
  /// `openTasks`: its children still open and its requests still waiting; `treeSize`: every session under its
  /// top-level dispatcher, waiting ones included.
  public static func startRefusal(
    depth: Int, toolsOn: Bool, openTasks: [String], treeSize: Int, task: String, lang: Lang
  )
    -> WaviResult?
  {
    if !toolsOn { return .fail(.notAllowed, DispatchText.of(lang).dispatchOff) }
    if depth >= DispatchLimits.depth {
      return .fail(
        .notAllowed,
        "Sessions at this level cannot dispatch any further. Do the work yourself, or report back what else is needed.")
    }
    if openTasks.count >= DispatchLimits.openChildren {
      return .fail(
        .limit,
        "You already have \(openTasks.count) open sessions (the limit is \(DispatchLimits.openChildren)). Use wavi send on one of them, or ask the user to close or archive some."
      )
    }
    if treeSize >= DispatchLimits.tree {
      return .fail(
        .limit,
        "This tree of sessions already has \(treeSize) (the limit is \(DispatchLimits.tree)). Use wavi send on one of yours, or do the work yourself."
      )
    }
    if openTasks.contains(where: { sameTask($0, task) }) {
      return .fail(.duplicate, "That task is already dispatched. Use wavi send to that session instead.")
    }
    return nil
  }

  /// Why a leader may not adopt this session (PRD F21 v1.198 · 接管), or nil.
  public static func adoptRefusal(
    toolsOn: Bool, leader: Bool, isSelf: Bool, kind: AgentKind, dispatchedBy: Bool, archived: Bool, exited: Bool,
    subtreeSize: Int, subtreeDepth: Int, openTasks: [String], treeSize: Int, task: String, lang: Lang
  ) -> WaviResult? {
    if !toolsOn { return .fail(.notAllowed, DispatchText.of(lang).dispatchOff) }
    if !leader {
      return .fail(
        .notAllowed, "Only the project's leader session can adopt sessions. Use wavi run to start one of your own.")
    }
    if isSelf { return .fail(.notAllowed, "That is your own session.") }
    if kind == .shell {
      return .fail(.notAllowed, "That is a plain terminal, not an agent session; it cannot take a task.")
    }
    if dispatchedBy {
      return .fail(
        .notAllowed,
        "That session already reports to a dispatcher (wavi ls --all shows which); it cannot be adopted.")
    }
    if archived || exited { return .fail(.notAllowed, "That session is archived or its agent has exited.") }
    if subtreeDepth + 1 > DispatchLimits.depth {
      return .fail(
        .notAllowed,
        "That session's own sessions dispatch further, so adopting it would make the tree deeper than \(DispatchLimits.depth) levels."
      )
    }
    if openTasks.count >= DispatchLimits.openChildren {
      return .fail(
        .limit,
        "You already have \(openTasks.count) open sessions (the limit is \(DispatchLimits.openChildren)). Use wavi send on one of them, or ask the user to close or archive some."
      )
    }
    let after = treeSize + 1 + subtreeSize
    if after > DispatchLimits.tree {
      let with = subtreeSize > 0 ? " with its \(subtreeSize) sessions" : ""
      return .fail(
        .limit, "Adopting it\(with) would make your tree \(after) sessions (the limit is \(DispatchLimits.tree)).")
    }
    if openTasks.contains(where: { sameTask($0, task) }) {
      return .fail(.duplicate, "That task is already dispatched. Use wavi send to that session instead.")
    }
    return nil
  }

  // MARK: Planning a child

  /// The 界面 a child opens with (PRD F21 v1.163): `requested` when the agent gave one, else its dispatcher's own; GUI
  /// only for an agent that can run as one here, with `note` saying so when the dispatcher asked for GUI itself.
  public static func childUi(
    agent: CliAgent, requested: SessionUi?, parentUi: SessionUi, installed: (String) -> Bool
  ) -> (ui: SessionUi, note: String?) {
    let wanted = requested ?? parentUi
    let gui = GuiAgents.guiAvailability(agent, installed: installed, lang: .en)
    let label = agent.spec.label
    if wanted == .cli, let tui = agent.spec.tui, gui == .available, !installed(tui.binary) {
      let note =
        requested == .cli
        ? "\(label) opens as a GUI session: its terminal UI \(tui.binary) is not installed (\(tui.install))." : nil
      return (.gui, note)
    }
    if wanted == .cli { return (.cli, nil) }
    if gui == .available { return (.gui, nil) }
    if requested != .gui { return (.cli, nil) }
    let why: String
    if case .needsAdapter(let binary, let install) = gui {
      why = "its chat mode needs \(binary), which is not installed (\(install))"
    } else {
      why = "it has no chat mode"
    }
    return (.cli, "\(label) opens in a terminal: \(why).")
  }

  /// The new worktree for one item. `head`: `<prefix>/<title-slug>` off the dispatcher's branch (a generated name when
  /// the title has no ASCII words), unique against `branches`. `snapshot`: a detached worktree of the dispatcher's
  /// working tree (`from`), in a folder named after the title.
  public static func planChild(
    item: PendingStart.Item, root: String, base: String, from: String, prefix: String, branches: [String],
    worktreesDir: String, takenFolders: [String], prepare: Bool,
    random: () -> Double = { Double.random(in: 0..<1) }
  ) -> PendingStart.Plan {
    var slug = Array(NewSession.slugify(item.title).utf16.prefix(40))
    while slug.last == 0x2D { slug.removeLast() }
    let slugText = JSText.string(slug)
    if item.base == WaviBase.snapshot.rawValue {
      let name =
        slug.count >= 3 ? slugText : NewSession.generateBranchName(prefix: "", taken: [], random: random)
      let folder = NewSession.folderNameFor("snapshot-\(name)", taken: Set(takenFolders))
      return PendingStart.Plan(
        item: item, branch: "", path: "\(worktreesDir)/\(folder)",
        request: WorktreeCreateRequest(
          root: root, branch: "", base: base, folder: folder, prepare: prepare, snapshotOf: from))
    }
    let taken = Set(branches)
    var branch =
      slug.count >= 3
      ? (prefix.isEmpty ? slugText : "\(prefix)/\(slugText)")
      : NewSession.generateBranchName(prefix: prefix, taken: taken, random: random)
    var n = 2
    while taken.contains(branch) {
      branch = "\(withoutNumberSuffix(branch))-\(n)"
      n += 1
    }
    let folder = NewSession.folderNameFor(branch, taken: Set(takenFolders))
    return PendingStart.Plan(
      item: item, branch: branch, path: "\(worktreesDir)/\(folder)",
      request: WorktreeCreateRequest(root: root, branch: branch, base: base, folder: folder, prepare: prepare))
  }

  /// `text.replace(/-\d+$/, '')`.
  private static func withoutNumberSuffix(_ text: String) -> String {
    var units = Array(text.utf16)
    var end = units.count
    while end > 0, JSCheck.isDigit(units[end - 1]) { end -= 1 }
    guard end < units.count, end > 0, units[end - 1] == 0x2D else { return text }
    units.removeSubrange((end - 1)...)
    return JSText.string(units)
  }

  /// The first message a child gets (in place of the bare task): who sent it, where it works, and how it reports.
  public static func childBrief(
    task: String, parentTitle: String, parentAgent: CliAgent, depth: Int, branch: String, base: String,
    snapshot: Bool, leader: Bool = false, card: (seq: Int, title: String)? = nil, lang: Lang
  ) -> String {
    let m = DispatchText.of(lang)
    let from = m.briefFrom(parentAgent.spec.label, parentTitle.isEmpty ? m.untitled : parentTitle)
    let place = snapshot ? m.briefSnapshot : m.briefWorktree(branch, base)
    return
      ([m.briefIntro(from, place), task] + (card.map { [m.briefCard($0.seq, $0.title)] } ?? []) + [
        briefRules(depth: depth, leader: leader, m)
      ]).joined(separator: "\n\n")
  }

  private static func briefRules(depth: Int, leader: Bool, _ m: DispatchText) -> String {
    let onward = depth >= DispatchLimits.depth ? m.briefNoDeeper : m.briefCanDispatch
    return ([m.briefOnly, m.briefReport] + (leader ? [m.briefLeaderQuestions] : []) + [onward]).joined(separator: m.sep)
  }

  /// The message an adopted session gets once the user let the leader take it over (PRD F21 v1.198 · 接管).
  public static func adoptBrief(task: String, leaderTitle: String, leaderAgent: CliAgent, depth: Int, lang: Lang)
    -> String
  {
    let m = DispatchText.of(lang)
    return [
      m.adoptBriefHead(leaderTitle.isEmpty ? m.untitled : leaderTitle, leaderAgent.spec.label), task,
      briefRules(depth: depth, leader: true, m),
    ].joined(separator: "\n\n")
  }

  // MARK: Reports

  /// `+12 −3 · 2 个文件`, or `还没有改动` (`diffSummaryText`).
  public static func diffSummaryText(added: Int, removed: Int, files: Int, lang: Lang) -> String {
    let m = DispatchText.of(lang)
    return files == 0 ? m.noChanges : "+\(added) −\(removed) · \(m.diffFiles(files))"
  }

  /// A child's turn ended, failed or its agent went away; nil for anything that does not wake the dispatcher.
  public static func childEvent(prev: ChildView, next: ChildView) -> ChildReport.Event? {
    if next.exited && !prev.exited { return .exited }
    if next.exited { return nil }
    if next.status == .error && prev.status != .error { return .error }
    let wasWorking = prev.status == .running || prev.status == .needsYou
    let finished = next.finishedAt != nil && next.finishedAt != prev.finishedAt
    if wasWorking && finished && (next.status == .doneUnread || next.status == .idle) { return .done }
    return nil
  }

  /// `text.slice(0, max - 1) + '…'` when it is longer than `max` UTF-16 units.
  private static func cut(_ units: [UInt16], _ max: Int) -> [UInt16] {
    guard units.count > max else { return units }
    return Array(units.prefix(Swift.max(0, max - 1))) + Array("…".utf16)
  }

  /// One message to the dispatcher for a batch of child reports, within the shared budget.
  public static func reportText(_ reports: [ChildReport], running: [String] = [], lang: Lang) -> String {
    let m = DispatchText.of(lang)
    func quote(_ title: String) -> String { "\(m.open)\(title)\(m.close)" }
    var lines = ["\(m.reportHeader) \(m.reportIntro(reports.count))"]
    var budget = DispatchLimits.reportBudget
    for r in reports {
      let event = r.event == .done && turnEndEstimated(r.agent) ? m.eventEstimated : m.event[r.event] ?? ""
      let facts: [String?] = [
        quote(r.title), r.agent.spec.label, r.model, event, r.branch.isEmpty ? m.snapshot : m.branch(r.branch),
        r.changes, r.checks, r.conflicts, "id \(r.childId)",
      ]
      lines += ["", "— " + facts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")]
      let message = Array(JSText.trim(ArraySlice((r.message ?? "").utf16)))
      if message.isEmpty {
        if r.event != .exited { lines.append("  \(m.noReply)") }
        continue
      }
      let room = min(DispatchLimits.excerpt, budget)
      if room < 200 {
        lines.append("  \(m.tooLong(r.childId))")
        continue
      }
      let excerpt = cut(message, room)
      budget -= excerpt.count
      lines += JSText.string(excerpt).jsSplit("\n").map { "  \($0)" }
      if excerpt.count < message.count { lines.append("  \(m.cutShort(r.childId))") }
    }
    if !running.isEmpty { lines += ["", m.stillRunning(running.map(quote).joined(separator: m.listSep))] }
    lines += ["", m.reportFooter]
    return lines.joined(separator: "\n")
  }

  /// What the dispatcher hears once the user answered a waiting `wavi run` (or it timed out).
  public static func noticeText(
    _ outcome: ConfirmOutcome, children: [StartedChild], notAdopted: [NotAdopted] = [],
    notStarted: [NotAdopted] = [], lang: Lang
  ) -> String {
    let m = DispatchText.of(lang)
    let adopted = outcome == .started ? m.noticeAdopted : m.noticeAdopt
    let rows = children.map { c in
      let place = !c.branch.isEmpty ? m.branch(c.branch) : c.adopted ? m.mainCheckout : m.snapshot
      return "- id \(c.id) · \(c.agent.rawValue) · \(m.open)\(c.title)\(m.close) · \(place)\(c.adopted ? adopted : "")"
    }
    if outcome == .started {
      let missed = notAdopted.map { m.notAdoptedRow($0.id, $0.title, $0.reason) }
      // A start Wavi could not make (its project gone, the workspace refused it): said, never left out.
      let unstarted = notStarted.map { m.notStartedRow($0.id, $0.title, $0.reason) }
      if children.isEmpty && !unstarted.isEmpty {
        var lines = ["\(m.noticeHeader) \(m.noticeNoneStarted)"] + unstarted
        if !missed.isEmpty { lines += [m.notAdoptedHead] + missed + [m.notAdoptedRetry] }
        return lines.joined(separator: "\n")
      }
      if children.isEmpty && !missed.isEmpty {
        return (["\(m.noticeHeader) \(m.noticeNoneAdopted)"] + missed + [m.notAdoptedRetry]).joined(separator: "\n")
      }
      var lines: [String] = ["\(m.noticeHeader) \(m.noticeStarted)"]
      lines += rows
      if !missed.isEmpty { lines += [m.notAdoptedHead] + missed + [m.notAdoptedRetry] }
      if !unstarted.isEmpty { lines += [m.notStartedHead] + unstarted }
      lines.append(m.noticeStartedFooter)
      return lines.joined(separator: "\n")
    }
    let why = outcome == .declined ? m.noticeDeclined : m.noticeTimeout
    return (["\(m.noticeHeader) \(m.noticeStopped(why))"] + rows + [m.noticeStoppedFooter]).joined(separator: "\n")
  }

  // MARK: The queue

  private static func key(_ r: ChildReport) -> String {
    "\(r.childId):\(OrderedJSON.number(r.turn ?? 0).stringify()):\(r.event.rawValue)"
  }

  public static func enqueueReport(_ queue: ReportQueue, _ report: ChildReport, now: Double) -> ReportQueue {
    let key = key(report)
    guard !queue.seen.contains(key) else { return queue }
    var next = queue
    next.pending = queue.pending.filter { $0.childId != report.childId } + [report]
    next.lastAt = now
    next.seen = Array((queue.seen + [key]).suffix(200))
    return next
  }

  /// The dispatcher read this child's result itself (`wavi read`): its pending report is not sent.
  public static func ackReport(_ queue: ReportQueue, childId: String) -> ReportQueue {
    guard queue.pending.contains(where: { $0.childId == childId }) else { return queue }
    var next = queue
    next.pending = queue.pending.filter { $0.childId != childId }
    next.lastAt = next.pending.isEmpty ? nil : queue.lastAt
    return next
  }

  private static let hourMs = 60.0 * 60_000

  public static func takeDue(_ queue: ReportQueue, now: Double) -> ReportTake {
    guard !queue.pending.isEmpty, let lastAt = queue.lastAt else { return .none(queue) }
    let waited = now - lastAt
    if waited < Double(DispatchLimits.debounceMs) {
      return .wait(queue, ms: Double(DispatchLimits.debounceMs) - waited)
    }
    let sent = queue.sent.filter { now - $0 < hourMs }
    var next = queue
    next.sent = sent
    if sent.count >= DispatchLimits.wakesPerHour { return .held(next) }
    next.pending = []
    next.lastAt = nil
    next.sent = sent + [now]
    return .send(next, batch: queue.pending)
  }

  /// How many times reports woke this dispatcher in the last hour.
  public static func wakesThisHour(_ queue: ReportQueue, now: Double) -> Int {
    queue.sent.filter { now - $0 < hourMs }.count
  }

  // MARK: Small texts

  /// What a leader's `wavi tell` shows on its session: its first non-blank line, at most 200 characters.
  public static func tellLabel(_ text: String) -> String {
    let line = text.jsSplit("\n").map { JSText.trim($0) }.first { !$0.isEmpty } ?? ""
    let scalars = Array(line.unicodeScalars)
    guard scalars.count > 200 else { return line }
    var out = String.UnicodeScalarView()
    out.append(contentsOf: scalars.prefix(199))
    return String(out) + "…"
  }

  /// A page of a long message for `wavi read`.
  public static func messagePage(_ message: String, offset: Int = 0) -> (text: String, nextOffset: Int?) {
    let units = Array(message.utf16)
    let start = max(0, min(offset, units.count))
    let end = min(units.count, start + DispatchLimits.readPage)
    return (JSText.string(units[start..<end]), end < units.count ? end : nil)
  }

  /// The confirm strip's head line, the dispatcher's sidebar line and its notification: `想开 N 个会话`, with a
  /// leader's adopt requests `想开 N 个会话 · 接管 M 个`, only those `想接管 M 个会话`.
  /// The GUI graph's header while it waits for 开始 (src/renderer/gui/Dispatch.tsx `wants`, Figma 148F): what it wants
  /// to open and what it wants to take over, each in full, joined by ` · ` (the bar and the sidebar use `confirmHead`).
  /// In English the second part goes on in lower case, as the TS writes it.
  public static func graphHead(starts: Int, adopts: Int, lang: Lang) -> String {
    let m = DispatchText.of(lang)
    var adopt = m.wantsToAdopt(adopts)
    if starts > 0, lang == .en { adopt = adopt.prefix(1).lowercased() + adopt.dropFirst() }
    return [starts > 0 ? m.wantsToOpen(starts) : nil, adopts > 0 ? adopt : nil]
      .compactMap { $0 }.joined(separator: " · ")
  }

  public static func confirmHead(starts: Int, adopts: Int, lang: Lang) -> String {
    let m = DispatchText.of(lang)
    if adopts == 0 { return m.wantsToOpen(starts) }
    return starts == 0 ? m.wantsToAdopt(adopts) : m.wantsToOpenAndAdopt(starts, adopts)
  }

  /// How recently a key in the dispatcher's terminal keeps Wavi from typing there.
  public static let typingQuietMs = 3_000.0

  /// Whether Wavi may type a message into a `send`-channel session now.
  public static func maySendNow(status: SessionStatus, lastKeyAt: Double?, draft: Bool, now: Double) -> Bool {
    if status == .needsYou || draft { return false }
    return lastKeyAt.map { now - $0 >= typingQuietMs } ?? true
  }
}
