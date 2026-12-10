// 合并后自动归档 (PRD F15; the Electron app's src/renderer/pull-requests/auto-archive.ts and auto-archive-model.ts): a
// worktree whose PR this window saw open and then merged or closed on GitHub (path ③), or whose base it pushed (path ②),
// is archived once its git button stands at 归档, while no session there runs or waits on you. Unattended: an archive
// script still waiting for approval stops it, a failing one does not. Only with 设置 · 自动化's 合并后自动归档 on.
import Foundation
import WaviKit

@MainActor
final class AutoArchiver {
  /// auto-archive-model.ts `AUTO_ARCHIVE.recheckMs`.
  static let recheckSeconds = 30.0
  /// How often the PR statuses and base pushes are looked at (the Electron app follows its stores' changes).
  static let tickSeconds = 2.0

  enum Cause: Equatable {
    case pr
    case base(sha: String, at: Double)
  }

  enum Call: Equatable {
    case read, wait, drop
  }

  private let buttons: GitButtons
  /// 合并后自动归档; nil while unknown.
  private let isOn: () -> Bool?
  private(set) var armed: [String: Cause] = [:]
  private var openSeen: [String: Int] = [:]
  private var lastRead: [String: Date] = [:]
  private var reading: Set<String> = []
  private var pushesSeen: [String: Double] = [:]

  init(buttons: GitButtons, isOn: @escaping () -> Bool? = AutoArchiver.settingOn) {
    self.buttons = buttons
    self.isOn = isOn
  }

  /// `archive.afterMerge` as stored, the default until the settings pane sets it.
  nonisolated static func settingOn() -> Bool? {
    UserDefaults.standard.object(forKey: "archive.afterMerge") as? Bool ?? AppSettings.defaults.archiveAfterMerge
  }

  /// auto-archive-model.ts `autoArchiveCall`.
  static func call(on: Bool?, present: Bool, isMain: Bool, running: Bool, sessions: [AgentStatus]) -> Call {
    if on == false || !present || isMain { return .drop }
    if on == nil || running || Archive.archiveBlocker(sessions, isMain: false, lang: WorktreeGit.lang) != nil {
      return .wait
    }
    return .read
  }

  /// Looks at the PR statuses and base pushes until the task ends.
  func follow() async {
    while !Task.isCancelled {
      tick()
      try? await Task.sleep(for: .seconds(Self.tickSeconds))
    }
  }

  func tick() {
    for path in Set(buttons.store.file.worktrees.filter { $0.archived == nil && !$0.isMain }.map(\.path)) {
      if let pr = buttons.services.prStatus(path)?.pr { see(path, number: pr.number, state: pr.state) }
      if let push = buttons.basePushes[path], pushesSeen[path] != push.at {
        pushesSeen[path] = push.at
        armed[path] = .base(sha: push.sha, at: push.at)
        lastRead[path] = nil
      }
    }
    for path in armed.keys { Task { await evaluate(path) } }
  }

  /// auto-archive-model.ts `pr`: an open PR is remembered; that PR merged or closed arms the worktree.
  func see(_ path: String, number: Int, state: PrState) {
    if state == .open || state == .draft {
      openSeen[path] = number
      if armed[path] == .pr { armed[path] = nil }
      return
    }
    if openSeen[path] == number {
      openSeen[path] = nil
      armed[path] = .pr
      lastRead[path] = nil
    }
  }

  /// auto-archive-model.ts `evaluate`.
  func evaluate(_ path: String) async {
    guard let cause = armed[path], !reading.contains(path) else { return }
    guard let place = place(path) else {
      armed[path] = nil
      return
    }
    switch view(place) {
    case .drop:
      armed[path] = nil
      return
    case .wait:
      return
    case .read:
      break
    }
    if let last = lastRead[path], Date().timeIntervalSince(last) < Self.recheckSeconds { return }
    reading.insert(path)
    lastRead[path] = Date()
    await buttons.reload(place, force: true)
    reading.remove(path)
    guard armed[path] == cause, let state = buttons.state(place), state.primary.id == .archive,
      state.primary.blocker == nil, view(place) == .read
    else { return }
    armed[path] = nil
    lastRead[path] = nil
    let message: String? =
      switch await buttons.archiveWorktree(place, ignoreScriptFailure: true, unattended: true) {
      case .archived: nil
      case .blocked(let message), .snapshot(let message): message
      case .script(let message, _): message
      }
    if let message {
      buttons.show(path, ok: false, text: String(localized: "没有自动归档：\(message)"))
    }
  }

  private func view(_ place: GitPlace) -> Call {
    Self.call(
      on: isOn(), present: true, isMain: place.isMain, running: buttons.running[place.path] != nil,
      sessions: place.sessions.map { buttons.status(of: $0) })
  }

  /// The worktree at `path` as its first session's button sees it; nil when it is gone, archived or has no session.
  private func place(_ path: String) -> GitPlace? {
    let file = buttons.store.file
    let ids = Set(file.worktrees.filter { $0.path == path && $0.archived == nil }.map(\.id))
    return file.sessions.first { ids.contains($0.worktreeId) }.flatMap { buttons.place($0.id) }
  }
}
