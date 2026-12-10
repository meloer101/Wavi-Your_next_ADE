import Testing

@testable import WaviKit

private struct AgentLaunchVectors: Decodable, Sendable {
  struct Launch: Decodable, Sendable, Equatable {
    let args: [String]?
    let env: [String: String]?
  }
  struct Spec: Decodable, Sendable {
    struct Prompt: Decodable, Sendable {
      let kind: String
      let separator: Bool?
      let flag: String?
    }
    struct Tui: Decodable, Sendable {
      let binary: String
      let install: String
    }
    struct Effort: Decodable, Sendable {
      let args: [String]
      let values: [String]
    }
    let id: String
    let label: String
    let binary: String
    let install: String
    let tui: Tui?
    let fallbackPaths: [String]?
    let status: String
    let prompt: Prompt
    let resumeById: [String]?
    let continueLatest: [String]?
    let modelFlag: String?
    let effort: Effort?
    let baseArgs: [String]?
    let minStatusVersion: String?
    let env: [String: String]?
    let reviewCommand: String?
    let listedWhenMissing: Bool?
    let instructionFile: [String]?
  }
  struct Agent: Decodable, Sendable, CustomTestStringConvertible {
    let id: String
    let spec: Spec
    let cliBinary: String
    let cliInstall: String
    let promptOnCommandLine: Bool
    let permissions: [String: Launch]
    let cliPermissionLevels: [String]
    let cliPlainPermission: String?
    let cliPermissionHasDefault: Bool
    let guiPermissionLevels: [String]
    let hasHooks: Bool
    let hasOwnAdapter: Bool
    let headless: Bool
    let usageVendor: Bool
    let shortName: String
    let childPermission: [String: [String?]]
    var testDescription: String { id }
  }
  struct Options: Decodable, Sendable {
    let claudeSettingsPath: String?
    let codexConfig: [String]?
    let resumeAgentSessionId: String?
    let before: String?
    let pathPrefix: String?
    let model: String?
    let effort: String?
    let addDir: String?
    let permission: String?
    let piGatePath: String?
    let initialPrompt: String?
    let extraArgs: [String]?

    var value: AgentLaunchOptions {
      AgentLaunchOptions(
        claudeSettingsPath: claudeSettingsPath, codexConfig: codexConfig, resumeAgentSessionId: resumeAgentSessionId,
        before: before, pathPrefix: pathPrefix, model: model, effort: effort, addDir: addDir,
        permission: permission.map { GuiPermission(rawValue: $0)! }, piGatePath: piGatePath,
        initialPrompt: initialPrompt, extraArgs: extraArgs)
    }
  }
  struct Argv: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let kind: String
    let options: Options
    let out: [String]?
    let error: String?
    var testDescription: String { "\(kind): \(name)" }
  }
  struct ShellArgs: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let kind: String
    let shell: String
    let options: Options
    let out: [String]?
    let error: String?
    var testDescription: String { name }
  }
  struct Case<Input: Decodable & Sendable, Output: Decodable & Sendable>: Decodable, Sendable {
    let input: Input
    let out: Output
  }
  struct Marker: Decodable, Sendable, Equatable {
    let type: String
    let code: Int?
  }
  struct Dispatcher: Decodable, Sendable {
    let kind: String
    let ui: String
    let guiPermission: String?
    let guiPlan: Bool?
    let reported: String?
    let leaderLevel: String?
  }
  let cwd: String
  let continueLatest: String
  let agents: [Agent]
  let argv: [Argv]
  let shellArgs: [ShellArgs]
  let shellQuote: [Case<String, String>]
  let tomlString: [Case<String, String>]
  let marker: [Case<String, Marker?>]
  let launchModel: [Case<String, Bool>]
  let launchEffort: [Case<String, Bool>]
  let dispatcherPermission: [Case<Dispatcher, String?>]
}

private let vectors = Vectors.load("agent-launch", as: AgentLaunchVectors.self)

private func dictionary(_ env: [EnvVar]?) -> [String: String]? {
  env.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.name, $0.value) }) }
}

@Test func everyAgentInOrder() {
  #expect(CliAgent.allCases.map(\.rawValue) == vectors.agents.map(\.id))
  #expect(AgentLaunch.continueLatest == vectors.continueLatest)
}

@Test(arguments: vectors.agents)
private func agent(_ vector: AgentLaunchVectors.Agent) {
  let agent = CliAgent(rawValue: vector.id)!
  let spec = agent.spec
  let want = vector.spec
  #expect(spec.id == agent)
  #expect(spec.label == want.label)
  #expect(spec.binary == want.binary)
  #expect(spec.install == want.install)
  #expect(spec.tui?.binary == want.tui?.binary && spec.tui?.install == want.tui?.install)
  #expect(spec.fallbackPaths == want.fallbackPaths)
  #expect(spec.status.rawValue == want.status)
  switch spec.prompt {
  case .argv(let separator): #expect(want.prompt.kind == "argv" && separator == (want.prompt.separator ?? false))
  case .flag(let flag): #expect(want.prompt.kind == "flag" && flag == want.prompt.flag)
  case .type: #expect(want.prompt.kind == "type")
  }
  #expect(spec.resumeById == want.resumeById)
  #expect(spec.continueLatest == want.continueLatest)
  #expect(spec.modelFlag == want.modelFlag)
  #expect(spec.effort?.args == want.effort?.args && spec.effort?.values == want.effort?.values)
  #expect(spec.baseArgs == want.baseArgs)
  #expect(spec.minStatusVersion == want.minStatusVersion)
  #expect(dictionary(spec.env) == want.env)
  #expect(spec.reviewCommand == want.reviewCommand)
  #expect(spec.listedWhenMissing == (want.listedWhenMissing ?? false))
  #expect(spec.instructionFile == want.instructionFile)

  #expect(agent.cliBinary == vector.cliBinary)
  #expect(agent.cliInstall == vector.cliInstall)
  #expect(AgentLaunch.promptOnCommandLine(agent) == vector.promptOnCommandLine)
  let permissions = AgentLaunch.permissions(agent)
  #expect(Set(permissions.keys.map(\.rawValue)) == Set(vector.permissions.keys))
  for (level, launch) in permissions {
    let want = vector.permissions[level.rawValue]
    #expect(launch.args == want?.args && dictionary(launch.env) == want?.env, "\(level)")
  }
  #expect(AgentLaunch.cliPermissionLevels(agent).map(\.rawValue) == vector.cliPermissionLevels)
  #expect(AgentLaunch.cliPlainPermission(agent)?.rawValue == vector.cliPlainPermission)
  #expect(AgentLaunch.cliPermissionHasDefault(agent) == vector.cliPermissionHasDefault)
  #expect(AgentLaunch.guiPermissionLevels(agent).map(\.rawValue) == vector.guiPermissionLevels)
  #expect(agent.hasHooks == vector.hasHooks)
  #expect(agent.hasOwnAdapter == vector.hasOwnAdapter)
  #expect(agent.isHeadless == vector.headless)
  #expect(agent.isUsageVendor == vector.usageVendor)
  #expect(agent.shortName == vector.shortName)
  for (ui, levels) in vector.childPermission {
    let got = GuiPermission.allCases.map {
      AgentLaunch.childPermission($0, agent: agent, ui: SessionUi(rawValue: ui)!)?.rawValue
    }
    #expect(got == levels, "\(ui)")
  }
  #expect(AgentLaunch.childPermission(nil, agent: agent, ui: .cli) == nil)
}

@Test(arguments: vectors.argv)
private func argv(_ vector: AgentLaunchVectors.Argv) {
  let result = Result { () throws(AgentLaunchError) in
    try AgentLaunch.argv(CliAgent(rawValue: vector.kind)!, realCwd: vectors.cwd, options: vector.options.value)
  }
  switch result {
  case .success(let out): #expect(out == vector.out)
  case .failure(let error): #expect(error.message == vector.error)
  }
}

@Test(arguments: vectors.shellArgs)
private func shellArgs(_ vector: AgentLaunchVectors.ShellArgs) {
  let result = Result { () throws(AgentLaunchError) in
    try AgentLaunch.shellArgs(
      AgentKind(rawValue: vector.kind)!, realCwd: vectors.cwd, shell: vector.shell, options: vector.options.value)
  }
  switch result {
  case .success(let out): #expect(out == vector.out)
  case .failure(let error): #expect(error.message == vector.error)
  }
}

@Test func aQuoteBeforeACombiningMarkIsEscaped() {
  // `replaceAll("'", …)` works on UTF-16 units: the combining acute after the quote does not hide it.
  #expect(AgentLaunch.shellQuote("a'\u{301}b") == "'a'\\''\u{301}b'")
}

@Test func words() {
  for v in vectors.shellQuote { #expect(AgentLaunch.shellQuote(v.input) == v.out) }
  for v in vectors.tomlString { #expect(AgentLaunch.tomlString(v.input) == v.out) }
  for v in vectors.launchModel { #expect(AgentLaunch.isLaunchModel(v.input) == v.out, "\(v.input)") }
  for v in vectors.launchEffort { #expect(AgentLaunch.isLaunchEffort(v.input) == v.out, "\(v.input)") }
  for v in vectors.marker {
    let got: AgentLaunchVectors.Marker? =
      switch AgentLaunch.parseMarker(v.input) {
      case .exit(let code)?: .init(type: "exit", code: code)
      case .missing?: .init(type: "missing", code: nil)
      case nil: nil
      }
    #expect(got == v.out, "\(v.input)")
  }
}

@Test func dispatcherPermission() {
  for v in vectors.dispatcherPermission {
    let d = v.input
    let got = AgentLaunch.dispatcherPermission(
      kind: AgentKind(rawValue: d.kind)!, ui: SessionUi(rawValue: d.ui)!,
      guiPermission: d.guiPermission.flatMap(GuiPermission.init(rawValue:)), guiPlan: d.guiPlan,
      reported: d.reported, leaderLevel: d.leaderLevel.flatMap(GuiPermission.init(rawValue:)))
    #expect(got?.rawValue == v.out, "\(d)")
  }
}
