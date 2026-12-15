// GuiRetarget against workspace-model.test.ts's `retargetSession (Figma 65)` cases and model.ts `projectChoices`.
import Foundation
import Testing

@testable import WaviKit

private func workspace(sessions: String) throws -> WorkspaceFile {
  let text = """
    {"version":2,"projects":[{"id":"p1","name":"acme","rootPath":"/code/acme"},\
    {"id":"p2","name":"web","rootPath":"/code/web"},{"id":"p3","name":"gone","rootPath":"/code/gone"}],\
    "worktrees":[{"id":"w1","projectId":"p1","branch":"main","path":"/code/acme","isMain":true},\
    {"id":"w1b","projectId":"p1","branch":"fix","path":"/code/acme-fix","isMain":false},\
    {"id":"w2","projectId":"p2","branch":"main","path":"/code/web","isMain":true},\
    {"id":"w3","projectId":"p3","branch":"old","path":"/code/gone-old","isMain":false,\
    "archived":{"id":"a1","at":1,"commit":"0123456789abcdef0123456789abcdef01234567"}}],\
    "sessions":[\(sessions)],"activeSessionId":"s1","sidebarCollapsed":false,"drafts":{},\
    "worktreeTabs":{"w1":"s1"}}
    """
  return try #require(WorkspaceFile.sanitize(OrderedJSON.parse(text), now: 1))
}

private let gui = """
  {"id":"s1","worktreeId":"w1","kind":"claude","ui":"gui","title":"Claude Code","startedAt":1,"lastActivityAt":1,\
  "agentSessionId":"from-hook","guiPermission":"auto","guiPlan":true}
  """

@Test func anEmptyGuiSessionGetsAnotherAgentAndFolderWithTheNewAgentsTitle() throws {
  let file = try workspace(sessions: gui)
  let next = try #require(GuiRetarget.retarget(file, session: "s1", agent: .codex, worktreeId: "w2"))
  let session = next.sessions[0]
  #expect(session.kind == .agent(.codex) && session.worktreeId == "w2" && session.title == "Codex")
  // The new agent must not resume the old one's conversation; Codex starts with its own last 权限 / 计划.
  #expect(session.agentSessionId == nil && session.guiPermission == nil && session.guiPlan == false)
  // The tab moves with it.
  #expect(next.worktreeTabs["w1"] == nil && next.worktreeTabs["w2"] == "s1")
  // Another folder alone keeps the session's 权限 / 计划.
  let moved = try #require(GuiRetarget.retarget(file, session: "s1", agent: nil, worktreeId: "w2")).sessions[0]
  #expect(moved.kind == .agent(.claude) && moved.guiPermission == .auto && moved.guiPlan)
  #expect(moved.title == "Claude Code")
  #expect(moved.agentSessionId == nil)
}

@Test func keepsAUserTitleAndRefusesTerminalsShellsAndUnknownFolders() throws {
  let named = try workspace(sessions: gui.replacingOccurrences(of: #""title":"Claude Code""#, with: #""title":"修登录""#))
  let grok = try #require(GuiRetarget.retarget(named, session: "s1", agent: .grok, worktreeId: nil)).sessions[0]
  #expect(grok.kind == .agent(.grok) && grok.title == "修登录")
  let file = try workspace(sessions: gui)
  #expect(GuiRetarget.retarget(file, session: "s1", agent: nil, worktreeId: "nope") == nil)
  #expect(GuiRetarget.retarget(file, session: "s1", agent: nil, worktreeId: "w3") == nil)
  #expect(GuiRetarget.retarget(file, session: "s1", agent: .claude, worktreeId: "w1") == nil)
  #expect(GuiRetarget.retarget(file, session: "missing", agent: .codex, worktreeId: nil) == nil)
  let cli = try workspace(
    sessions: #"{"id":"s1","worktreeId":"w1","kind":"claude","title":"Claude Code","startedAt":1,"lastActivityAt":1}"#)
  #expect(GuiRetarget.retarget(cli, session: "s1", agent: .codex, worktreeId: nil) == nil)
}

@Test func projectChoicesAreEachProjectsLiveMainWorktreeInOrder() throws {
  let file = try workspace(sessions: gui)
  #expect(
    GuiRetarget.projectChoices(file) == [
      .init(projectId: "p1", name: "acme", worktreeId: "w1"), .init(projectId: "p2", name: "web", worktreeId: "w2"),
    ])
}

@Test func onlyAChatWithNothingInItCanSwitch() {
  var state = GuiState()
  #expect(GuiRetarget.isEmpty(state))
  state.busy = true
  #expect(!GuiRetarget.isEmpty(state))
}
