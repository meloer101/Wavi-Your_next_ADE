// An empty GUI session's agent and project before anything is said (PRD F23, Figma 65 / 147K): the port of
// src/renderer/state/workspace-model.ts `retargetSession` and src/renderer/gui/model.ts `projectChoices`. Replayed by
// Tests/WaviKitTests/GuiRetargetTests.swift (the cases of workspace-model.test.ts; the TS writes no vectors for them).
import Foundation

public enum GuiRetarget {
  /// A project the welcome line offers, by its main worktree.
  public struct ProjectChoice: Hashable, Sendable {
    public var projectId: String
    public var name: String
    public var worktreeId: String

    public init(projectId: String, name: String, worktreeId: String) {
      self.projectId = projectId
      self.name = name
      self.worktreeId = worktreeId
    }
  }

  /// model.ts `chatIsEmpty`: nothing said, streaming, running or queued — the agent and project can still change.
  public static func isEmpty(_ state: GuiState) -> Bool {
    state.items.isEmpty && state.live == nil && !state.busy && state.queued.isEmpty
  }

  /// The projects in the sidebar's order, each by its main worktree (one without a live main worktree is left out).
  public static func projectChoices(_ file: WorkspaceFile) -> [ProjectChoice] {
    file.projects.compactMap { project in
      file.worktrees.first { $0.projectId == project.id && $0.isMain && $0.archived == nil }.map {
        ProjectChoice(projectId: project.id, name: project.name, worktreeId: $0.id)
      }
    }
  }

  /// The GUI session `id` with another agent and / or worktree; nil when nothing changes or the change is refused (not a
  /// GUI session, a plain terminal, a worktree that is not in the workspace or is archived). A title that is still
  /// the old agent's name follows the new agent; the conversation id is dropped so the new agent starts fresh; another
  /// agent drops the session's 权限 / 计划 (it starts with its own last ones). The worktree's shown tab follows the
  /// session.
  public static func retarget(
    _ file: WorkspaceFile, session id: String, agent: CliAgent?, worktreeId: String?
  ) -> WorkspaceFile? {
    guard let at = file.sessions.firstIndex(where: { $0.id == id }), file.sessions[at].gui,
      let old = file.sessions[at].kind.agent
    else { return nil }
    if let worktreeId, !file.worktrees.contains(where: { $0.id == worktreeId && $0.archived == nil }) { return nil }
    let session = file.sessions[at]
    let kind = agent ?? old
    let place = worktreeId ?? session.worktreeId
    guard kind != old || place != session.worktreeId else { return nil }
    var next = session
    next.kind = .agent(kind)
    next.worktreeId = place
    next.agentSessionId = nil
    if kind != old {
      next.guiPermission = nil
      next.guiPlan = false
    }
    if session.title == old.spec.label { next.title = kind.spec.label }
    var out = file
    out.sessions[at] = next
    if place != session.worktreeId {
      if out.worktreeTabs[session.worktreeId] == id { out.worktreeTabs[session.worktreeId] = nil }
      out.worktreeTabs[place] = id
    }
    return out
  }
}
