// One serve-sim helper per simulator (PRD F17 · iOS 模拟器), the port of src/main/simulator/helper.ts: the CLI in the
// foreground (`--no-preview`), bound to 127.0.0.1 on a free port, run by the user's Node.js 20 or later from the login
// shell's PATH (SimNodeLookup; the native app bundles no Node). `ELECTRON_RUN_AS_NODE=1` stays in its environment as in
// the TS (plain node ignores it, an Electron binary needs it). It prints one JSON line with its
// stream and input URLs. The helper leads a session and process group of its own (Node's `detached: true`), and its
// stdin is a pipe from this process: when the app dies without stopping it, the pipe closes and the helper ends itself.
import Darwin
import Foundation
import WaviKit

/// How a helper is run: which binary runs serve-sim's JavaScript, where the CLI is, and in which environment.
public struct SimHelperRuntime: Sendable {
  /// A binary that runs JavaScript as Node with ELECTRON_RUN_AS_NODE=1 (an Electron app's binary, or plain node).
  public var execPath: String
  /// serve-sim's dist/serve-sim.js (`SimHelperLaunch.cliPath`).
  public var cliPath: String
  public var env: [String: String]

  public init(execPath: String, cliPath: String, env: [String: String]) {
    self.execPath = execPath
    self.cliPath = cliPath
    self.env = env
  }

  var childEnv: [String: String] { env.merging(["ELECTRON_RUN_AS_NODE": "1"]) { $1 } }
}

/// Finds the Node.js that runs serve-sim: `node` on the login shell's PATH (the lookup agents use), version 20 or later.
public struct SimNodeLookup: Sendable {
  public var environment: [String: String]
  /// The login shell's PATH (nil: none printed; the app's own PATH is used then).
  public var loginPath: @Sendable () async -> String?

  /// `loginPath` defaults to the process's one login-shell probe (`LoginPath.once`), shared with the agents' lookup.
  public init(
    environment: [String: String] = AppEnvironment.current(),
    loginPath: (@Sendable () async -> String?)? = nil
  ) {
    self.environment = environment
    self.loginPath = loginPath ?? { await LoginPath.once(environment: environment) }
  }

  /// How serve-sim at `cliPath` is run, or nil when there is no `node` on the PATH, its version does not read, or it
  /// is older than 20. The helper gets the login PATH too, so what serve-sim starts finds the same tools.
  public func runtime(cliPath: String) async -> SimHelperRuntime? {
    let path = await loginPath() ?? environment["PATH"] ?? ""
    guard let node = AgentsInstalled.executableOnPath(path, "node") else { return nil }
    var env = environment
    env["PATH"] = path
    let ran = await ProcessRunner.run(
      node, ["--version"],
      RunOptions(cwd: AgentsInstalled.home(environment), env: env, timeoutMs: 5_000, lang: .en))
    guard ran.code == 0, let major = SimNode.majorVersion(ran.stdout), major >= SimNode.minimumMajor else {
      return nil
    }
    return SimHelperRuntime(execPath: node, cliPath: cliPath, env: env)
  }
}

/// A start that cannot go on, with the failure the view shows (no usable Node.js).
public struct SimulatorStartFailure: Error, Sendable, Equatable {
  public var failure: SimulatorFailure

  public init(_ failure: SimulatorFailure) { self.failure = failure }
}

/// A running helper as the device session sees it (tests give fakes).
public protocol SimHelperHandle: AnyObject, Sendable {
  var endpoints: HelperEndpoints { get }
  /// False when serve-sim found a server already streaming this device and handed us its URLs: never stopped here.
  var owned: Bool { get }
  /// Returns when the helper process has exited.
  func waitExit() async
  /// SIGTERM, then SIGKILL after a grace period; returns once it exited. A server this app does not own is left alone.
  func stop() async
}

public final class SimHelper: SimHelperHandle, @unchecked Sendable {
  static let startTimeoutMs = 30_000
  static let stopGraceMs = 3_000

  public let endpoints: HelperEndpoints
  public let owned: Bool
  private let child: HelperChild
  private let lock = NSLock()
  private var stopping = false

  private init(child: HelperChild, endpoints: HelperEndpoints, owned: Bool) {
    self.child = child
    self.endpoints = endpoints
    self.owned = owned
  }

  /// Starts the helper for `udid` and returns once it printed its endpoints. `port` is the port to ask for (a free
  /// one when nil). Throws when it exits, prints no endpoints or is not up within 30 s (its group is then killed).
  public static func start(
    _ runtime: SimHelperRuntime, udid: String, port: Int? = nil, log: @escaping @Sendable (String) -> Void = { _ in }
  ) async throws -> SimHelper {
    let port = try port ?? freePort()
    let child = HelperChild(udid: udid, log: log)
    let endpoints = try await child.start(
      runtime.execPath, SimHelperLaunch.startArgs(cliPath: runtime.cliPath, udid: udid, port: port),
      env: runtime.childEnv)
    return SimHelper(child: child, endpoints: endpoints, owned: endpoints.port == port)
  }

  public func waitExit() async { await child.waitExit() }

  public func stop() async {
    let skip = lock.withLock {
      defer { stopping = true }
      return !owned || stopping
    }
    if skip || child.hasExited { return await child.waitExit() }
    child.signal(SIGTERM)
    let killer = Task {
      try await Task.sleep(for: .milliseconds(Self.stopGraceMs))
      child.signal(SIGKILL)
    }
    await child.waitExit()
    killer.cancel()
  }

  /// `serve-sim repair-input -d <udid>`: resets Device Hub's input flag and restarts backboardd (closes running apps).
  /// False when it failed or ran past a minute.
  public static func repairInput(_ runtime: SimHelperRuntime, udid: String) async -> Bool {
    let ran = await ProcessRunner.run(
      runtime.execPath, SimHelperLaunch.repairArgs(cliPath: runtime.cliPath, udid: udid),
      RunOptions(cwd: FileManager.default.currentDirectoryPath, env: runtime.childEnv, timeoutMs: 60_000, lang: .en))
    return ran.code == 0
  }

  /// A port on 127.0.0.1 nothing listens on right now (bound to port 0, then released).
  static func freePort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw SimulatorError("no free port") }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        bind(fd, sa, length) == 0 && getsockname(fd, sa, &length) == 0
      }
    }
    let port = Int(UInt16(bigEndian: address.sin_port))
    guard bound, port > 0 else { throw SimulatorError("no free port") }
    return port
  }
}

/// The helper process: its output read on a serial queue, its exit awaited on a thread of its own.
private final class HelperChild: @unchecked Sendable {
  private let udid: String
  private let log: @Sendable (String) -> Void
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "app.wavi.simulator-helper")
  private var pid: pid_t = 0
  /// waitpid returned: the pid (and its group id) may belong to another process now, so nothing is signalled after.
  private var reaped = false
  /// It exited (seen before the reap): `signal` sends nothing from then on.
  private var exited = false
  private var exitCode: Int32?
  private var exitWaiters: [CheckedContinuation<Void, Never>] = []
  /// The app's end of the helper's stdin, held open for the helper's life.
  private var stdinFd: Int32 = -1
  private var stdoutClosed = false
  private var out = ""
  private var stderr = ""
  private var outDecoder = UTF8Chunks()
  private var errDecoder = UTF8Chunks()
  private var readers: [DispatchSourceRead] = []
  private var startWaiter: CheckedContinuation<HelperEndpoints, any Error>?
  private var startDone = false
  private var timer: DispatchSourceTimer?

  init(udid: String, log: @escaping @Sendable (String) -> Void) {
    self.udid = udid
    self.log = log
  }

  var hasExited: Bool {
    lock.lock()
    defer { lock.unlock() }
    return reaped
  }

  func start(_ program: String, _ args: [String], env: [String: String]) async throws -> HelperEndpoints {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      startWaiter = continuation
      lock.unlock()
      spawn(program, args, env: env)
    }
  }

  func waitExit() async {
    await withCheckedContinuation { continuation in
      lock.lock()
      if reaped {
        lock.unlock()
        continuation.resume()
      } else {
        exitWaiters.append(continuation)
        lock.unlock()
      }
    }
  }

  /// Signals the helper's whole process group (it leads one), falling back to the process alone; nothing once reaped.
  func signal(_ signal: Int32) {
    lock.lock()
    defer { lock.unlock() }
    guard pid > 0, !exited else { return }
    if kill(-pid, signal) != 0 { kill(pid, signal) }
  }

  private func spawn(_ program: String, _ args: [String], env: [String: String]) {
    let cwd = FileManager.default.currentDirectoryPath
    guard let path = ProcessRunner.resolve(program, path: env["PATH"], cwd: cwd) else {
      return finishStart(.failure(SimulatorError("spawn \(program) ENOENT")))
    }
    var inPipe: [Int32] = [-1, -1]
    var outPipe: [Int32] = [-1, -1]
    var errPipe: [Int32] = [-1, -1]
    guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
      for fd in inPipe + outPipe + errPipe where fd >= 0 { close(fd) }
      return finishStart(.failure(SimulatorError("spawn \(program) \(String(cString: strerror(errno)))")))
    }
    // The app's ends never reach another program it starts.
    for fd in [inPipe[1], outPipe[0], errPipe[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = sigset_t()
    sigfillset(&defaults)
    var empty = sigset_t()
    sigemptyset(&empty)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &empty)
    // A session (and so a process group) of its own, so a stop or a start timeout ends whatever the CLI started too.
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSID))
    let argv = ([program] + args).map { strdup($0) } + [nil]
    let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in argv + envp { free(pointer) }
    }
    var spawned: pid_t = 0
    let status = posix_spawn(&spawned, path, &actions, &attributes, argv, envp)
    close(inPipe[0])
    close(outPipe[1])
    close(errPipe[1])
    guard status == 0 else {
      for fd in [inPipe[1], outPipe[0], errPipe[0]] { close(fd) }
      let code = status == ENOENT || status == ENOTDIR ? "ENOENT" : String(cString: strerror(status))
      return finishStart(.failure(SimulatorError("spawn \(program) \(code)")))
    }
    // A helper that exits without reading must not take the app down with SIGPIPE.
    _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(SimHelper.startTimeoutMs))
    timer.setEventHandler { [self] in
      if startPending { killAndFail("serve-sim did not start in time") }
    }
    let sources = [read(outPipe[0], isStdout: true), read(errPipe[0], isStdout: false)]
    lock.lock()
    pid = spawned
    stdinFd = inPipe[1]
    readers = sources
    self.timer = timer
    lock.unlock()
    timer.resume()
    for source in sources { source.resume() }
    let child = spawned
    Thread.detachNewThread { [self] in
      // Marked before the reap: `signal` holds the lock while it signals, so it never reaches a reused pid. Without this
      // step, between waitpid returning (the pid is free for the system to hand out again) and `reaped` being set,
      // `signal` could kill whatever process got the pid next. No regression test: the window is a race.
      var info = siginfo_t()
      while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
      lock.lock()
      exited = true
      lock.unlock()
      var status: Int32 = 0
      while waitpid(child, &status, 0) < 0 && errno == EINTR {}
      lock.lock()
      reaped = true
      exitCode = status & 0x7F == 0 ? (status >> 8) & 0xFF : nil
      let waiters = exitWaiters
      exitWaiters = []
      if stdinFd >= 0 { close(stdinFd) }
      stdinFd = -1
      lock.unlock()
      for waiter in waiters { waiter.resume() }
      // An exit before the endpoints fails the start once its output is read (or a second later, when something it
      // left behind holds stdout open).
      queue.async { [self] in failIfExitedEarly(force: false) }
      queue.asyncAfter(deadline: .now() + 1) { [self] in failIfExitedEarly(force: true) }
    }
  }

  private var startPending: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !startDone
  }

  /// On the queue.
  private func failIfExitedEarly(force: Bool) {
    lock.lock()
    let ready = reaped && !startDone && (force || stdoutClosed)
    let code = exitCode
    let lastLine = stderr.jsTrimmed.components(separatedBy: "\n").last ?? ""
    lock.unlock()
    if ready {
      finishStart(.failure(SimulatorError("serve-sim exited (\(code.map(String.init) ?? "signal")): \(lastLine)")))
    }
  }

  private func killAndFail(_ message: String) {
    signal(SIGKILL)
    finishStart(.failure(SimulatorError(message)))
  }

  private func finishStart(_ result: Result<HelperEndpoints, any Error>) {
    lock.lock()
    guard !startDone else { return lock.unlock() }
    startDone = true
    let waiter = startWaiter
    startWaiter = nil
    // Startup is over: later output is neither parsed nor kept.
    out = ""
    let timer = self.timer
    lock.unlock()
    timer?.cancel()
    waiter?.resume(with: result)
  }

  /// A read source on the queue for `fd` (non-blocking); cancelled at end of file, closing `fd`. Output keeps being
  /// read after startup so a chatty helper never blocks on a full pipe.
  private func read(_ fd: Int32, isStdout: Bool) -> DispatchSourceRead {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    source.setEventHandler { [self] in
      while true {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
          if isStdout { stdoutChunk(buffer[0..<count]) } else { stderrChunk(buffer[0..<count]) }
          continue
        }
        if count < 0 && errno == EINTR { continue }
        if count < 0 && errno == EAGAIN { return }
        source.cancel()
        return
      }
    }
    source.setCancelHandler { [self] in
      close(fd)
      if isStdout {
        lock.lock()
        stdoutClosed = true
        lock.unlock()
        failIfExitedEarly(force: false)
      }
    }
    return source
  }

  private func stdoutChunk(_ bytes: ArraySlice<UInt8>) {
    lock.lock()
    let text = outDecoder.decode(bytes)
    guard !startDone else { return lock.unlock() }
    out += text
    let all = out
    lock.unlock()
    for line in all.components(separatedBy: "\n") {
      if let endpoints = SimHelperLaunch.parseHelperLine(line.jsTrimmed, udid: udid) {
        return finishStart(.success(endpoints))
      }
    }
    if all.utf16.count > 64 * 1024 { killAndFail("serve-sim printed no endpoints") }
  }

  private func stderrChunk(_ bytes: ArraySlice<UInt8>) {
    lock.lock()
    let chunk = errDecoder.decode(bytes)
    stderr = (stderr + chunk).jsSliceFromEnd(2000)
    lock.unlock()
    for line in chunk.components(separatedBy: "\n") where !line.jsTrimmed.isEmpty && !line.contains("codesign_util") {
      log(line.jsTrimmed)
    }
  }
}
