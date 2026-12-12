// Replays Vectors/lane-layout.json (src/renderer/team/lane-layout.vectors.test.ts): the agent team's bars, message
// arrows and axis ticks, in both languages.
import Foundation
import Testing

@testable import WaviKit

private func team(_ v: OrderedJSON) -> TeamState {
  let members = (v["members"]?.array ?? []).map { m in
    TeamMember(
      name: m["name"]?.string ?? "", agentId: m["agentId"]?.string ?? "", model: m["model"]?.string,
      state: TeamMemberState(rawValue: m["state"]?.string ?? "") ?? .idle, action: m["action"]?.string,
      spans: (m["spans"]?.array ?? []).map { s in
        TeamSpan(
          from: s["from"]?.number ?? 0, to: s["to"]?.number,
          kind: TeamSpan.Kind(rawValue: s["kind"]?.string ?? "") ?? .working)
      })
  }
  let messages = (v["messages"]?.array ?? []).map { m in
    TeamMessage(
      from: m["from"]?.string ?? "", to: m["to"]?.string ?? "", text: m["text"]?.string ?? "",
      at: m["at"]?.number ?? 0)
  }
  return TeamState(startedAt: v["startedAt"]?.number ?? 0, members: members, messages: messages)
}

private func close(_ a: Double, _ b: Double?) -> Bool { abs(a - (b ?? .nan)) < 1e-9 }

@Test(arguments: [(Lang.zh, "zh"), (Lang.en, "en")])
func laneLayoutMatchesTheTS(lang: Lang, key: String) throws {
  let v = try OrderedVectors.load("lane-layout")
  let cases = try #require(v[key]?.array)
  #expect(cases.count == 4)
  for c in cases {
    let name = c["name"]?.string ?? ""
    let input = try #require(v["teams"]?[name])
    let got = TeamLanes.layout(team(input), now: c["now"]?.number ?? 0, lang: lang)
    let want = try #require(c["out"])
    let bars = want["bars"]?.array ?? []
    #expect(got.bars.count == bars.count, "\(name)")
    for (g, w) in zip(got.bars, bars) {
      #expect(
        g.lane == Int(w["lane"]?.number ?? -1) && close(g.left, w["left"]?.number)
          && close(g.width, w["width"]?.number) && g.kind.rawValue == w["kind"]?.string, "\(name) \(g)")
    }
    let arrows = want["arrows"]?.array ?? []
    #expect(got.arrows.count == arrows.count, "\(name)")
    for (g, w) in zip(got.arrows, arrows) {
      #expect(
        close(g.x, w["x"]?.number) && g.from == Int(w["from"]?.number ?? -1) && g.to == Int(w["to"]?.number ?? -1)
          && g.label == w["label"]?.string && g.latest == (w["latest"] == .bool(true))
          && g.gap == Int(w["gap"]?.number ?? -1) && close(g.room, w["room"]?.number), "\(name) \(g)")
    }
    let ticks = want["ticks"]?.array ?? []
    #expect(got.ticks.map(\.label) == ticks.map { $0["label"]?.string ?? "" }, "\(name)")
    #expect(got.ticks.map(\.left) == ticks.map { $0["left"]?.number ?? -1 }, "\(name)")
  }
}
