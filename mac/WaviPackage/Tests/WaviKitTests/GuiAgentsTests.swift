// Replays Vectors/gui-agents.json (src/shared/gui-agents.vectors.test.ts): the GUI driver table and its answers for
// every agent.
import Testing

@testable import WaviKit

private let vectors = Vectors.load("gui-agents", as: JSONValue.self)

private let agentCases: [VectorCase] = (vectors["agents"]?.array ?? []).map {
  VectorCase(name: $0["agent"]?.string ?? "?", value: $0)
}

private let found: [AgentAvailability?] = (vectors["found"]?.array ?? []).map { f in
  guard case .object(let o) = f else { return nil }
  var agents: [CliAgent: Bool] = [:]
  for (key, value) in o { if let agent = CliAgent(rawValue: key), let b = value.bool { agents[agent] = b } }
  let adapters = o["adapters"]?.object?.compactMapValues(\.bool)
  return AgentAvailability(agents: agents, adapters: adapters ?? [:])
}

private func env(_ vars: [EnvVar]) -> JSONValue {
  .object(Dictionary(vars.map { ($0.name, JSONValue.string($0.value)) }, uniquingKeysWith: { $1 }))
}

private func strings(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }

/// The TS shape of a table row.
private func json(_ driver: GuiAgentDriver?) -> JSONValue {
  guard let driver else { return .null }
  var o: [String: JSONValue] = ["protocol": .string(driver.guiProtocol.rawValue)]
  switch driver {
  case .acp(let args, let vars, let launch):
    o["args"] = strings(args)
    if let vars { o["env"] = env(vars) }
    if let launch {
      var l: [String: JSONValue] = ["ask": strings(launch.ask)]
      if let auto = launch.auto { l["auto"] = strings(auto) }
      if let plan = launch.plan { l["plan"] = strings(plan) }
      if let e = launch.env {
        l["env"] = .object([
          "name": .string(e.name),
          "levels": .object(
            Dictionary(e.levels.map { ($0.key.rawValue, JSONValue.string($0.value)) }, uniquingKeysWith: { $1 })),
        ])
      }
      o["launchPermission"] = .object(l)
    }
  case .acpAdapter(let a):
    o["adapter"] = .object(["binary": .string(a.binary), "args": strings(a.args), "install": .string(a.install)])
  default: break
  }
  return .object(o)
}

private func json(_ a: GuiAvailability) -> JSONValue {
  switch a {
  case .available: .object(["kind": .string("available")])
  case .needsAdapter(let binary, let install):
    .object(["kind": .string("needs-adapter"), "binary": .string(binary), "install": .string(install)])
  case .cliOnly(let reason): .object(["kind": .string("cli-only"), "reason": .string(reason)])
  }
}

private func levels(_ l: [GuiPermission]) -> JSONValue { strings(l.map(\.rawValue)) }

@Suite struct GuiAgentsTests {
  @Test func everyAgentHasAVector() {
    #expect(agentCases.map(\.name) == CliAgent.allCases.map(\.rawValue))
  }

  @Test func acpLevels() {
    for v in vectors["acpLevels"]!.array! {
      #expect(levels(GuiAgents.acpPermissionLevels(auto: v["auto"]!.bool!)) == v["out"]!)
    }
  }

  @Test(arguments: agentCases) func agent(_ c: VectorCase) {
    let v = c.value
    let agent = CliAgent(rawValue: c.name)!
    #expect(json(agent.gui) == v["driver"]!)
    #expect(levels(GuiAgents.guiPermissionLevels(agent)) == v["levels"]!)
    let support = GuiAgents.launchPermissionOf(agent).map { s -> JSONValue in
      var o: [String: JSONValue] = ["auto": .bool(s.auto), "plan": .bool(s.plan), "perLevel": .bool(s.perLevel)]
      if let l = s.levels { o["levels"] = levels(l) }
      return .object(o)
    }
    #expect((support ?? .null) == v["launchPermission"]!)
    for a in v["args"]!.array! {
      let permission = a["permission"]?.string.flatMap(GuiPermission.init(rawValue:))
      #expect(
        strings(GuiAgents.launchPermissionArgs(agent, permission: permission, plan: a["plan"]?.bool)) == a["out"]!)
    }
    for e in v["env"]!.array! {
      let permission = e["permission"]?.string.flatMap(GuiPermission.init(rawValue:))
      #expect(env(GuiAgents.launchPermissionEnv(agent, permission: permission)) == e["out"]!)
    }
    #expect(GuiAgents.guiBinary(agent, agentBinary: agent.spec.binary) == v["binary"]!.string!)
    #expect(GuiAgents.guiAdapterOf(agent) == v["adapter"]!.string)
    #expect(GuiAgents.noGuiReason(agent, lang: .zh) == v["noGui"]!["zh"]!.string)
    #expect(GuiAgents.noGuiReason(agent, lang: .en) == v["noGui"]!["en"]!.string)
    for a in v["availability"]!.array! {
      let all = a["installed"]!.bool!
      #expect(json(GuiAgents.guiAvailability(agent, installed: { _ in all }, lang: .zh)) == a["zh"]!)
      #expect(json(GuiAgents.guiAvailability(agent, installed: { _ in all }, lang: .en)) == a["en"]!)
    }
    #expect(found.map { GuiAgents.startUi(.agent(agent), found: $0).rawValue } == v["startUi"]!.strings!)
    #expect(
      found.map { JSONValue.bool(GuiAgents.binaryInstalled($0)(agent.spec.binary)) } == v["installed"]!.array!)
  }

  @Test func shellAndAdapters() {
    #expect(found.map { GuiAgents.startUi(.shell, found: $0).rawValue } == vectors["shell"]!.strings!)
    for a in vectors["adapters"]!.array! {
      let binary = a["binary"]!.string!
      #expect(found.map { JSONValue.bool(GuiAgents.binaryInstalled($0)(binary)) } == a["out"]!.array!)
    }
  }
}
