// Replays Vectors/agent-team.json (src/main/hooks/teams.vectors.test.ts): Claude's hooks read as team hooks in both
// languages, the team reducer step by step, a TeamWatcher over the measured 2.1.325 run and edge sessions, and each
// member's second line.
import Testing

@testable import WaviKit

private let hookCases = VectorCase.list("agent-team", "hooks") { v, i in "hooks \(i): \(v["event"]?.string ?? "")" }
private let reduceCases = VectorCase.list("agent-team", "reduce") { _, i in "reduce \(i)" }
private let watchCases = VectorCase.list("agent-team", "watch") { v, i in "watch \(i) \(v["lang"]?.string ?? "")" }
private let lineCases = VectorCase.list("agent-team", "memberLine") { _, i in "line \(i)" }

extension TeamHook {
  var json: JSONValue {
    func hook(_ kind: String, _ fields: [(String, JSONValue?)] = []) -> JSONValue {
      .fields([("kind", .string(kind))] + fields)
    }
    switch self {
    case .reset: return hook("reset")
    case .spawned(let name, let agentId, let model):
      return hook(
        "spawned", [("name", .string(name)), ("agentId", .string(agentId)), ("model", model.map(JSONValue.string))])
    case .start(let agentId): return hook("start", [("agentId", .string(agentId))])
    case .idle(let agentId): return hook("idle", [("agentId", .string(agentId))])
    case .asking(let agentId): return hook("asking", [("agentId", .string(agentId))])
    case .action(let agentId, let action):
      return hook("action", [("agentId", .string(agentId)), ("action", .string(action))])
    case .lead(let working): return hook("lead", [("working", .bool(working))])
    case .message(let from, let to, let text):
      return hook("message", [("fromAgentId", .string(from)), ("to", .string(to)), ("text", .string(text))])
    }
  }

  init?(json: JSONValue) {
    let id = json["agentId"]?.string ?? ""
    switch json["kind"]?.string {
    case "reset": self = .reset
    case "spawned":
      self = .spawned(name: json["name"]?.string ?? "", agentId: id, model: json["model"]?.string)
    case "start": self = .start(agentId: id)
    case "idle": self = .idle(agentId: id)
    case "asking": self = .asking(agentId: id)
    case "action": self = .action(agentId: id, action: json["action"]?.string ?? "")
    case "lead": self = .lead(working: json["working"] == .bool(true))
    case "message":
      self = .message(
        fromAgentId: json["fromAgentId"]?.string ?? "", to: json["to"]?.string ?? "", text: json["text"]?.string ?? "")
    default: return nil
    }
  }
}

@Suite struct AgentTeamTests {
  @Test(arguments: hookCases) func teamHooks(_ c: VectorCase) {
    let payload = c.value["payload"]!.object!
    for (lang, key) in [(Lang.zh, "zh"), (.en, "en")] {
      let out = AgentTeam.hooks(event: c.value["event"]!.string!, payload: payload, lang: lang)
      #expect(JSONValue.array(out.map(\.json)) == c.value[key]!, "\(key)")
    }
  }

  @Test(arguments: reduceCases) func reduce(_ c: VectorCase) throws {
    var team: TeamState?
    for (i, step) in (c.value["steps"]!.array!).enumerated() {
      let hook = try #require(TeamHook(json: step["hook"]!))
      let next = AgentTeam.step(team, hook, at: step["at"]!.number!)
      #expect(next.team?.json ?? .null == step["team"]!, "step \(i)")
      #expect(next.changed == (step["same"] != .bool(true)), "step \(i)")
      #expect(AgentTeam.reduce(team, hook, at: step["at"]!.number!) == next.team)
      team = next.team
    }
    let ids = ["", "acoder-1", "adocs-1", "aplain-9", "areviewer-1", "ax-1"]
    #expect(JSONValue.array(ids.map { .bool(AgentTeam.isTeammate(team, $0)) }) == c.value["isTeammate"]!)
    let counts = team.map(AgentTeam.counts)
    let countsJSON = counts.map {
      JSONValue.object([
        "working": .number(Double($0.working)), "asking": .number(Double($0.asking)), "idle": .number(Double($0.idle)),
      ])
    }
    #expect(countsJSON ?? .null == c.value["counts"]!)
  }

  @Test(arguments: watchCases) func watcher(_ c: VectorCase) throws {
    let lang: Lang = c.value["lang"]!.string! == "zh" ? .zh : .en
    var sent: [JSONValue] = []
    var step = 0
    let watcher = TeamWatcher { sessionId, agent, team in
      sent.append(
        .object([
          "step": .number(Double(step)), "sessionId": .string(sessionId), "agent": .string(agent.rawValue),
          "team": team?.json ?? .null,
        ]))
    }
    var teammates: [JSONValue] = []
    for s in c.value["steps"]!.array! {
      let a = s.array!
      let agent = try #require(HookAgent(rawValue: a[1].string!))
      watcher.observe("s1", agent: agent, event: a[2].string!, payload: a[3], at: a[0].number!, lang: lang)
      teammates.append(.bool(watcher.isTeammate("s1", "ax-1")))
      step += 1
    }
    #expect(sent.count == c.value["sent"]!.array!.count)
    for (i, (got, want)) in zip(sent, c.value["sent"]!.array!).enumerated() { #expect(got == want, "emit \(i)") }
    #expect(JSONValue.array(teammates) == c.value["teammates"]!)
    watcher.forget("s1")
    #expect(!watcher.isTeammate("s1", "ax-1"))
  }

  @Test(arguments: lineCases) func memberLine(_ c: VectorCase) throws {
    let m = c.value["member"]!
    let member = TeamMember(
      name: m["name"]!.string!, agentId: m["agentId"]!.string!,
      state: try #require(TeamMemberState(rawValue: m["state"]!.string!)), action: m["action"]?.string, spans: [])
    #expect(AgentTeam.memberLine(member, lang: .zh) == c.value["zh"]!.string!)
    #expect(AgentTeam.memberLine(member, lang: .en) == c.value["en"]!.string!)
  }

  @Test func glyphs() {
    #expect(TeamMemberState.working.glyph == .running)
    #expect(TeamMemberState.asking.glyph == .needsYou)
    #expect(TeamMemberState.idle.glyph == .idle)
  }
}
