import Testing

@testable import WaviKit

// Replays Vectors/dispatch.json, written by src/shared/dispatch.vectors.test.ts.
private struct DispatchVectors: Decodable, Sendable {
  struct Raw: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let input: String
    let out: String?
    let responseMs: Int?
    let output: String?
    var testDescription: String { name }
  }
  struct Agent: Decodable, Sendable {
    let agent: String
    let reportChannel: String
    let turnEndEstimated: Bool
    let systemPromptArgs: [String]?
  }
  struct Block: Decodable, Sendable {
    let codexSandboxMode: Bool
    let zh: String?
    let en: String?
  }
  struct Kind: Decodable, Sendable {
    let kind: String
    let ui: String
    let canLead: Bool
    let canLeadCard: Bool
    let leaderLaunchArgs: [String]
    let leaderLaunchArgsNoDir: [String]
    let leaderBlock: [Block]
    let leaderBlockNoCheck: String?
  }
  struct Title: Decodable, Sendable {
    let task: String
    let title: String?
    let out: String
  }
  struct Every: Decodable, Sendable {
    let input: String
    let out: Int?
  }
  struct TextCheck: Decodable, Sendable {
    let text: String
    let out: Bool
  }
  struct Argv: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let argv: [String]
    let out: String
    var testDescription: String { name }
  }
  let parseWaviCommand: [Raw]
  let parseWaviArgv: [Argv]
  let waviHelp: String
  let waviSkill: String
  let parseWaviResult: [Raw]
  let parseDeliverRequest: [Raw]
  let agents: [Agent]
  let kinds: [Kind]
  let titleFor: [Title]
  let parseEvery: [Every]
  let looksLikeReport: [TextCheck]
  let isSessionIdText: [TextCheck]
}

private let vectors = Vectors.load("dispatch", as: DispatchVectors.self)

private func parse(_ text: String) -> OrderedJSON? { OrderedJSON.parse(JSONValue.expand(text)) }
private func expand(_ text: String?) -> String? { text.map(JSONValue.expand) }

@Test(arguments: vectors.parseWaviCommand)
private func parseWaviCommand(_ vector: DispatchVectors.Raw) {
  let parsed = Dispatch.parseWaviCommand(parse(vector.input))
  let json: OrderedJSON =
    switch parsed {
    case .ok(let command): .fields([("ok", .bool(true)), ("command", command.json)])
    case .error(let error): .fields([("ok", .bool(false)), ("error", .string(error))])
    }
  #expect(json.stringify() == expand(vector.out))
  if case .ok(let command) = parsed { #expect(command.responseMs == vector.responseMs) }
}

/// `wavi`'s argv as the TS `WaviArgv` union, `{ kind, … }`.
@Test(arguments: vectors.parseWaviArgv)
private func parseWaviArgv(_ vector: DispatchVectors.Argv) {
  let json: OrderedJSON =
    switch WaviArgv.parse(vector.argv) {
    case .command(let command, let asJSON):
      .fields([("kind", .string("command")), ("command", command), ("json", .bool(asJSON))])
    case .commandStdin(let command, let field, let asJSON):
      .fields([
        ("kind", .string("command-stdin")), ("command", command), ("field", .string(field)), ("json", .bool(asJSON)),
      ])
    case .skill: .fields([("kind", .string("skill"))])
    case .help: .fields([("kind", .string("help"))])
    case .error(let error): .fields([("kind", .string("error")), ("error", .string(error))])
    }
  #expect(json.stringify() == JSONValue.expand(vector.out))
}

/// The TS texts, with the native-only `wavi task ls --todo` (PRD v1.371 ④) the frozen TS does not have.
@Test func waviTexts() {
  let help = vectors.waviHelp.replacingOccurrences(
    of: "  wavi task ls [--all]               (--all: leader only, the whole project)",
    with:
      "  wavi task ls [--all | --todo]      (--all: leader only, the whole project; --todo: its to-do cards, in order)")
  let showLine = "`wavi task show <card>` prints one card in full.\n"
  let skill = vectors.waviSkill.replacingOccurrences(
    of: showLine,
    with: showLine
      + "- `wavi task ls --todo` lists the project's to-do cards (cards the user wrote that no session has started) in the order to take them, most urgent first. Any session of the project may `wavi task show` them and start one with `wavi run <agent> \"<task>\" --task <card>`, which binds it to the new session.\n"
  )
  #expect(help != vectors.waviHelp && skill != vectors.waviSkill)
  #expect(WaviArgv.helpText == help)
  #expect(WaviArgv.skillText == skill)
}

@Test func withStdin() {
  let run = OrderedJSON.fields([("name", .string("run")), ("agent", .string("codex"))])
  #expect(
    WaviArgv.withStdin(run, field: "task", text: "a\nb").stringify() == #"{"name":"run","agent":"codex","task":"a\nb"}"#
  )
  let type = OrderedJSON.fields([
    ("name", .string("browser")), ("op", .fields([("do", .string("type")), ("ref", .string("e3"))])),
  ])
  #expect(
    WaviArgv.withStdin(type, field: "text", text: "hi").stringify()
      == #"{"name":"browser","op":{"do":"type","ref":"e3","text":"hi"}}"#)
}

@Test(arguments: vectors.parseWaviResult)
private func parseWaviResult(_ vector: DispatchVectors.Raw) {
  let result = Dispatch.parseWaviResult(parse(vector.input))
  #expect(result?.json.stringify() == expand(vector.out))
  #expect(result?.output == expand(vector.output))
}

@Test(arguments: vectors.parseDeliverRequest)
private func parseDeliverRequest(_ vector: DispatchVectors.Raw) {
  let request = Dispatch.parseDeliverRequest(parse(vector.input))
  let json = request.map {
    OrderedJSON.fields([
      ("sessionId", .string($0.sessionId)), ("agent", .string($0.agent.rawValue)), ("text", .string($0.text)),
      ("agentSessionId", $0.agentSessionId.map { .string($0) }),
    ])
  }
  #expect(json?.stringify() == expand(vector.out))
}

@Test func agents() {
  #expect(vectors.agents.count == CliAgent.allCases.count)
  for vector in vectors.agents {
    let agent = CliAgent(rawValue: vector.agent)!
    #expect(Dispatch.reportChannel(of: agent).rawValue == vector.reportChannel, "\(agent)")
    #expect(Dispatch.turnEndEstimated(agent) == vector.turnEndEstimated, "\(agent)")
    #expect(
      Dispatch.systemPromptArgs(agent, text: "Line one \"quoted\" \\ back\nline two") == vector.systemPromptArgs,
      "\(agent)")
  }
}

@Test func kinds() {
  for vector in vectors.kinds {
    let kind = AgentKind(rawValue: vector.kind)!
    let ui = SessionUi(rawValue: vector.ui)!
    let label = "\(vector.kind) \(vector.ui)"
    #expect(Dispatch.canLead(kind, ui: ui) == vector.canLead, "\(label)")
    #expect(Dispatch.canLeadCard(kind, ui: ui) == vector.canLeadCard, "\(label)")
    #expect(
      Dispatch.leaderLaunchArgs(kind, waviDir: "/private/tmp/wavi-501-abc/s \"1\"") == vector.leaderLaunchArgs,
      "\(label)")
    #expect(Dispatch.leaderLaunchArgs(kind, waviDir: nil) == vector.leaderLaunchArgsNoDir, "\(label)")
    for block in vector.leaderBlock {
      let check = LeaderCheck(codexSandboxMode: block.codexSandboxMode)
      #expect(Dispatch.leaderBlock(kind, ui: ui, check: check, lang: .zh) == block.zh, "\(label)")
      #expect(Dispatch.leaderBlock(kind, ui: ui, check: check, lang: .en) == block.en, "\(label)")
    }
    #expect(Dispatch.leaderBlock(kind, ui: ui, check: nil, lang: .en) == vector.leaderBlockNoCheck, "\(label)")
  }
}

@Test func textChecks() {
  for vector in vectors.titleFor {
    #expect(
      Dispatch.titleFor(task: JSONValue.expand(vector.task), title: vector.title)
        == JSONValue.expand(vector.out), "\(vector.task.prefix(20))")
  }
  for vector in vectors.parseEvery {
    #expect(Dispatch.parseEvery(parse(vector.input)) == vector.out, "\(vector.input)")
  }
  for vector in vectors.looksLikeReport {
    #expect(Dispatch.looksLikeReport(vector.text) == vector.out, "\(vector.text)")
  }
  for vector in vectors.isSessionIdText {
    #expect(Dispatch.isSessionIdText(JSONValue.expand(vector.text)) == vector.out, "\(vector.text.prefix(20))")
  }
}
