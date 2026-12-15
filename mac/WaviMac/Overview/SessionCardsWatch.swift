// The cards the 任务 board makes and removes on its own (PRD F9 v1.278 / v1.255; Electron reference src/renderer/tasks
// /session-cards.ts `startSessionCards` and actions.ts `startSessionCardCleanup`): an agent session added outside the
// board (⌘N, the sidebar, a tab's +) gets a root card bound to it, whose title follows the session's while the user has
// not changed it; a `wavi run` child without `--task` gets a card under its caller's (`addSubCard`); a session that
// leaves the workspace (closed, its worktree or project removed) takes its cards off the board with the cards below
// them, ⌘Z bringing them back. Sessions restored at launch get no card. Every change goes through one queue, so a
// session closed right after it was added has its card bound before the cleanup looks for it. The board's rules are
// WaviKit's (SessionCards).
import Foundation
import WaviKit

@MainActor
final class SessionCardsWatch {
  private static var shared: SessionCardsWatch?
  /// Sessions that are bound to a card of their own (a card's leader) or get theirs from `wavi run`: no root card.
  private static var ownCard: Set<String> = []

  private let store: WorkspaceStore
  private let board: TaskBoardModel
  /// The sessions as last seen, with their titles; nil until the workspace is read (what it restores is not new).
  private var known: [String: String]?
  private var queue: Task<Void, Never>?

  private init(store: WorkspaceStore, board: TaskBoardModel) {
    self.store = store
    self.board = board
  }

  /// Starts following the workspace (WaviMacApp, once; not for the preview).
  static func start(_ store: WorkspaceStore, board: TaskBoardModel = .shared) {
    guard shared == nil, !store.isPreview else { return }
    let watch = SessionCardsWatch(store: store, board: board)
    shared = watch
    watch.observe()
  }

  /// Called before a session that gets a card of its own is added to the workspace.
  static func expectOwnCard(_ id: String) { ownCard.insert(id) }

  /// The session was not added after all.
  static func forgetOwnCard(_ id: String) { ownCard.remove(id) }

  /// `wavi run` without `--task` started `child`: its card goes under the caller's, when the caller has one with room
  /// below it (handler.ts `addSubCard`). `failed` runs when the board would not take that card, so the caller hears of
  /// it.
  static func addSubCard(
    caller: String, child: String, title: String, task: String, failed: @escaping @MainActor () -> Void = {}
  ) {
    guard let watch = shared else { return }
    watch.inTurn { [board = watch.board] in
      await board.open(userData: AppProfile.dir)
      guard var draft = SessionCards.planSubCard(await board.list(), caller: caller, title: title, task: task) else {
        return
      }
      draft.sessionId = child
      if await board.add(draft) == nil {
        print("[tasks] no card for session \(child) under \(caller)'s")
        failed()
      }
    }
  }

  /// Runs card changes one after another (`inTurn`).
  private func inTurn(_ work: @escaping @MainActor () async -> Void) {
    let previous = queue
    queue = Task { @MainActor in
      await previous?.value
      await work()
    }
  }

  /// The workspace's load and what the window draws of it (`file` is not observed itself).
  private func observe() {
    withObservationTracking {
      _ = store.loaded
      _ = store.shell
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    changed()
  }

  private func changed() {
    guard store.loaded else { return }
    let sessions = store.file.sessions
    let now = Dictionary(sessions.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    guard let before = known else {
      known = now
      return
    }
    known = now
    let leaders = store.file.leaderSessions.entries.map(\.value)
    for session in sessions where before[session.id] == nil {
      guard
        SessionCards.wantsCard(
          kind: session.kind, runScript: session.runScript, id: session.id, leaderSessions: leaders,
          ownCard: Self.ownCard),
        let projectId = store.project(of: session.id)?.id
      else { continue }
      let draft = SessionCards.rootDraft(
        projectId: projectId, title: SessionCards.cardTitle(session.title), sessionId: session.id)
      inTurn { [board] in
        await board.open(userData: AppProfile.dir)
        if await board.add(draft) == nil { print("[tasks] no card for session \(session.id)") }
      }
    }
    for session in sessions {
      guard let was = before[session.id], was != session.title else { continue }
      let id = session.id
      let title = session.title
      inTurn { [board] in await Self.retitle(board, session: id, from: was, to: title) }
    }
    let gone = Set(before.keys).subtracting(now.keys)
    guard !gone.isEmpty else { return }
    for id in gone { Self.ownCard.remove(id) }
    inTurn { [board] in
      await board.open(userData: AppProfile.dir)
      let ids = SessionCards.cardsOfSessions(await board.list(), gone)
      if !ids.isEmpty { await board.remove(ids) }
    }
  }

  /// Only cards made for their session: a title the user typed on one no longer equals the session's, and stays.
  private static func retitle(_ board: TaskBoardModel, session: String, from: String, to: String) async {
    guard let card = TaskCommands.boundCard(await board.list(), session: session), card.followsSession else { return }
    let title = SessionCards.cardTitle(to)
    guard !title.isEmpty, title != card.title, card.title == SessionCards.cardTitle(from) else { return }
    await board.update(card.id, TaskPatch(title: title))
  }
}
