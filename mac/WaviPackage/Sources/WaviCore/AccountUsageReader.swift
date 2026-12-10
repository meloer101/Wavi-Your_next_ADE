// Reads the account's plan usage through the installed CLIs themselves (PRD F11, §6.6 / §6.7), the port of
// src/main/hooks/account-usage.ts, so Wavi never touches their login: no Keychain item, no `auth.json`, no token
// refresh racing the CLI. Neither call starts a model turn.
// - Claude Code 2.1.304+: a headless `claude -p` with stream-json input answers the `get_usage` control request
//   (experimental) with the same data as `/usage`. Hooks, settings files, MCP servers and session saving are off, so
//   nothing of the user's runs and nothing is written; the process exits once it has answered (~1.2 s).
// - Codex 0.48+: `codex app-server` answers `account/rateLimits/read` and pushes `account/rateLimits/updated`. Kept
//   running while it is asked often, closed after a quiet spell.
// Both run in the user's login shell, so a version manager puts the CLI on PATH.
import Foundation
import Synchronization
import WaviKit

/// The login shell the CLIs run in (`<path> -l -i -c "exec …"`), its environment (TR_* variables are dropped, so the
/// helper never reports to Wavi as a session) and its working directory.
public struct AccountShell: Sendable {
  public var path: String
  public var environment: [String: String]
  public var directory: String

  public init(
    path: String, environment: [String: String] = ProcessInfo.processInfo.environment,
    directory: String = NSTemporaryDirectory()
  ) {
    self.path = path
    self.environment = environment
    self.directory = directory
  }

  /// The user's shell ($SHELL, else zsh).
  public static func login(environment: [String: String] = ProcessInfo.processInfo.environment) -> AccountShell {
    let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    return AccountShell(path: shell, environment: environment)
  }
}

/// Why a read failed, as the TS `Error` message.
struct AccountError: Error, CustomStringConvertible {
  var description: String
  init(_ description: String) { self.description = description }
}

/// Shells report an unknown command with 127.
private let exitCommandNotFound: Int32 = 127

/// A CLI run in the login shell with stdin and stdout piped (stderr dropped). Stdout's newline-delimited JSON objects
/// come out of `events`, shell rc noise skipped; the last event is `.closed` once stdout ended and the shell exited.
final class ShellProcess: Sendable {
  enum Event: Sendable {
    case message(OrderedJSON)
    /// Node's `close (code, signal)`: the reason is the signal's name, or `code N`.
    case closed(code: Int32?, reason: String)
  }

  let events: AsyncStream<Event>
  private let process: Process
  private let input: FileHandle

  init(_ shell: AccountShell, words: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell.path)
    process.arguments = ["-l", "-i", "-c", "exec " + words.map(AgentLaunch.shellQuote).joined(separator: " ")]
    process.environment = shell.environment.filter { !$0.key.hasPrefix("TR_") }
    process.currentDirectoryURL = URL(fileURLWithPath: shell.directory)
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    // A write after the CLI exited fails with EPIPE instead of killing Wavi.
    _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    let (events, continuation) = AsyncStream.makeStream(of: Event.self)
    try process.run()
    self.process = process
    self.events = events
    input = stdin.fileHandleForWriting
    let output = stdout.fileHandleForReading
    Thread.detachNewThread {
      var buffer: [UInt8] = []
      var chunk = [UInt8](repeating: 0, count: 65_536)
      // A plain read(2): it returns what the pipe has, where FileHandle.read(upToCount:) waits for the whole count.
      while true {
        let count = chunk.withUnsafeMutableBytes { Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count) }
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { break }
        buffer.append(contentsOf: chunk[..<count])
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
          let line = String(decoding: buffer[..<newline], as: UTF8.self)
          buffer.removeSubrange(...newline)
          if let message = OrderedJSON.parse(line), case .object = message { continuation.yield(.message(message)) }
        }
      }
      try? output.close()
      exited.wait()
      if process.terminationReason == .uncaughtSignal {
        continuation.yield(.closed(code: nil, reason: signalName(process.terminationStatus)))
      } else {
        continuation.yield(.closed(code: process.terminationStatus, reason: "code \(process.terminationStatus)"))
      }
      continuation.finish()
    }
  }

  /// One JSON line to stdin; a closed pipe is ignored.
  func send(_ message: OrderedJSON) {
    try? input.write(contentsOf: Data((message.stringify() + "\n").utf8))
  }

  func closeInput() {
    try? input.close()
  }

  /// `child.kill()`: SIGTERM.
  func kill() {
    if process.isRunning { process.terminate() }
  }
}

private func signalName(_ signal: Int32) -> String {
  let names: [Int32: String] = [
    SIGHUP: "SIGHUP", SIGINT: "SIGINT", SIGQUIT: "SIGQUIT", SIGABRT: "SIGABRT", SIGKILL: "SIGKILL",
    SIGSEGV: "SIGSEGV", SIGPIPE: "SIGPIPE", SIGTERM: "SIGTERM",
  ]
  return names[signal] ?? "signal \(signal)"
}

/// A task to cancel later, set after the closures that cancel it are made.
final class TaskSlot: Sendable {
  private let task = Mutex<Task<Void, Never>?>(nil)

  func set(_ task: Task<Void, Never>) { self.task.withLock { $0 = task } }

  func cancel() { task.withLock { $0?.cancel() } }
}

/// `{ "k": v, … }` in this order.
func jsonObject(_ entries: [(String, OrderedJSON)]) -> OrderedJSON { .object(JSONObject(entries)) }

/// A CLI's error value as text, at most 300 UTF-16 units (`errorText` in account-usage.ts).
func errorText(_ value: OrderedJSON?) -> String {
  let text = value?.string ?? (value ?? .string("unknown error")).stringify()
  let units = Array(text.utf16.prefix(300))
  return String(decoding: units, as: UTF16.self)
}

/// JavaScript truthiness.
private func truthy(_ value: OrderedJSON?) -> Bool {
  switch value {
  case nil, .null?: false
  case .bool(let b)?: b
  case .number(let n)?: n != 0 && !n.isNaN
  case .string(let s)?: !s.isEmpty
  case .array?, .object?: true
  }
}

public enum AccountUsageReader {
  public static let timeoutMs = 20_000.0

  /// The headless Claude that answers `get_usage`: the user's hooks, settings, MCP servers and session saving are off.
  public static let claudeArgs = [
    "claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
    "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#, "--strict-mcp-config", "--mcp-config",
    #"{"mcpServers":{}}"#, "--no-session-persistence", "--disable-slash-commands",
  ]

  /// One `get_usage` round trip; the process is closed as soon as it has answered.
  public static func readClaude(
    shell: AccountShell, timeoutMs: Double = timeoutMs, now: @escaping @Sendable () -> Double = WallClock.milliseconds
  ) async -> PollOutcome {
    let outcome = try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<PollOutcome, any Error>) in
      let once = FirstResult(cont)
      let process: ShellProcess
      do {
        process = try ShellProcess(shell, words: claudeArgs)
      } catch {
        once.resume(.success(.unsupported(state: .missing, detail: "could not start \(shell.path): \(error)")))
        return
      }
      let timer = TaskSlot()
      let finish: @Sendable (PollOutcome) -> Void = { outcome in
        guard once.resume(.success(outcome)) else { return }
        timer.cancel()
        process.closeInput()
        // Give it a moment to exit by itself (stdin closed), then make sure.
        Task {
          try? await Task.sleep(for: .seconds(2))
          process.kill()
        }
      }
      timer.set(
        Task {
          guard (try? await Task.sleep(for: .milliseconds(Int(timeoutMs)))) != nil else { return }
          finish(.error(detail: "claude did not answer get_usage in time", retryAfterMs: nil))
        })
      Task {
        for await event in process.events {
          switch event {
          case .closed(let code, let reason):
            finish(
              code == exitCommandNotFound
                ? .unsupported(state: .missing, detail: "claude was not found on PATH in a login shell")
                : .error(detail: "claude exited before answering (\(reason))", retryAfterMs: nil))
          case .message(let message):
            if let outcome = claudeAnswer(message, process: process, now: now) { finish(outcome) }
          }
        }
      }
      process.send(controlRequest("init", jsonObject([("subtype", .string("initialize"))])))
    }
    return outcome ?? .error(detail: "claude did not answer", retryAfterMs: nil)
  }

  private static func controlRequest(_ id: String, _ request: OrderedJSON) -> OrderedJSON {
    jsonObject([("type", .string("control_request")), ("request_id", .string(id)), ("request", request)])
  }

  /// What one stdout message settles, if anything; the initialize answer sends the usage request.
  private static func claudeAnswer(
    _ message: OrderedJSON, process: ShellProcess, now: @Sendable () -> Double
  ) -> PollOutcome? {
    guard message["type"]?.string == "control_response", let response = message["response"], truthy(response)
    else { return nil }
    let requestId = response["request_id"]?.string
    if requestId == "init" {
      if response["subtype"]?.string == "error" {
        return .error(detail: "initialize: \(errorText(response["error"]))", retryAfterMs: nil)
      }
      process.send(
        controlRequest(
          "usage", jsonObject([("subtype", .string("get_usage")), ("skip_behaviors", .bool(true))])))
      return nil
    }
    guard requestId == "usage" else { return nil }
    // An older Claude Code does not know the request.
    if response["subtype"]?.string == "error" {
      return .unsupported(state: .outdated, detail: "get_usage: \(errorText(response["error"]))")
    }
    let body = response["response"]
    let available = body?["rate_limits_available"] == .bool(true)
    if !truthy(body) || (!available && !truthy(body?["subscription_type"])) {
      return .unsupported(state: .noPlan, detail: "no claude.ai plan limits for this login (API key or gateway)")
    }
    guard available, let body else {
      return .error(detail: "claude could not read the plan limits right now", retryAfterMs: nil)
    }
    let usage = SessionMeta.parseClaudeAccountUsage(body.jsonValue, at: now())
    let plan = body["subscription_type"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    return .ok(usage: usage, plan: plan)
  }
}

/// A `codex app-server` for account reads. `read()` starts it when needed (initialize, then
/// `account/rateLimits/read`); `account/rateLimits/updated` pushes go to `onUpdate`.
public actor CodexAccountClient {
  /// Codex's app-server with `-s read-only -a never`; plugins off so none load just for this.
  public static let args = ["codex", "-s", "read-only", "-a", "never", "-c", "features.plugins=false", "app-server"]
  /// After this long without a request the app-server is closed (an idle poll every 10 minutes starts a new one).
  public static let idleCloseMs = 3 * 60_000.0

  /// What `account/read` said: a reason there are no plan figures, or the plan.
  private struct Login {
    var state: UsageAccountState?
    var plan: String?
  }

  private struct Pending {
    var continuation: CheckedContinuation<OrderedJSON?, any Error>
    var timer: Task<Void, Never>
  }

  private let shell: AccountShell
  private let onUpdate: @Sendable (VendorUsage) -> Void
  private let timeoutMs: Double
  private let idleCloseMs: Double
  private let now: @Sendable () -> Double
  private let words: [String]
  private var child: ShellProcess?
  private var ready: Task<Void, any Error>?
  private var nextId = 1
  private var pending: [Int: Pending] = [:]
  private var idleTimer: Task<Void, Never>?
  /// Codex before 0.151 takes no params for the read ("expected unit"); remembered once seen.
  private var plainRead = false
  /// This Codex did not answer account/read; not asked again.
  private var noLogin = false
  /// Why the last app-server went away: a request made after it (its exit seen first) fails with this at once.
  private var lastExit: AccountError?

  public init(
    shell: AccountShell, onUpdate: @escaping @Sendable (VendorUsage) -> Void,
    timeoutMs: Double = AccountUsageReader.timeoutMs, idleCloseMs: Double = CodexAccountClient.idleCloseMs,
    now: @escaping @Sendable () -> Double = WallClock.milliseconds, args: [String] = CodexAccountClient.args
  ) {
    self.shell = shell
    self.onUpdate = onUpdate
    self.timeoutMs = timeoutMs
    self.idleCloseMs = idleCloseMs
    self.now = now
    words = args
  }

  public func read() async -> PollOutcome {
    defer { armIdleClose() }
    do {
      try await start()
      let login = await readLogin()
      if let state = login?.state {
        return .unsupported(state: state, detail: "codex account: \(state.rawValue)")
      }
      let result = try await readRateLimits()
      let usage = SessionMeta.parseCodexAccountRateLimits(result?.jsonValue, at: now())
      return .ok(usage: usage, plan: login?.plan)
    } catch {
      let detail = "\(error)"
      let lower = detail.lowercased()
      if lower.contains("not installed") || lower.contains("not found on path") {
        return .unsupported(state: .missing, detail: detail)
      }
      // API-key logins, signed-out and third-party providers have no plan limits (0.165: "chatgpt authentication
      // required…").
      if lower.contains("authentication required") { return .unsupported(state: .noPlan, detail: detail) }
      return .error(detail: detail, retryAfterMs: nil)
    }
  }

  /// `account/read` (0.165, PRD §6.7): `{ account: null | { type: 'apiKey' } | { type: 'chatgpt', planType },
  /// requiresOpenaiAuth }`. Nil when this Codex does not answer it (the rate-limit read then says what it can); only a
  /// Codex that does not know the request is not asked again — a timeout or a closing app-server is.
  private func readLogin() async -> Login? {
    if noLogin { return nil }
    let result: OrderedJSON?
    do {
      result = try await request("account/read", jsonObject([]))
    } catch {
      let lower = "\(error)".lowercased()
      if lower.contains("unknown variant") || lower.contains("method not found") || lower.contains("-32601") {
        noLogin = true
      }
      return nil
    }
    guard case .object(let object)? = result, let account = object["account"] else { return nil }
    // No OpenAI login and none needed: a third-party provider, which has no plan windows.
    if account == .null {
      return Login(state: object["requiresOpenaiAuth"] == .bool(false) ? .noPlan : .signedOut)
    }
    guard case .object = account else { return nil }
    if account["type"]?.string == "apiKey" { return Login(state: .apiKey) }
    return Login(plan: account["planType"]?.string.flatMap { $0.isEmpty ? nil : $0 })
  }

  /// Newer Codex skips its reset-credit lookup for a background poll when asked; an older one rejects any params.
  private func readRateLimits() async throws -> OrderedJSON? {
    if plainRead { return try await request("account/rateLimits/read", jsonObject([])) }
    do {
      return try await request("account/rateLimits/read", jsonObject([("excludeResetCreditDetails", .bool(true))]))
    } catch {
      guard "\(error)".lowercased().contains("expected unit") else { throw error }
      plainRead = true
      return try await request("account/rateLimits/read", jsonObject([]))
    }
  }

  public func close() {
    idleTimer?.cancel()
    idleTimer = nil
    let closing = child
    child = nil
    ready = nil
    failAll(AccountError("codex app-server closed"))
    closing?.kill()
  }

  private func armIdleClose() {
    idleTimer?.cancel()
    let ms = idleCloseMs
    idleTimer = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(Int(ms)))) != nil else { return }
      await self?.close()
    }
  }

  private func failAll(_ error: any Error) {
    let all = pending
    pending = [:]
    for p in all.values {
      p.timer.cancel()
      p.continuation.resume(throwing: error)
    }
  }

  private func start() async throws {
    if let ready { return try await ready.value }
    let process = try spawn()
    let ready = Task {
      _ = try await request(
        "initialize",
        jsonObject([("clientInfo", jsonObject([("name", .string("wavi")), ("version", .string("0"))]))]))
      write(jsonObject([("method", .string("initialized"))]))
    }
    self.ready = ready
    do {
      try await ready.value
    } catch {
      // A failed start is not kept: the next read starts over.
      if child === process { close() }
      throw error
    }
  }

  private func spawn() throws -> ShellProcess {
    let process: ShellProcess
    do {
      process = try ShellProcess(shell, words: words)
    } catch {
      throw AccountError("could not start \(shell.path): \(error)")
    }
    child = process
    Task {
      for await event in process.events { self.handle(event, from: process) }
    }
    return process
  }

  private func handle(_ event: ShellProcess.Event, from process: ShellProcess) {
    switch event {
    case .closed(let code, let reason):
      guard child === process else { return }
      child = nil
      ready = nil
      let error = AccountError(
        code == exitCommandNotFound
          ? "codex was not found on PATH in a login shell" : "codex app-server exited (\(reason))")
      lastExit = error
      failAll(error)
    case .message(let message):
      if case .number(let n)? = message["id"] {
        guard let id = Int(exactly: n), let p = pending.removeValue(forKey: id) else { return }
        p.timer.cancel()
        let error = message["error"]
        if truthy(error) {
          p.continuation.resume(throwing: AccountError(errorText(error?["message"])))
        } else {
          p.continuation.resume(returning: message["result"])
        }
        return
      }
      if message["method"]?.string == "account/rateLimits/updated" {
        let params = jsonObject([("rateLimits", message["params"]?["rateLimits"] ?? .null)])
        if var usage = SessionMeta.parseCodexAccountRateLimits(params.jsonValue, at: now()) {
          usage.complete = false
          onUpdate(usage)
        }
      }
    }
  }

  private func write(_ message: OrderedJSON) {
    child?.send(message)
  }

  private func request(_ method: String, _ params: OrderedJSON) async throws -> OrderedJSON? {
    guard child != nil else { throw lastExit ?? AccountError("codex app-server closed") }
    let id = nextId
    nextId += 1
    let ms = timeoutMs
    return try await withCheckedThrowingContinuation { cont in
      let timer = Task { [weak self] in
        guard (try? await Task.sleep(for: .milliseconds(Int(ms)))) != nil else { return }
        await self?.timedOut(id, method)
      }
      pending[id] = Pending(continuation: cont, timer: timer)
      write(jsonObject([("id", .number(Double(id))), ("method", .string(method)), ("params", params)]))
    }
  }

  private func timedOut(_ id: Int, _ method: String) {
    pending.removeValue(forKey: id)?.continuation.resume(
      throwing: AccountError("codex did not answer \(method) in time"))
  }
}
