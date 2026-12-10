// Runs one approved repository script outside a terminal and keeps the tail of its output (PRD F4 · 合并前测试), the
// port of src/main/script-run.ts. Same login shell and `/bin/sh -e` as the Run button, so PATH matches a terminal.
// The child is its own session and process group (Node's `detached: true`): cancelling kills the script and whatever
// it started. No timeout, and stdout and stderr go through one decoder into one output, as in the TS.
import Darwin
import Foundation
import WaviKit

/// How a captured script ended.
public struct CapturedRun: Sendable, Equatable {
  /// The exit code; nil when the process was cancelled, stopped by a signal or never started.
  public var code: Int32?
  public var output: String
  public var cancelled: Bool

  public init(code: Int32?, output: String, cancelled: Bool) {
    self.code = code
    self.output = output
    self.cancelled = cancelled
  }
}

/// A started script: its end, awaited without holding up the start.
public struct CapturedScriptRun: Sendable {
  fileprivate let job: ScriptJob

  public func result() async -> CapturedRun { await job.result() }
}

/// The captured runs, one per key (`<dir>\0<script>` in RepoScriptsService).
public final class ScriptRun: @unchecked Sendable {
  /// After SIGTERM, how long the script's group has before SIGKILL.
  static let killGrace: DispatchTimeInterval = .seconds(1)

  private let lock = NSLock()
  private var jobs: [String: ScriptJob] = [:]
  /// `kill(2)` for a lone process; the tests watch it.
  private let killProcess: @Sendable (pid_t, Int32) -> Int32

  public init() { killProcess = { Darwin.kill($0, $1) } }

  init(killProcess: @escaping @Sendable (pid_t, Int32) -> Int32) { self.killProcess = killProcess }

  /// Runs `script` in `cwd`. A second start for the same `key` cancels the first. `baseEnv` is the app environment
  /// (the user's SHELL); `extraEnv` wins, which is how TR_PORT is injected.
  public func start(
    key: String, cwd: String, script: String, baseEnv: [String: String], extraEnv: [String: String] = [:]
  ) -> CapturedScriptRun {
    cancel(key)
    let env = buildPtyEnv(baseEnv, extraEnv)
    let job = ScriptJob(killProcess: killProcess) { [weak self] job in self?.finished(key, job) }
    lock.lock()
    jobs[key] = job
    lock.unlock()
    job.spawn(resolveShell(env).command, ScriptLaunch.runShellArgs(script), cwd: cwd, env: env)
    return CapturedScriptRun(job: job)
  }

  /// Stops the run for `key`, if there is one; its result has `cancelled: true`.
  public func cancel(_ key: String) {
    lock.lock()
    let job = jobs[key]
    lock.unlock()
    job?.cancel()
  }

  public func cancelAll() {
    lock.lock()
    let all = Array(jobs.values)
    lock.unlock()
    for job in all { job.cancel() }
  }

  private func finished(_ key: String, _ job: ScriptJob) {
    lock.lock()
    if jobs[key] === job { jobs[key] = nil }
    lock.unlock()
  }
}

/// One captured script: finished once it exited and both outputs closed (Node's `close`), or when it could not start
/// (Node's `error`).
private final class ScriptJob: @unchecked Sendable {
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "app.wavi.script-run")
  private let onFinish: (ScriptJob) -> Void
  private let killProcess: @Sendable (pid_t, Int32) -> Int32
  private var pid: pid_t = 0
  /// The process exited (it is reaped right after): from then on its pid may be another process's.
  private var exited = false
  private var cancelled = false
  private var output = ""
  private var decoder = UTF8Chunks()
  private var exitCode: Int32??
  private var openOutputs = 2
  private var readers: [DispatchSourceRead] = []
  private var outcome: CapturedRun?
  private var waiters: [CheckedContinuation<CapturedRun, Never>] = []

  init(killProcess: @escaping @Sendable (pid_t, Int32) -> Int32, onFinish: @escaping (ScriptJob) -> Void) {
    self.killProcess = killProcess
    self.onFinish = onFinish
  }

  func result() async -> CapturedRun {
    await withCheckedContinuation { continuation in
      lock.lock()
      if let outcome {
        lock.unlock()
        continuation.resume(returning: outcome)
      } else {
        waiters.append(continuation)
        lock.unlock()
      }
    }
  }

  func spawn(_ program: String, _ args: [String], cwd: String, env: [String: String]) {
    var outPipe: [Int32] = [-1, -1]
    var errPipe: [Int32] = [-1, -1]
    guard pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
      for fd in outPipe + errPipe where fd >= 0 { close(fd) }
      return settle(code: nil)
    }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
    posix_spawn_file_actions_addchdir(&actions, cwd)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = sigset_t()
    sigfillset(&defaults)
    var empty = sigset_t()
    sigemptyset(&empty)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &empty)
    // A session (and so a process group) of its own, as Node's `detached: true` gives with setsid().
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSID))
    let argv = ([program] + args).map { strdup($0) } + [nil]
    let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in argv + envp { free(pointer) }
    }
    var spawned: pid_t = 0
    let status = posix_spawn(&spawned, program, &actions, &attributes, argv, envp)
    close(outPipe[1])
    close(errPipe[1])
    guard status == 0 else {
      close(outPipe[0])
      close(errPipe[0])
      return settle(code: nil)
    }
    lock.lock()
    pid = spawned
    let cancelNow = cancelled
    readers = [read(outPipe[0]), read(errPipe[0])]
    let sources = readers
    lock.unlock()
    if cancelNow { signal(SIGTERM) }
    for source in sources { source.resume() }
    let child = spawned
    Thread.detachNewThread { [self] in
      // Seen exited before it is reaped, so `signal` (which holds the lock while it signals) never sends to the pid
      // after the reap.
      var info = siginfo_t()
      while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
      lock.lock()
      exited = true
      lock.unlock()
      var status: Int32 = 0
      while waitpid(child, &status, 0) < 0 && errno == EINTR {}
      // WIFEXITED / WEXITSTATUS; a signal leaves no code (Node's null).
      let code: Int32? = status & 0x7F == 0 ? (status >> 8) & 0xFF : nil
      lock.lock()
      exitCode = .some(code)
      lock.unlock()
      queue.async { [self] in finishIfDone() }
    }
  }

  /// `killGroup(child, 'SIGTERM')`, then SIGKILL after `killGrace` unless the run finished. Like the TS, the group is
  /// signalled even after the shell exited: what it left behind (holding the output open) is still in it.
  func cancel() {
    lock.lock()
    guard !cancelled else { return lock.unlock() }
    cancelled = true
    let started = pid > 0
    lock.unlock()
    guard started else { return }
    signal(SIGTERM)
    queue.asyncAfter(deadline: .now() + ScriptRun.killGrace) { [self] in
      lock.lock()
      let over = outcome != nil
      lock.unlock()
      if !over { signal(SIGKILL) }
    }
  }

  /// The group; the process alone only while it has not exited (a reaped pid may be reused).
  private func signal(_ signal: Int32) {
    lock.lock()
    defer { lock.unlock() }
    guard pid > 0 else { return }
    if killpg(pid, signal) != 0 && !exited { _ = killProcess(pid, signal) }
  }

  private func read(_ fd: Int32) -> DispatchSourceRead {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    source.setEventHandler { [self] in
      while true {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
          lock.lock()
          output = ScriptLaunch.appendOutput(output, decoder.decode(buffer[0..<count]))
          lock.unlock()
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
      lock.lock()
      openOutputs -= 1
      lock.unlock()
      finishIfDone()
    }
    return source
  }

  /// On the queue: once the process was reaped and both outputs reached their end.
  private func finishIfDone() {
    lock.lock()
    guard outcome == nil, openOutputs == 0, let code = exitCode else { return lock.unlock() }
    lock.unlock()
    settle(code: code)
  }

  private func settle(code: Int32?) {
    lock.lock()
    guard outcome == nil else { return lock.unlock() }
    output = ScriptLaunch.appendOutput(output, decoder.end())
    let result = CapturedRun(code: cancelled ? nil : code, output: output, cancelled: cancelled)
    outcome = result
    let waiting = waiters
    waiters = []
    lock.unlock()
    onFinish(self)
    for waiter in waiting { waiter.resume(returning: result) }
  }
}
