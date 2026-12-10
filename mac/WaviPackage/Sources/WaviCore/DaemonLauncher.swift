// Finds, adopts or launches a profile's pty daemon (src/main/pty/daemon-client.ts `openDaemon`). Adopt-if-alive: a
// daemon answering on the socket is reused with all its sessions; only a socket that provably has nobody behind it
// (ENOENT / ECONNREFUSED) leads to launching a new one.
//
// Not ported yet: retiring a daemon whose app is gone (`retireIfOrphaned`; this daemon execs no helper of its own, so
// it reports nothing that can go missing) and retiring daemons of other protocol versions (there is only v1).
import Darwin
import Foundation
import WaviKit

public enum DaemonLauncher {
  static let launchTimeout: Duration = .seconds(5)
  static let pollInterval: Duration = .milliseconds(25)
  static let logRotateBytes = 5 * 1024 * 1024

  /// Connects to the daemon at `location`, starting `executable` there when nobody serves the socket.
  @MainActor
  public static func open(
    _ location: DaemonLocation, executable: String, log: (String) -> Void = { print("[pty]", $0) }
  ) async throws -> DaemonConnection {
    try DaemonLocation.ensurePrivateDir(location.dir)
    let socketDir = (location.socketPath as NSString).deletingLastPathComponent
    if socketDir != location.dir { try DaemonLocation.ensurePrivateDir(socketDir) }
    let token = try DaemonLocation.readOrCreateToken(dir: location.dir)

    do {
      let connection = try DaemonConnection.connect(to: location.socketPath)
      let welcome = try await connection.handshake(token: token)
      log("adopted pty daemon \(welcome.pid) (\(welcome.sessions.count) sessions)")
      return connection
    } catch DaemonError.nobodyThere {
      // A leftover of a daemon that crashed; the daemon removes it itself too.
      unlink(location.socketPath)
    }

    let started = ContinuousClock.now
    try launch(location, executable: executable)
    var lastError: any Error = DaemonError.didNotStart("no socket yet")
    while ContinuousClock.now - started < launchTimeout {
      try await Task.sleep(for: pollInterval)
      do {
        let connection = try DaemonConnection.connect(to: location.socketPath)
        let welcome = try await connection.handshake(token: token)
        log("started pty daemon \(welcome.pid) in \(ContinuousClock.now - started)")
        return connection
      } catch DaemonError.nobodyThere(let code) {
        lastError = DaemonError.nobodyThere(code)
      }
    }
    throw DaemonError.didNotStart("\(lastError)")
  }

  /// Starts the daemon as an orphan in a session of its own: a shell starts it in the background and exits, so its
  /// parent is launchd from the start and nothing that stops the app's process tree reaches it (`spawnOrphan`). Its
  /// environment is the app's (`AppEnvironment.current()`, with the followed system proxy), the base of any child it
  /// starts without one from the app.
  static func launch(
    _ location: DaemonLocation, executable: String, environment: [String: String] = AppEnvironment.current()
  ) throws {
    let logPath = (location.dir as NSString).appendingPathComponent(DaemonLocation.logFile)
    if let size = (try? FileManager.default.attributesOfItem(atPath: logPath))?[.size] as? Int, size > logRotateBytes {
      _ = rename(logPath, logPath + ".1")
    }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    // A deleted worktree must never be the daemon's working directory.
    posix_spawn_file_actions_addchdir(&actions, location.dir)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

    let argv = [
      "sh", "-c", #""$0" "$@" &"#, executable, "--dir", location.dir, "--socket", location.socketPath,
    ]
    var pid: pid_t = 0
    let result = withCStrings(argv) { args in
      withCStrings(environment.map { "\($0.key)=\($0.value)" }) { envp in
        posix_spawn(&pid, "/bin/sh", &actions, &attributes, args, envp)
      }
    }
    guard result == 0 else { throw DaemonError.didNotStart("posix_spawn: \(String(cString: strerror(result)))") }
    // The shell exits as soon as it has started the daemon; reap it.
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
  }

  private static func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
    var pointers = strings.map { strdup($0) }
    pointers.append(nil)
    defer { for pointer in pointers { free(pointer) } }
    return body(pointers)
  }
}
