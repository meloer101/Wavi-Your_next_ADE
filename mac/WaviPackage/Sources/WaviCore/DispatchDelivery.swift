// Putting a message into a session without typing into its terminal (src/main/dispatch/deliver.ts, PRD F21, §6.14):
// Claude's cross-session inbox socket, `codex queue`, or Wavi's Pi extension, which hands it to `pi.sendUserMessage`.
// Every other CLI has no such channel: the window types the message only when nobody is typing, or offers 送进去.
import Foundation
import Synchronization
import WaviKit

public enum DispatchDelivery {
  /// Newline-delimited JSON to Claude's inbox socket: the auth line, then the message (measured on Claude Code
  /// 2.1.306: an idle session starts a turn). True once the bytes are written and the connection was not reset
  /// within 300 ms (a refused auth closes it at once); false on any error or after `timeout`.
  public static func writeClaudeInbox(_ inbox: ClaudeInbox, text: String, timeout: Duration = .seconds(3)) async
    -> Bool
  {
    let lines =
      OrderedJSON.object(JSONObject([("type", .string("auth")), ("token", .string(inbox.token))])).stringify() + "\n"
      + OrderedJSON.object(
        JSONObject([
          ("type", .string("user")),
          ("message", .object(JSONObject([("role", .string("user")), ("content", .string(text))]))),
        ])
      ).stringify() + "\n"
    let socketPath = inbox.socket
    return await Task.detached {
      let deadline = ContinuousClock.now + timeout
      return deliverOverSocket(path: socketPath, bytes: Array(lines.utf8), deadline: deadline)
    }.value
  }

  private static func deliverOverSocket(path: String, bytes: [UInt8], deadline: ContinuousClock.Instant) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      buffer.copyBytes(from: pathBytes)
      buffer[pathBytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { return false }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    var written = 0
    while written < bytes.count {
      let n = bytes[written...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
      if n > 0 {
        written += n
      } else if n < 0 && errno == EAGAIN {
        guard wait(fd, events: Int16(POLLOUT), until: deadline) else { return false }
      } else {
        return false
      }
    }
    // A refused auth closes the connection at once; give it a moment to say so before calling it delivered.
    let settle = min(ContinuousClock.now + .milliseconds(300), deadline)
    var buffer = [UInt8](repeating: 0, count: 4096)
    while wait(fd, events: Int16(POLLIN), until: settle) {
      let n = read(fd, &buffer, buffer.count)
      if n < 0 && errno != EAGAIN { return false }
      // A clean close (n == 0) is not an error: the bytes went in.
      if n == 0 { return true }
    }
    // The overall timeout came before the 300 ms were up: not known to be delivered.
    return settle < deadline
  }

  /// Whether `fd` became ready for `events` (or hung up / failed) before `deadline`.
  private static func wait(_ fd: Int32, events: Int16, until deadline: ContinuousClock.Instant) -> Bool {
    let left = ContinuousClock.now.duration(to: deadline)
    guard left > .zero else { return false }
    var poller = pollfd(fd: fd, events: events, revents: 0)
    let ms = Int32(min(left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000, 60_000))
    return poll(&poller, 1, max(ms, 1)) > 0
  }

  /// `codex queue --thread <id> --message <text>` with the codex the user's login shell finds, PATH set to it.
  public static func codexQueue(
    codex: String, path: String, threadId: String, text: String, timeout: Duration = .seconds(20)
  ) async -> Bool {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = path
    let result = await ProcessRun.run(
      executable: codex, arguments: ["queue", "--thread", threadId, "--message", text], environment: env,
      timeout: timeout)
    return result == 0
  }
}

/// Runs a program to its end with stdio discarded; its exit status, or nil when it could not start or was killed at
/// `timeout` (`execFile`'s `timeout`: SIGTERM).
enum ProcessRun {
  static func run(executable: String, arguments: [String], environment: [String: String], timeout: Duration) async
    -> Int32?
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let run = Running(process)
    return await withCheckedContinuation { resume in
      process.terminationHandler = { done in
        let timedOut = run.killed.withLock { $0 }
        resume.resume(returning: timedOut || done.terminationReason != .exit ? nil : done.terminationStatus)
      }
      do {
        try process.run()
      } catch {
        process.terminationHandler = nil
        resume.resume(returning: nil)
        return
      }
      Task {
        try? await Task.sleep(for: timeout)
        if run.process.isRunning {
          run.killed.withLock { $0 = true }
          run.process.terminate()
        }
      }
    }
  }

  /// The process and whether the timeout stopped it, shared with its termination handler and the timer.
  private final class Running: @unchecked Sendable {
    let process: Process
    let killed = Mutex(false)
    init(_ process: Process) { self.process = process }
  }
}

/// Messages for Pi sessions (§6.14 v1.104), handed to Wavi's extension when it asks over the hook socket
/// (`WaviMessages`, about once a second). A session whose extension has not asked within 5 s has no channel.
public final class PiInbox: Sendable {
  static let listeningMs = 5_000.0

  private let now: @Sendable () -> Double
  private let waiting = Mutex([String: (messages: [String], askedAt: Double)]())

  public init(now: @escaping @Sendable () -> Double = WallClock.milliseconds) { self.now = now }

  public func put(_ sessionId: String, text: String) -> Bool {
    let at = now()
    return waiting.withLock { waiting in
      guard var entry = waiting[sessionId], at - entry.askedAt <= Self.listeningMs else { return false }
      entry.messages.append(text)
      waiting[sessionId] = entry
      return true
    }
  }

  /// The extension asked: what waits for it, once.
  public func take(_ sessionId: String) -> [String] {
    let at = now()
    return waiting.withLock { waiting in
      let messages = waiting[sessionId]?.messages ?? []
      waiting[sessionId] = ([], at)
      return messages
    }
  }
}
