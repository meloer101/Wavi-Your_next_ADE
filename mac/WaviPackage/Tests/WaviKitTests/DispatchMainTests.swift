import Testing

@testable import WaviKit

// Replays Vectors/dispatch-main.json, written by src/main/dispatch/dispatch-main.vectors.test.ts.
private struct DispatchMainVectors: Decodable, Sendable {
  struct Inbox: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let input: String
    let out: String?
    var testDescription: String { name }
  }
  struct Config: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let toml: String
    let out: Bool
    var testDescription: String { name }
  }
  struct ConfigPath: Decodable, Sendable {
    let env: [String: String]
    let home: String
    let out: String
  }
  struct Token: Decodable, Sendable {
    let secret: String
    let sessionId: String
    let out: String
  }
  let parseInbox: [Inbox]
  let setsSandboxMode: [Config]
  let codexConfigPath: [ConfigPath]
  let waviToken: [Token]
}

private let vectors = Vectors.load("dispatch-main", as: DispatchMainVectors.self)

@Test(arguments: vectors.parseInbox)
private func parseInbox(_ vector: DispatchMainVectors.Inbox) {
  #expect(ClaudeInbox.parse(OrderedJSON.parse(vector.input))?.json.stringify() == vector.out)
}

@Test(arguments: vectors.setsSandboxMode)
private func setsSandboxMode(_ vector: DispatchMainVectors.Config) {
  #expect(CodexSandboxMode.isSet(inConfig: vector.toml) == vector.out)
}

@Test func codexConfigPath() {
  for vector in vectors.codexConfigPath {
    #expect(CodexSandboxMode.configPath(env: vector.env, home: vector.home) == vector.out, "\(vector.env)")
  }
}

@Test func waviToken() {
  for vector in vectors.waviToken {
    #expect(Dispatch.waviToken(secret: vector.secret, sessionId: vector.sessionId) == vector.out)
  }
}
