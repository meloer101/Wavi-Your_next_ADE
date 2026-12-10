// What a session's hooks say besides its status, for the board's cards (PRD F9 进度 卡片: 这一轮的检查, v1.243 成员):
// the turn's checks (WaviKit TurnChecks, src/renderer/turn-checks/TurnChecksTag.tsx) and a Claude agent team (WaviKit
// AgentTeam, src/renderer/overview/CardMembers.tsx). StatusStore hands every agent event here; the state machine
// passes these two through without a status change.
import Observation
import SwiftUI
import WaviKit

@MainActor
@Observable
final class SessionFacts {
  private(set) var checks: [String: TurnCheckView] = [:]
  private(set) var teams: [String: TeamState] = [:]

  func take(_ id: String, _ event: AgentEvent) {
    switch event {
    case .checks(let json):
      let view = TurnChecks(json: json)?.view
      if checks[id] != view { checks[id] = view }
    case .team(let team):
      if teams[id] != team { teams[id] = team }
    default: break
    }
  }

  func forget(_ id: String) {
    checks[id] = nil
    teams[id] = nil
  }

  /// The preview's facts: 登录接口测试 ran its tests and lint this turn (138G draws the line on a 待审阅 card).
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
  static let lang: Lang = Bundle.main.preferredLocalizations.first == "en" ? .en : .zh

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
