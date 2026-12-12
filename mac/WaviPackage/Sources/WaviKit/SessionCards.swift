// The cards the board makes on its own (PRD F9 v1.278 侧栏的会话, v1.255): a root card bound to an agent session made
// outside the board (⌘N, the sidebar), a card under the caller's for `wavi run` without `--task`, and the cards that
// leave with a closed session. Port of the pure parts of src/renderer/tasks/session-cards.ts (`wantsCard`,
// `planSubCard`, `rootDraft`, `cardTitle`) and selection.ts (`topmost`, `cardsOfSessions`); SessionCardsTests replays
// their tests.
public enum SessionCards {
  /// A session's title or task as a card holds it (`cardTitle`): trimmed, at most 120 characters.
  public static func cardTitle(_ title: String) -> String {
    title.jsTrimmed.jsSlice(0, TaskLimits.title).jsTrimmed
  }

  /// Whether a session just added to the workspace gets a root card: an agent session (no shell, no run script)
  /// that leads no card and gets none of its own (a card's leader, a `wavi run` child).
  public static func wantsCard(
    kind: AgentKind, runScript: Bool, id: String, leaderSessions: [String], ownCard: Set<String>
  ) -> Bool {
    if kind == .shell || runScript { return false }
    if leaderSessions.contains(id) { return false }
    return !ownCard.contains(id)
  }

  /// The root card made for a session (`rootDraft`).
  public static func rootDraft(projectId: String, title: String, sessionId: String) -> TaskDraft {
    TaskDraft(projectId: projectId, title: title, createdBy: "user", sessionId: sessionId, followsSession: true)
  }

  /// The card under the caller's for a `wavi run` without `--task`; nil when the caller has no card, or its card is
  /// too deep to have one below it (`planSubCard`).
  public static func planSubCard(_ tasks: [TaskCard], caller: String, title: String, task: String) -> TaskDraft? {
    guard let parent = TaskCommands.boundCard(tasks, session: caller),
      !TaskCards.tooDeep(TaskCards.depth(tasks, of: parent.id), plus: 1)
    else { return nil }
    return TaskDraft(
      projectId: parent.projectId, title: cardTitle(title), parentId: parent.id,
      body: task.jsSlice(0, TaskLimits.body), createdBy: caller, followsSession: true)
  }

  /// The ones of `ids` not below another of them, in `ids`' order (`topmost`).
  public static func topmost(_ tasks: [TaskCard], _ ids: [String]) -> [String] {
    let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    let chosen = Set(ids)
    return ids.filter { id in
      guard byId[id] != nil else { return false }
      var seen: Set<String> = [id]
      var at = byId[id]?.parentId
      while let parent = at, !seen.contains(parent) {
        if chosen.contains(parent) { return false }
        seen.insert(parent)
        at = byId[parent]?.parentId
      }
      return true
    }
  }

  /// The cards bound to sessions that left the workspace, the topmost ones (`cardsOfSessions`): each goes with the
  /// cards below it.
  public static func cardsOfSessions(_ tasks: [TaskCard], _ sessionIds: Set<String>) -> [String] {
    topmost(tasks, tasks.filter { $0.sessionId.map(sessionIds.contains) ?? false }.map(\.id))
  }
}
