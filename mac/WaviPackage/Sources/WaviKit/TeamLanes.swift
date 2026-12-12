// Where the agent team's lanes draw what (Figma 83″B, 142E): one lane per member, time left to right with now at the
// right edge. Positions are percentages of the time axis, so the strip lays them out at any width. Port of
// src/renderer/team/lane-layout.ts; Tests/WaviKitTests/Vectors/lane-layout.json holds its outputs
// (src/renderer/team/lane-layout.vectors.test.ts).

public struct LaneBar: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    /// An ended stretch.
    case done
    /// Going on now, in its status.
    case working, asking
  }

  public var lane: Int
  public var left: Double
  public var width: Double
  public var kind: Kind
}

public struct LaneArrow: Hashable, Sendable {
  public var x: Double
  public var from: Int
  public var to: Int
  public var label: String
  /// The newest message: drawn a step stronger.
  public var latest: Bool
  /// The gap the label sits in: between lane `gap` and `gap + 1`, the last one before the arrow's head.
  public var gap: Int
  /// How much of the axis the label may take before the next arrow through its gap (percent).
  public var room: Double
}

public struct LaneTick: Hashable, Sendable {
  public var left: Double
  public var label: String
}

public struct LaneLayout: Hashable, Sendable {
  public var bars: [LaneBar]
  public var arrows: [LaneArrow]
  public var ticks: [LaneTick]
}

public enum TeamLanes {
  /// The axis never spans less than this, so a team that just formed is not drawn as a wall of bars.
  public static let minSpanMs: Double = 2 * 60_000
  /// A stretch shorter than this share of the axis is still drawn this wide.
  static let minBarPct = 0.4

  public static func layout(_ team: TeamState, now: Double, lang: Lang) -> LaneLayout {
    let to = now
    let from = min(max(team.startedAt, now - AgentTeam.windowMs), now - minSpanMs)
    let span = to - from
    func pct(_ t: Double) -> Double { min(100, max(0, (t - from) / span * 100)) }

    var bars: [LaneBar] = []
    for (lane, member) in team.members.enumerated() {
      for s in member.spans {
        let end = s.to ?? now
        if end < from { continue }
        let left = pct(s.from)
        let kind: LaneBar.Kind = s.to == nil ? (s.kind == .asking ? .asking : .working) : .done
        bars.append(LaneBar(lane: lane, left: left, width: max(minBarPct, pct(end) - left), kind: kind))
      }
    }

    var laneOf: [String: Int] = [:]
    for (i, m) in team.members.enumerated() where laneOf[m.name] == nil { laneOf[m.name] = i }
    let placed = team.messages.compactMap { m -> (text: String, a: Int, b: Int, x: Double)? in
      guard m.at >= from, let a = laneOf[m.from], let b = laneOf[m.to], m.from != m.to else { return nil }
      return (m.text, a, b, pct(m.at))
    }
    // An arrow between lanes a and b passes through the gaps min(a, b) … max(a, b) - 1.
    func crosses(_ p: (text: String, a: Int, b: Int, x: Double), _ gap: Int) -> Bool {
      min(p.a, p.b) <= gap && gap < max(p.a, p.b)
    }
    let arrows = placed.enumerated().map { i, p in
      let gap = p.b > p.a ? p.b - 1 : p.b
      let next = placed[(i + 1)...].first { crosses($0, gap) }
      return LaneArrow(
        x: p.x, from: p.a, to: p.b, label: p.text, latest: i == placed.count - 1, gap: gap,
        room: (next?.x ?? 100) - p.x)
    }

    func ago(_ ms: Double) -> String {
      if ms < 30_000 { return localized("现在", lang) }
      let minutes = max(1, Int((ms / 60_000).rounded()))
      return localized("\(minutes)m 前", lang)
    }
    let ticks = [
      LaneTick(left: 0, label: ago(span)), LaneTick(left: 50, label: ago(span / 2)),
      LaneTick(left: 100, label: localized("现在", lang)),
    ]
    return LaneLayout(bars: bars, arrows: arrows, ticks: ticks)
  }

  /// The newest time the team knows of: a replayed or skewed clock never puts its last event right of now.
  public static func lastEvent(_ team: TeamState) -> Double {
    var at = team.startedAt
    for m in team.members { for s in m.spans { at = max(at, s.to ?? s.from) } }
    for msg in team.messages { at = max(at, msg.at) }
    return at
  }
}
