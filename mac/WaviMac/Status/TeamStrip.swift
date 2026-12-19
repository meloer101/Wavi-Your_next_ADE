// Claude's agent team under the lead's terminal (PRD §6.20, Figma 83′C / 83″B / 142E, team/TeamStrip.tsx): one strip
// in the session's pane once the team has a teammate. Folded, one line: 队伍 · N 人, how many work / wait on you / idle,
// and the teammate that needs you with 去处理; open, a lane per member over time (WaviKit TeamLanes) with the messages
// they sent as arrows between lanes. Display only: a teammate's ask is answered in the lead's terminal, so 去处理 puts
// the keyboard there.
import SwiftUI
import WaviKit

/// Folded or open, per session, for as long as the app runs (TeamStrip.tsx's module-level `folded`).
@MainActor
@Observable
final class TeamStripFolds {
  static let shared = TeamStripFolds()
  var folded: Set<String> = []
}

struct TeamStrip: View {
  let session: String
  @Environment(StatusStore.self) private var status

  /// Lanes 46 high, their line at the name line's centre (Figma 83″B); the who column 210 wide.
  static let lane: CGFloat = 46
  static let line: CGFloat = 9
  static let who: CGFloat = 210

  var body: some View {
    if let team = status.facts.teams[session], team.members.count >= 2 {
      let open = !TeamStripFolds.shared.folded.contains(session)
      VStack(alignment: .leading, spacing: 0) {
        head(team, open: open)
        if open {
          TimelineView(.periodic(from: .now, by: 5)) { timeline in
            TeamLanesView(
              team: team, lead: status.facts.models[session], lang: status.lang,
              now: max(timeline.date.timeIntervalSince1970 * 1000, TeamLanes.lastEvent(team)))
          }
        }
      }
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(verbatim: SessionGroups.teamTitle(team.members.count - 1, lang: status.lang)))
    }
  }

  private func head(_ team: TeamState, open: Bool) -> some View {
    let counts = AgentTeam.counts(team)
    let asking = team.members.first { $0.state == .asking }
    return HStack(spacing: 8) {
      Image(systemName: "person.3")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
      Text(verbatim: SessionGroups.teamTitle(team.members.count - 1, lang: status.lang))
        .font(.system(size: 13, weight: .medium))
      ForEach(
        [(TeamMemberState.working, counts.working), (.asking, counts.asking), (.idle, counts.idle)].filter { $0.1 > 0 },
        id: \.0
      ) { state, count in
        HStack(spacing: 3) {
          StatusGlyph(status: StatusRules.glyph(state.glyph, phase: nil), size: 10)
            .frame(width: 12, height: 12)
          Text(verbatim: String(count)).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
      }
      Spacer(minLength: 8)
      if !open, let asking {
        Text(verbatim: "\(asking.name) \(AgentTeam.memberLine(asking, lang: status.lang))")
          .font(.system(size: 11))
          .foregroundStyle(SessionStatus.waiting.tint)
          .lineLimit(1)
        Button("去处理") { focusTerminalView(session) }
          .controlSize(.small)
      }
      Button {
        if open { TeamStripFolds.shared.folded.insert(session) } else { TeamStripFolds.shared.folded.remove(session) }
      } label: {
        Image(systemName: open ? "chevron.down" : "chevron.up")
          .font(.system(size: 11, weight: .semibold))
          .frame(width: 20, height: 20)
          .contentShape(.rect)
      }
      .buttonStyle(.stateIcon)
      .foregroundStyle(.secondary)
      .accessibilityLabel(Text(open ? "收起队伍" : "展开队伍"))
    }
    .padding(.horizontal, 12)
    .frame(height: 36)
  }
}

/// The open strip: the who column (glyph · name · model over what now) beside the time axis, now at its right edge, and
/// the axis labels under it.
private struct TeamLanesView: View {
  let team: TeamState
  /// The lead's model as the CLI names it.
  let lead: String?
  let lang: Lang
  let now: Double

  var body: some View {
    let layout = TeamLanes.layout(team, now: now, lang: lang)
    let height = CGFloat(team.members.count) * TeamStrip.lane
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .top, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(team.members, id: \.name) { member in
            who(member).frame(height: TeamStrip.lane, alignment: .top)
          }
        }
        .frame(width: TeamStrip.who, alignment: .leading)
        axis(layout).frame(height: height)
      }
      ZStack {
        ForEach(layout.ticks, id: \.left) { tick in
          Text(verbatim: tick.label)
            .frame(
              maxWidth: .infinity,
              alignment: tick.left == 0 ? .leading : tick.left == 100 ? .trailing : .center)
        }
      }
      .font(.system(size: 10))
      .foregroundStyle(.tertiary)
      .padding(.leading, TeamStrip.who)
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 10)
  }

  private func who(_ member: TeamMember) -> some View {
    let model = member.name == AgentTeam.lead ? lead : member.model
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        StatusGlyph(status: StatusRules.glyph(member.state.glyph, phase: nil), size: 11)
        Text(verbatim: member.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
        if let model {
          Text(verbatim: model).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
        }
      }
      .frame(height: 18)
      Text(verbatim: AgentTeam.memberLine(member, lang: lang))
        .font(.system(size: 11))
        .foregroundStyle(
          member.state == .asking ? AnyShapeStyle(SessionStatus.waiting.tint) : AnyShapeStyle(.secondary)
        )
        .lineLimit(1)
        .padding(.leading, 22)
    }
    .padding(.trailing, 12)
  }

  private func axis(_ layout: LaneLayout) -> some View {
    GeometryReader { box in
      let width = box.size.width
      let lineY = { (lane: Int) in CGFloat(lane) * TeamStrip.lane + TeamStrip.line }
      ZStack(alignment: .topLeading) {
        Canvas { context, size in
          for lane in team.members.indices {
            var base = Path()
            base.move(to: CGPoint(x: 0, y: lineY(lane)))
            base.addLine(to: CGPoint(x: size.width, y: lineY(lane)))
            context.stroke(base, with: .style(.separator), lineWidth: 1)
          }
          var nowLine = Path()
          nowLine.move(to: CGPoint(x: size.width - 0.5, y: 0))
          nowLine.addLine(to: CGPoint(x: size.width - 0.5, y: size.height))
          context.stroke(nowLine, with: .style(.tertiary), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
          for bar in layout.bars {
            let rect = CGRect(
              x: size.width * bar.left / 100, y: lineY(bar.lane) - 2, width: size.width * bar.width / 100, height: 4)
            let fill: GraphicsContext.Shading =
              switch bar.kind {
              case .done: .style(.secondary)
              case .working: .color(SessionStatus.running.tint)
              case .asking: .color(SessionStatus.waiting.tint)
              }
            context.fill(Path(roundedRect: rect, cornerRadius: 2), with: fill)
          }
          for arrow in layout.arrows {
            let x = size.width * arrow.x / 100
            let y0 = lineY(arrow.from)
            let y1 = lineY(arrow.to)
            let dir: CGFloat = y1 > y0 ? 1 : -1
            let tip = y1 - dir * 4
            let ink: GraphicsContext.Shading = arrow.latest ? .style(.primary) : .style(.secondary)
            context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y0 - 2.5, width: 5, height: 5)), with: ink)
            var path = Path()
            path.move(to: CGPoint(x: x, y: y0 + dir * 3))
            path.addLine(to: CGPoint(x: x, y: tip))
            path.move(to: CGPoint(x: x - 3.5, y: tip - dir * 6))
            path.addLine(to: CGPoint(x: x, y: tip))
            path.addLine(to: CGPoint(x: x + 3.5, y: tip - dir * 6))
            context.stroke(path, with: ink, lineWidth: 1)
          }
        }
        ForEach(Array(layout.arrows.enumerated()), id: \.offset) { _, arrow in
          Text(verbatim: arrow.label)
            .font(.system(size: 11))
            .foregroundStyle(arrow.latest ? .secondary : .tertiary)
            .lineLimit(1)
            .frame(maxWidth: max(0, width * arrow.room / 100 - 12), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .offset(x: width * arrow.x / 100 + 6, y: (lineY(arrow.gap) + lineY(arrow.gap + 1)) / 2 - 8)
        }
      }
    }
    .accessibilityHidden(true)
  }
}
