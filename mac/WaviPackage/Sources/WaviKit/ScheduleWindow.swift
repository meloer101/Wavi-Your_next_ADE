// What the window decides when a 定时任务 comes due or a claimed issue's turn ends (PRD F24, F26): the port of
// src/renderer/schedules/model.ts (quotaBlock, previousRunActive, canReceive, sendStep, unchanged, freeBranch) and of
// src/renderer/issue-watch/model.ts's `reconcileStep`, with the window runners' reasons (schedules/runner.ts,
// issue-watch/runner.ts `M`). Pure, so the rules are tested without a window. Strings are in Localizable.xcstrings
// with the Chinese text as keys.
import Foundation

public enum ScheduleWindow {
  /// A 发给已有会话 run: send now, wait for the turn to end, or give up with a reason.
  public enum SendStep: Hashable, Sendable {
    case send
    case wait
    case skip(String)
    case fail(String)
  }

  /// What the session a task writes to looks like now (`Session` fields sendStep reads).
  public struct Target: Hashable, Sendable {
    public var kind: AgentKind
    public var gui: Bool
    public var status: SessionStatus?
    public var exited: Bool

    public init(kind: AgentKind, gui: Bool, status: SessionStatus?, exited: Bool) {
      self.kind = kind
      self.gui = gui
      self.status = status
      self.exited = exited
    }
  }

  /// A turn that ended: the agent is waiting for the next prompt.
  public static func turnEnded(_ status: SessionStatus?) -> Bool { status == .doneUnread || status == .idle }

  /// The account-wide limit is used up and has not reset: `Codex 额度用完，11:20 恢复`.
  public static func quotaBlock(label: String, usage: VendorUsage?, now: Double, zone: TimeZone, lang: Lang)
    -> String?
  {
    guard
      let full = usage?.windows.first(where: {
        $0.scope == nil && $0.percent >= 100 && ($0.resetsAt.map { $0 > now } ?? true)
      })
    else { return nil }
    guard let at = full.resetsAt else { return localized("\(label) 额度用完", lang) }
    return localized("\(label) 额度用完，\(ScheduleLabels.clock(at, zone: zone)) 恢复", lang)
  }

  /// The task's last session is still working or waiting on the user: this run would pile onto it.
  public static func previousRunActive(_ statuses: [SessionStatus?]) -> Bool {
    statuses.contains { $0 == .running || $0 == .needsYou }
  }

  /// A GUI session always; a terminal one only when its agent reports when a turn ends (hooks or OSC 7501).
  public static func canReceive(kind: AgentKind, gui: Bool) -> Bool {
    guard let agent = kind.agent else { return false }
    return gui || agent.spec.status != .title
  }

  /// What to do with the session a 发给已有会话 task writes to, right now; nil `target` or `closed`: gone or archived.
  public static func sendStep(_ target: Target?, closed: Bool, lang: Lang) -> SendStep {
    guard let target, !closed else { return .fail(localized("会话已关闭或归档", lang)) }
    if !canReceive(kind: target.kind, gui: target.gui) { return .fail(localized("看不出空闲", lang)) }
    if target.exited || target.status == .exited { return .fail(localized("agent 已经退出", lang)) }
    if target.status == .needsYou { return .skip(localized("会话在等你处理", lang)) }
    if target.status == .running { return .wait }
    return .send
  }

  /// A run's worktree after its turn: nothing uncommitted and nothing committed on top of its base.
  public static func unchanged(dirtyCount: Int?, ahead: Int?) -> Bool { dirtyCount == 0 && ahead == 0 }

  /// A dispatched session that is done for now: it exited, failed, or ended a turn and waits (a session that has not
  /// finished its first turn yet, or is in a turn or waiting on the user, is not).
  public static func childFinished(_ child: ChildView) -> Bool {
    child.exited || child.status == .exited || child.status == .error
      || (child.finishedAt != nil && turnEnded(child.status))
  }

  /// 自动归档 waits for a run's session `parent` while work it dispatched is out (PRD v1.371 ④): a child not finished,
  /// a `wavi run` / `wavi adopt` still waiting for 开始, or a child's report not yet delivered (queued or held). Archived,
  /// the session would never hear the report it waits for; it is looked at again when its next turn ends.
  public static func awaitsChildren(_ children: [ChildView], parent: String, dispatch: SavedDispatch?) -> Bool {
    if children.contains(where: { !childFinished($0) }) { return true }
    guard let dispatch else { return false }
    if dispatch.confirms.contains(where: { $0.parentId == parent }) { return true }
    if dispatch.queues[parent]?.pending.isEmpty == false { return true }
    return dispatch.held[parent]?.contains {
      if case .report = $0 { true } else { false }
    } == true
  }

  /// A branch name not taken yet: `name`, then `name-2`, `name-3`, …
  public static func freeBranch(_ name: String, taken: Set<String>) -> String {
    if !taken.contains(name) { return name }
    var n = 2
    while taken.contains("\(name)-\(n)") { n += 1 }
    return "\(name)-\(n)"
  }

  /// The runners' reasons for a run or a claimed issue that did not open.
  public enum Reason: Hashable, Sendable {
    case badAction, projectGone, previousActive, notRepo, noWorktree, noSession, notSentInTime, waitTurn
    case turnNeverEnded, runningAgain, noBase
    case notInstalled(String)
    case branchElsewhere(String)
    case noBranch(String)
    case opened(String)
  }

  public static func text(_ reason: Reason, lang: Lang) -> String {
    switch reason {
    case .badAction: localized("任务内容不对", lang)
    case .projectGone: localized("项目不在了", lang)
    case .previousActive: localized("上次开的会话还没完", lang)
    case .notRepo: localized("项目不是 git 仓库", lang)
    case .noWorktree: localized("没能建 worktree", lang)
    case .noSession: localized("没能新建会话", lang)
    case .notSentInTime: localized("下一次到点时还没发出", lang)
    case .waitTurn: localized("等这一轮结束再发", lang)
    case .turnNeverEnded: localized("这一轮一直没结束", lang)
    case .runningAgain: localized("会话又开始跑了", lang)
    case .noBase: localized("找不到项目的基线分支", lang)
    case .notInstalled(let agent): localized("没有安装 \(agent)", lang)
    case .branchElsewhere(let branch): localized("分支 \(branch) 在另一个 worktree 里打开着", lang)
    case .noBranch(let branch): localized("找不到分支 \(branch)", lang)
    case .opened(let title): localized("开了「\(title)」", lang)
    }
  }
}

/// What the window does with a claimed issue's record now (issue-watch/model.ts `ReconcileStep`).
public enum IssueReconcileStep: Hashable, Sendable {
  case ignore
  /// Its session is gone or archived: the record ends.
  case drop
  case wait
  /// The turn ended: nothing changed, no acceptance command, or the acceptance.
  case run
  /// 修复中 without the fix prompt recorded after the acceptance: the prompt was lost, send it once more.
  case resendFix
}

extension IssueWatch {
  /// `reconcileStep`: `status` / `finishedAt` are the record's session's, nil `hasSession` when it is gone.
  public static func reconcileStep(
    _ record: IssueRecord, hasSession: Bool, status: SessionStatus?, finishedAt: Double?, archived: Bool
  ) -> IssueReconcileStep {
    // 验收中: main runs the command; nothing here until it answers.
    guard record.state == .working || record.state == .fixing else { return .ignore }
    if archived || !hasSession { return .drop }
    if !ScheduleWindow.turnEnded(status) { return .wait }
    let finished = finishedAt ?? 0
    if record.state == .working { return finished > record.claimedAt ? .run : .wait }
    // 修复中: the acceptance that asked for the fix is the line, and so is the fix prompt once it went in.
    let asked = record.acceptance?.at ?? record.claimedAt
    let fixSent = record.fixSentAt ?? 0
    let since = fixSent > 0 ? max(asked, fixSent) : asked
    if finished > since { return .run }
    if fixSent < asked { return .resendFix }
    return .wait
  }
}
