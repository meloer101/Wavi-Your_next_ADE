// 推送, 创建 PR, 打开 PR and 合并 PR for the selected worktree (PRD F16; the Electron app's
// src/renderer/git-actions/run.ts `push`, `createPr`, `mergePr`, `open-pr`). Whether a step can run, and why not, is
// the git button's chain (WaviKit GitButton, from the ship preflight, the change list and the PR poll, as
// git-actions/facts.ts `readGit` builds it); the steps run through the app's PullRequestService. One click, one
// operation; its result is the view's one-line notice. GitHub is reached only through `gh`.
import AppKit
import WaviCore
import WaviKit

extension WorktreePanelModel {
  /// The steps the selected row offers, in the order the git button's menu lists them.
  static let gitSteps: [GitStepId] = [.push, .pr, .openPr, .mergePr]

  /// The git button's state for `row` once its change list and preflight are read (nil until then).
  func gitState(_ row: WorktreeRow, agentTitle: String?) -> GitButtonState? {
    guard let services = host?.services, let read = gitChanges, read.path == row.info.path else { return nil }
    let status = row.recordPath.flatMap { services.prStatus($0) }
    let list = GitChangeList(
      branch: read.changes.branch, base: read.changes.base, ahead: read.changes.ahead,
      uncommitted: read.changes.uncommitted, untrackedOmitted: read.changes.untrackedOmitted,
      head: read.changes.head, baseRef: read.changes.baseRef)
    let radar = row.recordPath.flatMap { services.radarMark(root: root, worktree: $0) }
    let facts = GitButton.inputFrom(
      preflight: preflight?.path == row.info.path ? preflight?.value : nil, remembered: nil, prStatus: status,
      changes: list, isMain: row.info.isMain, projectRoot: root, gh: services.ghState, agent: agentTitle,
      sessions: row.sessions.compactMap { host?.status.state($0.id)?.status },
      radarConflicts: radar.map { $0.selfWorktree.baseConflicts.map(\.path) })
    return GitButton.state(facts, lang: WorktreeGit.lang)
  }

  /// The preflight of the selected worktree, read again when what it depends on changed (`preflightKey`).
  func loadPreflight(_ path: String, changes: GitChanges, force: Bool = false) {
    let services = host?.services
    let status = services.flatMap { s in drawn.all.first { $0.info.path == path }?.recordPath.flatMap(s.prStatus) }
    let live = PullRequests.livePr(status)
    let key = [
      "\(services?.ghState.rawValue ?? "")", changes.base ?? "", "\(changes.ahead)", "\(changes.behind)",
      "\(changes.uncommitted.count)", "\(live?.number ?? 0)", live?.state.rawValue ?? "", status?.local?.head ?? "",
      live?.details?.headOid ?? "", changes.head ?? "",
    ].joined(separator: ":")
    guard let ship = services?.ship, force || preflight?.path != path || preflightKey != key else { return }
    preflightKey = key
    let raw = JSONValue.object(["root": .string(root), "worktree": .string(path)])
    Task {
      let read = await Task.detached { await ship.shipPreflight(raw) }.value
      guard changesPath == path else { return }
      preflight = (path, read)
    }
  }

  /// Runs `id` for `row` (`runGitStep`): 打开 PR opens the PR's page; the others run one git or gh operation, then
  /// the worktree is read again.
  func runGitStep(_ id: GitStepId, row: WorktreeRow, agentTitle: String?) async {
    guard let host, !stepRunning, let state = gitState(row, agentTitle: agentTitle) else { return }
    let services = host.services
    let status = row.recordPath.flatMap { services.prStatus($0) }
    if id == .openPr {
      if let url = status?.pr?.url, let link = URL(string: url) { NSWorkspace.shared.open(link) }
      return
    }
    guard let step = GitButton.stepOf(state, id) else { return }
    if let blocker = step.blocker {
      notice = blocker.isEmpty ? step.label : String(localized: "\(step.label)：\(blocker)")
      return
    }
    stepRunning = true
    notice = nil
    let prs = services.prs
    let target: [String: JSONValue] = ["root": .string(root), "worktree": .string(row.info.path)]
    switch id {
    case .push:
      let result = await Task.detached { await prs.pushBranch(.object(target)) }.value
      notice = Self.pushText(result, step: step)
    case .pr:
      var request = target
      request["title"] = .string(agentTitle ?? "")
      // The click said it: a branch never pushed is pushed first, without a second question.
      request["pushApproved"] = .bool(true)
      let raw = JSONValue.object(request)
      let result = await Task.detached { await prs.createPullRequest(raw) }.value
      switch result {
      case .created(_, let number, let existed, _, _, _):
        notice =
          existed
          ? String(localized: "分支已有 PR #\(String(number ?? 0))") : String(localized: "已创建 PR #\(String(number ?? 0))")
      case .failed(let message, let failure):
        notice = String(localized: "\(step.label)失败：\(failure?.message ?? message)")
      }
    case .mergePr:
      guard let pr = status?.pr, let details = pr.details else {
        notice = String(localized: "\(step.label)失败：\(GitText(WorktreeGit.lang).checking)")
        break
      }
      var request = target
      request["method"] = .string(details.repo.defaultMethod.rawValue)
      request["when"] = .string("now")
      request["deleteRemoteBranch"] = .bool(false)
      let raw = JSONValue.object(request)
      let result = await Task.detached { await prs.mergePullRequest(raw) }.value
      switch result {
      case .done(let outcome, let message, _):
        notice = outcome == .merged ? String(localized: "已合并 PR #\(String(pr.number))") : message
      case .refused(_, let message, let failure, _):
        notice = String(localized: "\(step.label)失败：\(failure?.message ?? message)")
      }
    default:
      break
    }
    stepRunning = false
    // The worktree's state may have moved without a file changing: read it all again.
    if let recordPath = row.recordPath { Task { await prs.refreshWorktree(recordPath) } }
    reloadGit()
    refresh()
  }

  /// 推送's line: where the commits went (the service's words), or why not (run.ts `push`).
  private static func pushText(_ result: PrWriteResult, step: GitStep) -> String {
    switch result {
    case .done(_, let message, _):
      return message
    case .refused(_, let message, let failure, let behind):
      if let behind {
        return String(localized: "推送被拒") + " · " + String(localized: "远程有 \(behind) 个本地没有的提交")
      }
      return String(localized: "\(step.label)失败：\(failure?.message ?? message)")
    }
  }
}
