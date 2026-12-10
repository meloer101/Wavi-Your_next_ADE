// An agent's models for an empty GUI session's agent menu (PRD F23 v1.159, Figma 65B), asked without starting a
// conversation — the way T3 Code (`6417151`) and Paseo (`27872a8`) do — so nothing shows up in the agent's own history.
// The asking half of src/main/gui/catalog.ts (`agentModels`); what the answers say is WaviKit's GuiCatalog:
//   Claude  `claude -p` stream-json, `initialize` only (no message, no transcript)
//   Codex   `codex app-server`, `model/list` only (no thread)
//   Grok    `grok agent stdio`, ACP `initialize` only — its `_meta.modelState` (T3 Code; never `session/new`)
//   Cursor  `cursor-agent models` (its ACP lists sessions, so no `session/new` there)
//   Pi      `pi --mode rpc --no-session --offline`, `get_available_models` + `get_state` (T3 Code)
// Other ACP agents only list models in a session: none is asked (the menu shows their default until they have run).
// Answers are kept a few minutes (a failure is not kept, so 重试 asks again); one probe per agent at a time. Where the
// binary is and the login shell's PATH come from the caller (agent detection is the app's).
import Foundation
import WaviKit

@MainActor
public final class GuiCatalogProbe {
  /// Starts a probe's process (AgentProcess by default).
  public typealias Spawn =
    @MainActor (
      _ command: String, _ args: [String], _ env: [String: String], _ cwd: String, _ handlers: GuiTransportHandlers
    ) throws -> GuiTransport

  public static let timeoutMs = 15_000
  public static let keepMs = 5 * 60_000

  private let loginPath: @MainActor () async -> String?
  private let binaryPath: @MainActor (CliAgent, String) async -> String?
  private let env: [String: String]
  private let lang: Lang
  private let cwd: String
  private let timeoutMs: Int
  private let keepMs: Double
  private let schedule: RpcScheduler
  private let now: @MainActor () -> Double
  private let spawn: Spawn
  private var kept: [CliAgent: (at: Double, task: Task<GuiCatalogResult, Never>)] = [:]

  /// `loginPath`: the login shell's PATH (nil: `env`'s). `binaryPath`: the agent's binary on that PATH, an absolute
  /// path, or nil when it is not installed. `env`: the app's environment, which the probe gets with that PATH.
  public init(
    loginPath: @escaping @MainActor () async -> String?,
    binaryPath: @escaping @MainActor (CliAgent, _ path: String) async -> String?,
    env: [String: String], lang: Lang, cwd: String = NSHomeDirectory(), timeoutMs: Int = GuiCatalogProbe.timeoutMs,
    keepMs: Int = GuiCatalogProbe.keepMs, schedule: @escaping RpcScheduler = GuiSessionDeps.mainScheduler,
    now: @escaping @MainActor () -> Double = { Date().timeIntervalSince1970 * 1000 },
    spawn: @escaping Spawn = GuiCatalogProbe.agentProcess
  ) {
    self.loginPath = loginPath
    self.binaryPath = binaryPath
    self.env = env
    self.lang = lang
    self.cwd = cwd
    self.timeoutMs = timeoutMs
    self.keepMs = Double(keepMs)
    self.schedule = schedule
    self.now = now
    self.spawn = spawn
  }

  public static func agentProcess(
    _ command: String, _ args: [String], _ env: [String: String], _ cwd: String, _ handlers: GuiTransportHandlers
  ) throws -> GuiTransport {
    try AgentProcess(executable: command, args: args, env: env, cwd: cwd, handlers: handlers)
  }

  /// The agent's models (kept `keepMs`; a failure is not kept, so 重试 asks again).
  public func models(_ agent: CliAgent) async -> GuiCatalogResult {
    guard GuiCatalog.agents.contains(agent) else { return .unsupported }
    if let hit = kept[agent], now() - hit.at < keepMs { return await hit.task.value }
    let task = Task { await self.ask(agent) }
    kept[agent] = (now(), task)
    let result = await task.value
    if case .failed = result, kept[agent]?.task == task { kept[agent] = nil }
    return result
  }

  private func ask(_ agent: CliAgent) async -> GuiCatalogResult {
    let path = await loginPath() ?? env["PATH"] ?? ""
    guard let binary = await binaryPath(agent, path) else {
      return .failed(reason: GuiCatalog.notFound(agent.spec.binary, lang: lang))
    }
    var env = self.env
    env["PATH"] = path
    do {
      guard let catalog = try await probe(agent, binary, env) else {
        return .failed(reason: GuiCatalog.noModels(lang))
      }
      return .ok(catalog)
    } catch {
      return .failed(reason: (error as? ProbeFailure)?.reason ?? String(describing: error))
    }
  }

  private func probe(_ agent: CliAgent, _ binary: String, _ env: [String: String]) async throws -> GuiModelCatalog? {
    switch agent {
    case .claude:
      var env = env
      env["CLAUDE_CODE_ENTRYPOINT"] = "wavi"
      let args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
      return try await talk(binary, args, env) { link in
        link.send([
          ("type", .string("control_request")), ("request_id", .string("wavi-models")),
          ("request", .object(JSONObject([("subtype", .string("initialize"))]))),
        ])
        let reply = try await link.next({
          $0["type"] == .string("control_response")
            && $0["response"]?.object?["request_id"] == .string("wavi-models")
        })[0]
        return GuiCatalog.claudeCatalog(
          reply["response"]?.object?["response"]?.object ?? JSONObject(), lang: self.lang)
      }
    case .codex:
      return try await talk(binary, ["-c", "check_for_update_on_startup=false", "app-server"], env) { link in
        let clientInfo = JSONObject([("name", .string("wavi")), ("version", .string("0"))])
        link.send([
          ("id", .number(1)), ("method", .string("initialize")),
          ("params", .object(JSONObject([("clientInfo", .object(clientInfo))]))),
        ])
        _ = try await link.next({ $0["id"] == .number(1) })
        link.send([("method", .string("initialized"))])
        link.send([("id", .number(2)), ("method", .string("model/list")), ("params", .object(JSONObject()))])
        let reply = try await link.next({ $0["id"] == .number(2) })[0]
        return GuiCatalog.codexCatalog(reply["result"]?.object?["data"]?.array ?? [], lang: self.lang)
      }
    case .grok:
      return try await talk(binary, ["agent", "stdio"], env) { link in
        let params = JSONObject([("protocolVersion", .number(1)), ("clientCapabilities", .object(JSONObject()))])
        link.send([
          ("jsonrpc", .string("2.0")), ("id", .number(1)), ("method", .string("initialize")),
          ("params", .object(params)),
        ])
        let reply = try await link.next({ $0["id"] == .number(1) })[0]
        return GuiCatalog.grokCatalog(reply["result"]?.object ?? JSONObject())
      }
    case .cursor:
      return GuiCatalog.cursorCatalog(try await output(binary, ["models"], env))
    case .pi:
      return try await talk(binary, ["--mode", "rpc", "--no-session", "--offline"], env) { link in
        link.send([("id", .string("models")), ("type", .string("get_available_models"))])
        link.send([("id", .string("state")), ("type", .string("get_state"))])
        let replies = try await link.next({ $0["id"] == .string("models") }, { $0["id"] == .string("state") })
        return GuiCatalog.piCatalog(
          replies[0]["data"]?.object?["models"]?.array ?? [], state: replies[1]["data"]?.object ?? JSONObject())
      }
    default:
      return nil
    }
  }

  /// A short-lived process spoken to in JSON lines; `body` sends and waits; the process is killed afterwards. It fails
  /// when the process ends first or nothing answers within `timeoutMs`.
  private func talk<T>(
    _ command: String, _ args: [String], _ env: [String: String],
    _ body: @MainActor (ProbeLink) async throws -> T
  ) async throws -> T {
    let link = ProbeLink(lang: lang)
    link.transport = try start(command, args, env, link)
    let lang = lang
    let cancel = schedule(timeoutMs) { [weak link] in link?.fail(GuiCatalog.noAnswer(lang)) }
    defer {
      cancel()
      link.transport?.kill()
    }
    return try await body(link)
  }

  /// One command's stdout, its lines joined (cursor-agent models).
  private func output(_ command: String, _ args: [String], _ env: [String: String]) async throws -> String {
    let link = ProbeLink(lang: lang)
    link.transport = try start(command, args, env, link)
    let lang = lang
    let cancel = schedule(timeoutMs) { [weak link] in
      link?.transport?.kill()
      link?.fail(GuiCatalog.noAnswer(lang))
    }
    defer { cancel() }
    return try await link.output()
  }

  private func start(_ command: String, _ args: [String], _ env: [String: String], _ link: ProbeLink) throws
    -> GuiTransport
  {
    do {
      return try spawn(
        command, args, env, cwd,
        GuiTransportHandlers(
          line: { [weak link] in link?.take($0) }, exit: { [weak link] in link?.exited($0) }))
    } catch {
      throw ProbeFailure(reason: (error as? AgentProcessError)?.description ?? String(describing: error))
    }
  }
}

private struct ProbeFailure: Error {
  var reason: String
}

/// A probe's process: messages out, the ones waited for in, its lines kept for `output`.
@MainActor
private final class ProbeLink {
  /// Messages waited for together, each slot filled by the first message its match takes.
  private final class Wait {
    var slots: [(match: (JSONObject) -> Bool, message: JSONObject?)]
    let continuation: CheckedContinuation<[JSONObject], Error>

    init(_ matches: [(JSONObject) -> Bool], _ continuation: CheckedContinuation<[JSONObject], Error>) {
      slots = matches.map { ($0, nil) }
      self.continuation = continuation
    }
  }

  var transport: GuiTransport?
  private let lang: Lang
  private var waits: [Wait] = []
  private var failed: ProbeFailure?
  private var lines: [String] = []
  private var outputWaiter: CheckedContinuation<String, Error>?
  private var done = false

  init(lang: Lang) { self.lang = lang }

  func send(_ fields: [(String, OrderedJSON)]) {
    _ = transport?.write(OrderedJSON.object(JSONObject(fields)).stringify())
  }

  /// The next messages each match takes (registered together, as `Promise.all` of the TS `next`s).
  func next(_ matches: (JSONObject) -> Bool...) async throws -> [JSONObject] {
    if let failed { throw failed }
    return try await withCheckedThrowingContinuation { waits.append(Wait(matches, $0)) }
  }

  /// Every stdout line once the process has ended.
  func output() async throws -> String {
    if let failed { throw failed }
    if done { return lines.joined(separator: "\n") }
    return try await withCheckedThrowingContinuation { outputWaiter = $0 }
  }

  func take(_ line: String) {
    lines.append(line)
    guard case .object(let message)? = OrderedJSON.parse(line) else { return }
    for (w, wait) in waits.enumerated() {
      guard let at = wait.slots.firstIndex(where: { $0.message == nil && $0.match(message) }) else { continue }
      wait.slots[at].message = message
      if wait.slots.allSatisfy({ $0.message != nil }) {
        waits.remove(at: w)
        wait.continuation.resume(returning: wait.slots.compactMap(\.message))
      }
      return
    }
  }

  func exited(_ exit: GuiProcessExit) {
    done = true
    outputWaiter?.resume(returning: lines.joined(separator: "\n"))
    outputWaiter = nil
    fail(GuiCatalog.exited(exit.signal == nil ? String(exit.exitCode) : "?", lang: lang))
  }

  func fail(_ reason: String) {
    if failed == nil { failed = ProbeFailure(reason: reason) }
    let waits = self.waits
    self.waits = []
    for wait in waits { wait.continuation.resume(throwing: failed!) }
    outputWaiter?.resume(throwing: failed!)
    outputWaiter = nil
  }
}
