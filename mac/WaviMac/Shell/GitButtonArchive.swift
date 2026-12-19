// 归档 and its restore (PRD F15; the Electron app's src/renderer/archive/actions.ts and ArchiveSheet.tsx, Figma 16D):
// archive asks first with what it will do, then stops the worktree's sessions and its 终端 view shells, runs the
// repository's `archive` script after the usual approval, keeps the worktree's state on a private ref (WaviCore's
// ArchiveService) and folds it out of every list. ⌘K 历史 brings it back: the folder only if it is gone, then the
// records, its agents resumed on first view. 16D's sheet is an alert here (the system's confirmation).
import AppKit
import WaviCore
import WaviKit

extension GitButtons {
  /// How an archive ended (actions.ts `ArchiveOutcome`).
  enum ArchiveOutcome: Equatable {
    case archived
    case blocked(String)
    case snapshot(String)
    /// The archive script exited non-zero: the caller may archive anyway.
    case script(message: String, output: String)
  }

  /// 归档 from the button or its menu: asks with the checklist, archives, and asks again to archive anyway when the
  /// archive script fails. What stopped it is the result line.
  func archive(_ place: GitPlace) async {
    if let blocker = archiveBlocker(place) {
      show(place.path, ok: false, text: String(ui: "归档"), detail: blocker)
      return
    }
    let script = await archiveScript(place.path)
    var lines = [String(ui: "停止这里的会话")]
    if let script {
      let oneLine = script.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      lines.append(String(ui: "运行 archive：\(oneLine)"))
    }
    lines.append(String(ui: "工作区（含未提交的改动）记在本地，侧栏里先收起来"))
    lines.append(String(ui: "之后可以在跳转（⌘K）的历史里恢复"))
    let branch = place.branch.isEmpty ? (place.path as NSString).lastPathComponent : place.branch
    guard
      await GitAlerts.confirm(
        message: String(ui: "归档 \(branch)"), detail: lines.joined(separator: "\n"),
        confirm: String(ui: "归档"), destructive: false)
    else { return }
    var outcome = await archiveWorktree(place)
    if case .script(let message, let output) = outcome {
      guard
        await GitAlerts.confirm(
          message: String(ui: "\(message)，还没归档"), detail: output, confirm: String(ui: "仍然归档"),
          destructive: false)
      else { return }
      outcome = await archiveWorktree(place, ignoreScriptFailure: true)
    }
    switch outcome {
    case .archived: break
    case .blocked(let message), .snapshot(let message), .script(let message, _):
      show(place.path, ok: false, text: String(ui: "归档"), detail: message)
    }
  }

  /// Why the worktree cannot be archived now (a session running or waiting, the main checkout); nil when it can.
  func archiveBlocker(_ place: GitPlace) -> String? {
    Archive.archiveBlocker(place.sessions.map { status(of: $0) }, isMain: place.isMain, lang: lang)
  }

  /// The repository's `archive` script, when it has one.
  private func archiveScript(_ path: String) async -> String? {
    guard let scripts = store.repoScripts else { return nil }
    let base = await SettingsFile.shared.store.settings().portBase
    return (try? await scripts.info(path, portBase: base))?.scripts[.archive]
  }

  /// actions.ts `archiveWorktree`. `unattended`: nobody may be at the Mac (合并后自动归档), so an archive script still
  /// waiting for its approval stops it before anything is stopped.
  func archiveWorktree(_ place: GitPlace, ignoreScriptFailure: Bool = false, unattended: Bool = false) async
    -> ArchiveOutcome
  {
    if let blocker = archiveBlocker(place) { return .blocked(blocker) }
    let scripts = store.repoScripts
    let info = try? await scripts?.info(place.path, portBase: await SettingsFile.shared.store.settings().portBase)
    if unattended, info?.scripts.archive != nil, info?.approved == false {
      return .blocked(String(ui: "这个仓库的 archive 脚本要先在 Mac 上批准一次"))
    }
    // Stopped: the sessions (a GUI session's agent too; restoring reopens its conversation by id) and the 终端 view's
    // shells, before the archive script runs in their folder.
    for id in place.sessions {
      if guis.isGui(id) { guis.close(id) } else { terminals.close(id) }
    }
    for worktree in place.worktreeIds {
      for tab in terminals.panel.tabs(worktree).ids { terminals.panel.close(tab) }
    }
    if let scripts, info?.scripts.archive != nil {
      let approval = try? await scripts.approve(place.path, .archive) { prompt in
        await GitAlerts.confirm(
          message: prompt.message, detail: prompt.detail, confirm: prompt.confirmLabel, destructive: false)
      }
      if approval == .approved {
        let run = await scripts.run(place.path, .archive, portBase: await SettingsFile.shared.store.settings().portBase)
        let result = try? await run.value
        if result?.code != 0, !ignoreScriptFailure {
          let message =
            result?.code.map { String(ui: "archive 脚本没通过（退出码 \(String($0))）") }
            ?? String(ui: "archive 脚本没能运行")
          return .script(message: message, output: result?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
      }
    }
    let now = Date().timeIntervalSince1970 * 1000
    let id = Archive.newArchiveId(now: Int(now), random: Double.random(in: 0..<1))
    let captured = await services.archive.captureArchive(
      root: .string(place.root), worktree: .string(place.path), id: .string(id))
    switch captured {
    case .captured(let commit):
      let shown = store.archiveWorktrees(place.worktreeIds, archive: id, at: now, commit: commit)
      select(shown)
      return .archived
    case .failed(let message):
      return .snapshot(String(ui: "没能记下工作区：\(message)"))
    }
  }

  /// ⌘K 历史: brings the archived worktree `worktreeId` back and shows its first session; a failure is said in an
  /// alert (run.ts `restoreFromHistory`).
  func restore(_ worktreeId: String) async {
    switch await restoreArchived(worktreeId) {
    case .success(let first): if let first { select(first) }
    case .failure(let failure): await restoreFailed(failure.message)
    }
  }

  struct RestoreFailure: Error { let message: String }

  /// Brings the archived worktree `worktreeId` back: its first session, or why it could not (⌘K 历史 and the phone's
  /// 恢复, which says the failure itself and passes `activate: false`). One restore of a worktree at a time: a second
  /// one (a double tap, a retry after the phone gave up waiting, ⌘K at the same moment) would find the half-made folder.
  func restoreArchived(_ worktreeId: String, activate: Bool = true) async -> Result<String?, RestoreFailure> {
    guard restoring.insert(worktreeId).inserted else {
      return .failure(RestoreFailure(message: String(ui: "正在恢复这个归档")))
    }
    defer { restoring.remove(worktreeId) }
    guard let worktree = store.file.worktrees.first(where: { $0.id == worktreeId }), let archived = worktree.archived,
      let project = store.file.projects.first(where: { $0.id == worktree.projectId })
    else { return .failure(RestoreFailure(message: String(ui: "这个归档已经不在了"))) }
    let request = JSONValue.object([
      "root": .string(project.rootPath), "worktree": .string(worktree.path), "branch": .string(worktree.branch),
      "id": .string(archived.id),
    ])
    switch await services.archive.restoreArchive(request) {
    case .restored:
      let ids = store.file.worktrees.filter {
        $0.projectId == worktree.projectId && $0.path == worktree.path && $0.archived != nil
      }.map(\.id)
      return .success(store.unarchiveWorktrees(ids, activate: activate))
    case .failed(let message):
      return .failure(RestoreFailure(message: message))
    }
  }

  private func restoreFailed(_ detail: String) async {
    _ = await GitAlerts.confirm(
      message: String(ui: "没能恢复这个归档"), detail: detail, confirm: String(ui: "好"), destructive: false,
      cancel: nil)
  }
}
