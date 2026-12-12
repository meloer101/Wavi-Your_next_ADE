// The cases of src/renderer/tasks/session-cards.test.ts (`wantsCard`, `planSubCard`) and selection.test.ts
// (`topmost`, `cardsOfSessions`).
import Testing

@testable import WaviKit

@Suite struct SessionCardsTests {
  static func card(
    _ id: String, seq: Double = 1, parent: String? = nil, session: String? = nil, project: String = "p1"
  ) -> TaskCard {
    TaskCard(
      id: id, seq: seq, projectId: project, parentId: parent, title: "Card", sessionId: session, createdAt: seq,
      updatedAt: seq)
  }

  @Test func wantsAnAgentSession() {
    #expect(SessionCards.wantsCard(kind: .agent(.claude), runScript: false, id: "a", leaderSessions: [], ownCard: []))
    #expect(SessionCards.wantsCard(kind: .agent(.codex), runScript: false, id: "a", leaderSessions: [], ownCard: []))
  }

  @Test func leavesOutShellsRunsLeadersAndOwnCards() {
    #expect(!SessionCards.wantsCard(kind: .shell, runScript: false, id: "a", leaderSessions: [], ownCard: []))
    #expect(!SessionCards.wantsCard(kind: .shell, runScript: true, id: "a", leaderSessions: [], ownCard: []))
    #expect(
      !SessionCards.wantsCard(kind: .agent(.claude), runScript: false, id: "a", leaderSessions: ["a"], ownCard: []))
    #expect(
      !SessionCards.wantsCard(kind: .agent(.claude), runScript: false, id: "a", leaderSessions: [], ownCard: ["a"]))
  }

  @Test func subCardGoesUnderTheCallersCard() {
    let draft = SessionCards.planSubCard(
      [Self.card("root", session: "me")], caller: "me", title: "Child", task: "Do the thing")
    #expect(
      draft
        == TaskDraft(
          projectId: "p1", title: "Child", parentId: "root", body: "Do the thing", createdBy: "me",
          followsSession: true))
  }

  @Test func subCardOnlyWithDepthRoom() {
    let tree = [
      Self.card("r"), Self.card("c", parent: "r", session: "mid"), Self.card("g", parent: "c", session: "deep"),
    ]
    #expect(SessionCards.planSubCard(tree, caller: "mid", title: "Child", task: "x")?.parentId == "c")
    #expect(SessionCards.planSubCard(tree, caller: "deep", title: "Child", task: "x") == nil)
  }

  @Test func noSubCardWithoutACardAndCutToLimits() {
    #expect(SessionCards.planSubCard([Self.card("root")], caller: "me", title: "Child", task: "x") == nil)
    let long = SessionCards.planSubCard(
      [Self.card("root", session: "me")], caller: "me", title: String(repeating: "t", count: 300),
      task: String(repeating: "b", count: 9_000))
    #expect(long?.title.count == TaskLimits.title)
    #expect(long?.body?.count == TaskLimits.body)
  }

  @Test func rootDraftFollowsItsSession() {
    #expect(
      SessionCards.rootDraft(projectId: "p1", title: "Claude Code", sessionId: "s1")
        == TaskDraft(projectId: "p1", title: "Claude Code", createdBy: "user", sessionId: "s1", followsSession: true))
    #expect(SessionCards.cardTitle("  修 登录  ") == "修 登录")
  }

  // root a → b → c, and a second root d
  static let tasks = [
    card("a", seq: 1), card("b", seq: 2, parent: "a"), card("c", seq: 3, parent: "b"), card("d", seq: 4),
  ]

  @Test func topmostOfABranch() {
    #expect(SessionCards.topmost(Self.tasks, ["c", "a", "d"]) == ["a", "d"])
    #expect(SessionCards.topmost(Self.tasks, ["b", "c"]) == ["b"])
    #expect(SessionCards.topmost(Self.tasks, ["gone"]) == [])
  }

  @Test func cardsOfClosedSessions() {
    var bound = Self.tasks
    bound[0].sessionId = "s1"
    bound[1].sessionId = "s2"
    bound[3].sessionId = "s4"
    #expect(SessionCards.cardsOfSessions(bound, ["s2"]) == ["b"])
    #expect(SessionCards.cardsOfSessions(bound, ["s2", "s1"]) == ["a"])
    #expect(SessionCards.cardsOfSessions(bound, ["s4", "other"]) == ["d"])
    #expect(SessionCards.cardsOfSessions(bound, ["other"]) == [])
  }
}
