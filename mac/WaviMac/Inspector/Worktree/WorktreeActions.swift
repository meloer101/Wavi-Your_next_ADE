// The Worktree view's commands (src/renderer/panels/worktree/actions.ts): switching to a worktree's session, the row's
// 更多 menu, ⇧ / ⌘ picks, 删除 worktree…, 全部清理 and the picked rows' 删除. Every removal is confirmed and refused
// whenever work could be lost (WorktreeDeleteRules; GitWorktreeService checks again). `--force` is offered in a second
// confirmation only for git's submodule refusal. A removed worktree's sessions close through the window's own close
// (SessionTabs: their processes end, the workspace forgets them) and its records go once the folder is gone.
import AppKit
import WaviCore
import WaviKit

/// What the view's actions reach beyond git: the window and the app's services. Set by the view.
@MainActor
struct WorktreeHost {
  let store: WorkspaceStore
  let tabs: SessionTabs
  let terminals: Terminals
  let status: StatusStore
  let services: WorktreeServices
  /// Shows a session in the window.
  let select: @MainActor (String) -> Void
  /// The session the window shows now.
  let shown: @MainActor () -> String
}

/// A confirmation the view shows as a dialog (main's `ui.confirm`: message, detail, one destructive button).
struct WorktreeConfirm: Identifiable {
  let id = UUID()
  let message: String
  let detail: String
  let confirmLabel: String
}

extension WorktreePanelModel {
  // MARK: - confirmations

  /// Shows `confirm` and waits for the answer (the view's dialog, or a check, calls `answer`).
  func ask(_ message: String, detail: String, confirmLabel: String) async -> Bool {
    answerPending(false)
    return await withCheckedContinuation { continuation in
      confirmation = WorktreeConfirm(message: message, detail: detail, confirmLabel: confirmLabel)
      pendingAnswer = continuation
    }
  }

  func answerPending(_ yes: Bool) {
    let continuation = pendingAnswer
    pendingAnswer = nil
    confirmation = nil
    continuation?.resume(returning: yes)
  }

  // MARK: - rows

  /// Click on a row: show it expanded and switch to its session (`target`: the worktree's tab shown last), unless the
  /// shown session already is in it; clicking the expanded row collapses it. Drops any pick and starts a range there
  /// (`selectRow`).
  func select(_ row: WorktreeRow, expanded: Bool, target: String?) {
    selection = []
    anchor = row.key
    notice = nil
    if expanded {
      picked = WorktreeRows.collapsed
      return
    }
    picked = row.key
    guard let host, let target else { return }
    let shownWorktree = host.store.session(host.shown())?.worktreeId
    if let shownWorktree, row.worktreeIds.contains(shownWorktree) { return }
    host.select(target)
  }

  /// ⇧ / ⌘ click: picks the row for a later 删除; never switches sessions or expands anything (`pickRow`).
  func pick(_ row: WorktreeRow, range: Bool) {
    guard !row.info.isMain else { return }
    let all = drawn.all
    selection = WorktreeDeleteRules.pickRows(
      ordered: all.map(\.key), picked: selection, anchor: anchor, id: row.key, range: range,
      never: all.filter(\.info.isMain).map(\.key))
    anchor = row.key
    notice = nil
  }

  /// The picked rows that are still drawn, in drawn order.
  var pickedRows: [WorktreeRow] {
    let set = Set(selection)
    return drawn.all.filter { set.contains($0.key) }
  }

  /// 在此新建会话 › an agent (or 终端): a session in this worktree, shown at once (`startSessionIn`).
  func startSession(_ row: WorktreeRow, kind: AgentKind) {
    guard let host,
      let project = host.store.file.worktrees.first(where: { row.worktreeIds.contains($0.id) })?.projectId
        ?? host.store.project(of: host.shown())?.id
    else { return }
    let plan: CreatePlan = row.info.isMain ? .current : .existing(path: row.openPath, branch: row.info.branch ?? "")
    let request = NewSessionRequest(
      project: project, plan: plan, agent: kind, ui: kind == .shell ? nil : .cli, task: nil)
    if let id = host.store.create(request) { host.select(id) }
  }

  func copyPath(_ row: WorktreeRow) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(row.openPath, forType: .string)
  }

  // MARK: - removing

  /// The row's sessions as the workspace has them now (a dialog was open meanwhile).
  private func fresh(_ row: WorktreeRow) -> WorktreeRow {
    guard let host else { return row }
    let ids = Set(row.worktreeIds)
    let sessions = host.store.file.sessions.filter { ids.contains($0.worktreeId) }.map { session in
      WorktreeSession(
        id: session.id, title: session.title, kind: session.kind, status: host.status.live(session.id).glyph,
        lastActivityAt: session.lastActivityAt)
    }
    return WorktreeRow(
      key: row.key, info: row.info, name: row.name, sessions: sessions.sorted(by: WorktreeRows.byUrgency),
      worktreeIds: row.worktreeIds, openPath: row.openPath, place: row.place, meta: row.meta)
  }

  /// Closes the worktree's sessions and its 终端 view shells, then removes it; its records go only once it is gone
  /// (`removeWorktreeWithSessions`).
  func removeWithSessions(_ row: WorktreeRow, force: Bool = false, discard: WorktreeDiscard? = nil) async
    -> WorktreeRemoveResult
  {
    if let host {
      let ids = Set(row.worktreeIds)
      let sessions = host.store.file.sessions.filter { ids.contains($0.worktreeId) }.map(\.id)
      if !sessions.isEmpty {
        let shown = host.shown()
        if let next = host.tabs.close(sessions, selected: shown), next != shown { host.select(next) }
      }
      for id in row.worktreeIds {
        for tab in host.terminals.panel.tabs(id).ids { host.terminals.panel.close(tab) }
      }
    }
    let (root, path) = (root, row.info.path)
    let result = await Task.detached { () -> WorktreeRemoveResult in
      do {
        return try await GitWorktreeService(runner: WorktreeGit.runner).removeWorktree(
          root, path: path, force: force, discard: discard)
      } catch {
        return .refused(.git, message: String(localized: "出错了"))
      }
    }.value
    if case .removed = result { host?.store.forgetWorktrees(row.worktreeIds) }
    return result
  }

  /// 更多 › 删除 worktree…: guard → confirm → guard again → remove → (submodules) second confirm → `--force`. When the
  /// only thing in the way is uncommitted work, the confirmation offers 丢弃并删除 (`deleteWorktreeInteractive`).
  func delete(_ row: WorktreeRow) async {
    let discarding = WorktreeDeleteRules.discardable(row)
    if let blocker = WorktreeDeleteRules.blocker(row.info, sessions: row.sessions), !discarding {
      notice = String(localized: "不能删除 \(row.name)：\(blocker)")
      return
    }
    let confirmed =
      discarding
      ? await ask(
        String(localized: "丢弃未提交的改动并删除「\(row.name)」？"), detail: WorktreeDeleteRules.discardDetail(row),
        confirmLabel: String(localized: "丢弃并删除"))
      : await ask(
        String(localized: "删除 worktree「\(row.name)」？"),
        detail: WorktreeDeleteRules.withinBudget(WorktreeDeleteRules.deleteDetail(row)),
        confirmLabel: String(localized: "删除"))
    guard confirmed else { return }
    let current = fresh(row)
    let stillDiscarding = discarding && WorktreeDeleteRules.discardable(current)
    if !stillDiscarding, let late = WorktreeDeleteRules.blocker(current.info, sessions: current.sessions) {
      notice = String(localized: "不能删除 \(row.name)：\(late)")
      return
    }
    busy = true
    notice = nil
    let discard =
      stillDiscarding ? WorktreeDiscard(count: row.info.dirtyCount ?? 0, files: row.info.dirtyFiles) : nil
    var result = await removeWithSessions(current, discard: discard)
    if case .refused(.submodules, _) = result {
      let force = await ask(
        String(localized: "「\(row.name)」含有子模块，git 不肯直接删除"),
        detail: String(localized: "已确认没有未提交的改动。强制删除会连同子模块的文件夹一起删掉。\(WorktreeDeleteRules.ignoredFiles)"),
        confirmLabel: String(localized: "强制删除"))
      if force { result = await removeWithSessions(current, force: true, discard: discard) }
    }
    switch result {
    case .removed: notice = String(localized: "已删除 \(row.name)")
    case .refused(let reason, let message):
      notice = String(
        localized: "没有删除 \(row.name)：\(WorktreeDeleteRules.failureText(reason, message: message))")
    }
    busy = false
    refresh()
  }

  /// 可清理 › 全部清理 (`delete` false) or the picked rows' 删除: one confirmation listing what goes and what stays,
  /// then remove them one by one; rows with a session never go. Answers whether it was confirmed (`cleanUpInteractive`).
  @discardableResult
  func cleanUp(_ rows: [WorktreeRow], delete: Bool = false) async -> Bool {
    let plan = WorktreeDeleteRules.cleanupPlan(rows)
    let separator = String(localized: "；")
    let skipped = plan.skip.map { String(localized: "\($0.row.name)（\($0.reason)）") }
    if plan.remove.isEmpty {
      if skipped.isEmpty {
        notice = delete ? String(localized: "没有可以删除的 worktree") : String(localized: "没有可以清理的 worktree")
      } else {
        let list = WorktreeDeleteRules.listWithin(
          skipped, separator: separator, budget: WorktreeDeleteRules.nothingMax, more: WorktreeDeleteRules.more)
        notice = delete ? String(localized: "没有可以删除的：\(list)") : String(localized: "没有可以清理的：\(list)")
      }
      return false
    }
    let skippedShort = WorktreeDeleteRules.listWithin(
      skipped, separator: separator, budget: WorktreeDeleteRules.skippedMax, more: WorktreeDeleteRules.more)
    let lines = plan.remove.map { "· \($0.name)  \(WorktreeRows.tildePath($0.openPath))" }
    let listed = WorktreeDeleteRules.listWithin(
      lines, separator: "\n", budget: WorktreeDeleteRules.detailMax - Self.cleanDetail("", skippedShort).count,
      more: WorktreeDeleteRules.more)
    let count = plan.remove.count
    let confirmed = await ask(
      delete ? String(localized: "删除 \(count) 个 worktree？") : String(localized: "清理 \(count) 个 worktree？"),
      detail: WorktreeDeleteRules.withinBudget(Self.cleanDetail(listed, skippedShort)),
      confirmLabel: delete ? String(localized: "删除") : String(localized: "清理"))
    guard confirmed else { return false }
    busy = true
    notice = nil
    var failed: [String] = []
    var removed = 0
    for (index, row) in plan.remove.enumerated() {
      // Removing a folder with node_modules takes seconds: say how far it is.
      notice =
        delete
        ? String(localized: "正在删除 \(index + 1) / \(count)…") : String(localized: "正在清理 \(index + 1) / \(count)…")
      let current = fresh(row)
      if !current.sessions.isEmpty {
        failed.append(String(localized: "\(row.name)（\(String(localized: "有会话"))）"))
        continue
      }
      switch await removeWithSessions(current) {
      case .removed: removed += 1
      case .refused(let reason, let message):
        failed.append(
          String(localized: "\(row.name)（\(WorktreeDeleteRules.failureText(reason, message: message))）"))
      }
    }
    let failures = failed.joined(separator: separator)
    if failed.isEmpty {
      notice =
        delete ? String(localized: "已删除 \(removed) 个 worktree") : String(localized: "已清理 \(removed) 个 worktree")
    } else {
      notice =
        delete
        ? String(localized: "已删除 \(removed) 个；没删掉：\(failures)")
        : String(localized: "已清理 \(removed) 个；没删掉：\(failures)")
    }
    busy = false
    refresh()
    return true
  }

  private static func cleanDetail(_ listed: String, _ skipped: String) -> String {
    let base = String(localized: "\(listed)\n\n文件夹会被删除，分支保留。\(WorktreeDeleteRules.ignoredFiles)")
    return skipped.isEmpty ? base : base + "\n" + String(localized: "跳过：\(skipped)")
  }

  /// ⌫ or the picked rows' menu: the same rule as 清理, one confirmation; only the rows this run was about leave the
  /// pick (`deletePickedInteractive`).
  func deletePicked() async {
    if busy {
      notice = String(localized: "上一次删除还没结束")
      return
    }
    let rows = pickedRows
    guard await cleanUp(rows, delete: true) else { return }
    let done = Set(rows.map(\.key))
    selection.removeAll { done.contains($0) }
  }
}
