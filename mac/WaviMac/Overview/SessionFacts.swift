// What a session's hooks say besides its status (PRD F9 进度 卡片, F11 / F12, F21, F24): the turn's checks (WaviKit
// TurnChecks, src/renderer/turn-checks/TurnChecksTag.tsx), a Claude agent team (WaviKit AgentTeam,
// src/renderer/overview/CardMembers.tsx), the todo list (todo-progress.ts), the subagents the agent started, Claude's own
// session timers (`/loop`) and the subagents whose asks are pending (controller.ts `askingAgentsOf`): the port of the
// renderer's session-meta/store.ts. StatusStore hands every agent event here; the state machine passes these through
// without a status change. A plain terminal's hand-started agent that ends takes what it reported with it.
import Observation
import SwiftUI
import WaviKit

@MainActor
@Observable
final class SessionFacts {
  private(set) var checks: [String: TurnCheckView] = [:]
  private(set) var teams: [String: TeamState] = [:]
  private(set) var todos: [String: [TodoItem]] = [:]
  private(set) var subagents: [String: [SubagentInfo]] = [:]
  /// Claude's workflow runs, by session (Figma 74D: they hang under it in the sidebar and count as members).
  private(set) var workflows: [String: [WorkflowRun]] = [:]
  private(set) var crons: [String: [SessionCron]] = [:]
  /// Subagents whose asks are pending, by session; absent when none.
  private(set) var asking: [String: [String]] = [:]
  /// The model the agent reports it runs (`agentSettings`), as the CLI names it: the team strip's lead lane.
  private(set) var models: [String: String] = [:]

  func take(_ id: String, _ event: AgentEvent) {
    switch event {
    case .checks(let turn):
      let view = turn.view
      if checks[id] != view { checks[id] = view }
    case .team(let team):
      if teams[id] != team { teams[id] = team }
    case .todos(let items):
      let next = items.isEmpty ? nil : items
      if todos[id] != next { todos[id] = next }
    case .subagents(let items):
      let next = items.isEmpty ? nil : items
      if subagents[id] != next { subagents[id] = next }
    case .workflows(let runs):
      let next = runs.isEmpty ? nil : runs
      if workflows[id] != next { workflows[id] = next }
    case .crons(let items):
      let next = items.isEmpty ? nil : items
      if crons[id] != next { crons[id] = next }
    case .agentSettings(let model, _, _):
      guard let model else { break }
      let label = model.hasPrefix("claude-") ? Subagents.claudeModelLabel(model) ?? model : model
      if models[id] != label { models[id] = label }
    case .agentExit:
      forget(id)
    default: break
    }
  }

  /// The subagents a session's asks came from (`''`, the main thread, is not one).
  func setAsking(_ id: String, _ agents: [String]) {
    var ids: [String] = []
    for agent in agents where !agent.isEmpty && !ids.contains(agent) { ids.append(agent) }
    let next = ids.isEmpty ? nil : ids
    if asking[id] != next { asking[id] = next }
  }

  func forget(_ id: String) {
    if checks[id] != nil { checks[id] = nil }
    if teams[id] != nil { teams[id] = nil }
    if todos[id] != nil { todos[id] = nil }
    if subagents[id] != nil { subagents[id] = nil }
    if workflows[id] != nil { workflows[id] = nil }
    if crons[id] != nil { crons[id] = nil }
    if asking[id] != nil { asking[id] = nil }
    if models[id] != nil { models[id] = nil }
  }

  /// The preview's facts: 登录接口测试 ran its tests and lint this turn (138G draws the line on a 已完成 card).
  func fillPreview() {
    guard checks.isEmpty else { return }
    let now = Date().timeIntervalSince1970 * 1000
    let checks = TurnChecks(
      since: now - 600_000, edited: true,
      runs: [
        CheckRun(kind: .test, command: "pnpm vitest run", outcome: .pass, basis: .exit, full: true, at: now - 300_000),
        CheckRun(kind: .lint, command: "pnpm lint", outcome: .fail, basis: .exit, full: true, at: now - 200_000),
      ], known: [.test, .lint, .typecheck])
    self.checks["login-tests"] = checks.view
  }
}

/// `测试 ✓ · lint ✗ · 类型 未跑` (TurnChecksTag): marks are shapes as well as colours; the description is the tooltip and
/// the accessible name.
struct TurnChecksLine: View {
  let view: TurnCheckView
  static var lang: Lang { AppLang.lang }

  var body: some View {
    HStack(spacing: 4) {
      if view.turn == .previous { Text("上一轮").foregroundStyle(.tertiary) }
      if view.kinds.isEmpty {
        Text("没跑检查").foregroundStyle(.tertiary)
      } else {
        ForEach(Array(view.kinds.enumerated()), id: \.offset) { index, kind in
          if index > 0 { Text(verbatim: "·").foregroundStyle(.tertiary) }
          Text(verbatim: kind.kind.label(Self.lang)).foregroundStyle(.secondary)
          switch kind.status {
          case .pass: Image(systemName: "checkmark").foregroundStyle(.green)
          case .fail: Image(systemName: "xmark").foregroundStyle(Color(nsColor: .systemRed))
          case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
          case .notRun: Text("未跑").foregroundStyle(.tertiary)
          }
        }
      }
    }
    .lineLimit(1)
    .help(Text(verbatim: ([view.description(Self.lang)] + view.runs.map(\.command)).joined(separator: "\n")))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: view.description(Self.lang)))
  }
}

/// A card's members (CardMembers.tsx, Figma 111E): `N 个成员` and a glyph and count per state of the session's agent
/// team; the team strip in the session is the dispatch view's.
struct TeamMembersLine: View {
  let team: TeamState

  var body: some View {
    let members = team.members.filter { !$0.agentId.isEmpty }
    let counts = AgentTeam.counts(team)
    if !members.isEmpty {
      HStack(spacing: 6) {
        Text("\(members.count) 个成员").foregroundStyle(.secondary)
        ForEach(
          [(SessionStatus.running, counts.working), (.waiting, counts.asking), (.idle, counts.idle)].filter {
            $0.1 > 0
          },
          id: \.0
        ) { glyph, count in
          HStack(spacing: 2) {
            StatusGlyph(status: glyph, size: 10)
            Text(verbatim: "\(count)").monospacedDigit().foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
        }
      }
      .lineLimit(1)
    }
  }
}
