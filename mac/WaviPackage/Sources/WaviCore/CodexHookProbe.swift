// Asks the installed Codex for the trust hash of our per-launch hook definitions (PRD §6.7). Port of
// src/main/hooks/codex-probe.ts: `codex app-server` speaks JSON-RPC over stdio, and its `hooks/list` reports every hook
// it would load for a directory together with `currentHash`. We start it with the same `-c hooks.<Event>=…` overrides
// the real launch uses, take the hashes of the `sessionFlags` entries, and pin exactly those with `hooks.state`.
// Nothing here touches `~/.codex`; the probe never starts a thread, so it costs no model turn.
import Darwin
import Foundation
import WaviKit

public enum CodexUnavailableReason: String, Sendable {
  case notInstalled = "codex-not-installed"
  case probeFailed = "codex-probe-failed"
}

/// The `-c` values to launch Codex with, or why it runs without our hooks (status then falls back to its titles).
public enum CodexHookPreparation: Equatable, Sendable {
  case ready(config: [String])
  case unavailable(reason: CodexUnavailableReason, detail: String)
}

public struct CodexProbeError: Error, Equatable, Sendable {
  public var reason: CodexUnavailableReason
  public var message: String

  public init(_ reason: CodexUnavailableReason, _ message: String) {
    self.reason = reason
    self.message = message
  }
}

/// Runs `codex app-server` with these overrides in this login shell and returns `{ key: currentHash }` of our hooks.
public typealias CodexHashProbe = @Sendable (_ overrides: [String], _ shell: String) async throws -> JSONObject

enum CodexHookProbe {
  static let timeout: Duration = .seconds(10)
  /// How long a failed probe is remembered, so every Codex launch does not pay for the same failure again.
  static let negativeCacheMs = 3 * 60_000.0
  /// Shells report an unknown command with 127.
  static let exitCommandNotFound: Int32 = 127

  /// Our hook definitions plus the trust pins; unavailable when the probe fails or does not cover every event.
  static func prepare(hookScript: String, shell: String, probe: CodexHashProbe) async -> CodexHookPreparation {
    let overrides = HookSettings.codexHookOverrides(hookScript: hookScript)
    do {
      let hashes = try await probe(overrides, shell)
      guard HookSettings.coversAllEvents(hashes), let trust = HookSettings.codexTrustOverride(hashes) else {
        print("[hooks] codex did not report trust hashes for our hooks; starting it without hooks")
        return .unavailable(reason: .probeFailed, detail: "codex did not report trust hashes for every hook event")
      }
      return .ready(config: overrides + [trust])
    } catch let error as CodexProbeError {
      print("[hooks] could not probe codex hook hashes:", error.message)
      return .unavailable(reason: error.reason, detail: error.message)
    } catch {
      print("[hooks] could not probe codex hook hashes:", error)
      return .unavailable(reason: .probeFailed, detail: "\(error)")
    }
  }

  /// The three JSON-RPC messages the probe sends: `initialize`, `initialized`, `hooks/list` for `cwd`.
  static func requests(cwd: String) -> String {
    let initialize = OrderedJSON.object(
      JSONObject([
        ("id", .number(1)), ("method", .string("initialize")),
        (
          "params",
          .object(
            JSONObject([("clientInfo", .object(JSONObject([("name", .string("wavi")), ("version", .string("0"))])))]))
        ),
      ]))
    let initialized = OrderedJSON.object(JSONObject([("method", .string("initialized"))]))
    let list = OrderedJSON.object(
      JSONObject([
        ("id", .number(2)), ("method", .string("hooks/list")),
        ("params", .object(JSONObject([("cwds", .array([.string(cwd)]))]))),
      ]))
    return [initialize, initialized, list].map { $0.stringify() + "\n" }.joined()
  }

  /// What one stdout line says about the `hooks/list` call: nil for anything else (shell rc noise, logs, other ids).
  static func listAnswer(_ line: String) -> Result<OrderedJSON?, CodexProbeError>? {
    guard let message = OrderedJSON.parse(line), message["id"]?.number == 2 else { return nil }
    if let error = message["error"] {
      let text = error["message"].map { $0.string ?? $0.stringify() } ?? "unknown error"
      return .failure(CodexProbeError(.probeFailed, "hooks/list failed: \(text)"))
    }
    return .success(message["result"])
  }

  /// The real probe: `<shell> -l -i -c 'exec codex app-server -c …'` (a version manager puts `codex` on PATH in a login
  /// shell). Fails as soon as the child exits (`notInstalled` for exit 127) instead of waiting for the timeout.
  static func probeHashes(_ overrides: [String], shell: String) async throws -> JSONObject {
    let words = (["codex", "app-server"] + overrides.flatMap { ["-c", $0] }).map(AgentLaunch.shellQuote)
    let cwd = NSTemporaryDirectory()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = ["-l", "-i", "-c", "exec \(words.joined(separator: " "))"]
    process.currentDirectoryURL = URL(fileURLWithPath: cwd)
    // The app's environment with the followed proxy, as every child gets.
    process.environment = AppEnvironment.current()
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    // A child that died before reading must not take the app down with SIGPIPE.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    let state = ProbeState()
    defer {
      output.fileHandleForReading.readabilityHandler = nil
      if process.isRunning { process.terminate() }
    }
    return try await withCheckedThrowingContinuation { continuation in
      state.start(continuation)
      output.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty {
          handle.readabilityHandler = nil
        } else {
          state.received(data)
        }
      }
      process.terminationHandler = { child in
        let code = child.terminationStatus
        state.finish(
          .failure(
            code == exitCommandNotFound && child.terminationReason == .exit
              ? CodexProbeError(.notInstalled, "codex was not found on PATH in a login shell")
              : CodexProbeError(.probeFailed, "codex exited before answering (code \(code))")))
      }
      do {
        try process.run()
      } catch {
        state.finish(.failure(CodexProbeError(.probeFailed, "could not start \(shell): \(error.localizedDescription)")))
        return
      }
      try? input.fileHandleForWriting.write(contentsOf: Data(requests(cwd: cwd).utf8))
      Task {
        try? await Task.sleep(for: timeout)
        state.finish(.failure(CodexProbeError(.probeFailed, "codex did not answer hooks/list in time")))
      }
    }
  }
}

/// The probe's one answer, from whichever of stdout, the child's exit or the timeout comes first.
private final class ProbeState: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<JSONObject, any Error>?
  private var buffer = Data()

  func start(_ continuation: CheckedContinuation<JSONObject, any Error>) {
    lock.withLock { self.continuation = continuation }
  }

  func received(_ data: Data) {
    let answer: Result<OrderedJSON?, CodexProbeError>? = lock.withLock {
      buffer.append(data)
      while let newline = buffer.firstIndex(of: 0x0A) {
        let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex...newline)
        if let answer = CodexHookProbe.listAnswer(line) { return answer }
      }
      return nil
    }
    switch answer {
    case .success(let result)?: finish(.success(HookSettings.sessionFlagHashes(result)))
    case .failure(let error)?: finish(.failure(error))
    case nil: break
    }
  }

  func finish(_ result: Result<JSONObject, any Error>) {
    let waiting = lock.withLock {
      defer { continuation = nil }
      return continuation
    }
    waiting?.resume(with: result)
  }
}

/// Per app run: a successful preparation is kept for good (the hashes only depend on our hook definitions), a failed
/// one for `negativeTtlMs`, so a missing or broken Codex costs one probe, not one per launch. Concurrent callers share
/// the probe in flight (`CodexConfigCache`).
@MainActor
final class CodexConfigCache {
  private let prepare: @MainActor () async -> CodexHookPreparation
  private let negativeTtlMs: Double
  private let now: () -> Double
  private var entry: (result: CodexHookPreparation, at: Double)?
  private var inFlight: Task<CodexHookPreparation, Never>?

  init(
    negativeTtlMs: Double = CodexHookProbe.negativeCacheMs, now: @escaping () -> Double,
    prepare: @escaping @MainActor () async -> CodexHookPreparation
  ) {
    self.prepare = prepare
    self.negativeTtlMs = negativeTtlMs
    self.now = now
  }

  func get() async -> CodexHookPreparation {
    if let entry, case .ready = entry.result { return entry.result }
    if let entry, now() - entry.at < negativeTtlMs { return entry.result }
    if let inFlight { return await inFlight.value }
    let task = Task { await prepare() }
    inFlight = task
    let result = await task.value
    entry = (result, now())
    inFlight = nil
    return result
  }

  /// Forget a cached failure (the user just installed Codex).
  func invalidate() { entry = nil }
}
