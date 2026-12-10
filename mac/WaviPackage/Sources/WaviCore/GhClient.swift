// The user's own `gh` as the app runs it (PRD F16, PRD §6.21): the gh half of src/main/pull-requests.ts — where gh is
// (the login shell's PATH, as the agents'), whether it is logged in and to which hosts, its environment, two processes
// at a time, and the pause after GitHub's rate limit that every gh call honours. Wavi stores no token: gh holds the login.
import Darwin
import Foundation
import WaviKit

public actor GhClient {
  /// The app's environment (where `TR_GH`, `HOME` and the PATH without a login shell come from).
  public nonisolated let environment: [String: String]
  /// What the app gives terminals (`buildPtyEnv` of `environment`): gh starts from it, as in the TS.
  public nonisolated let ptyEnvironment: [String: String]
  public nonisolated let lang: Lang
  private let loginPath: @Sendable () async -> String?
  private let now: @Sendable () -> Double
  private let onState: @Sendable (GhState) -> Void

  public private(set) var state: GhState = .checking
  /// The hosts `gh auth status` says it is logged in to, lower case: a GitHub Enterprise host is on GitHub only while gh
  /// knows it.
  public private(set) var hosts: Set<String> = []
  private var bin: String?
  private var checkedAt: Double = 0
  private var probe: Task<GhState, Never>?
  /// Every gh call waits until then (GitHub said "rate limit"); epoch ms.
  public private(set) var pausedUntil: Double = 0
  private var slots = PullRequestRules.ghConcurrency
  private var queue: [CheckedContinuation<Void, Never>] = []

  /// `loginPath`: the login shell's PATH (nil: none), by default read once per process (`LoginPath.once`); `onState`: a changed GhState (the windows' gh-changed message).
  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment, ptyEnvironment: [String: String]? = nil,
    lang: Lang, loginPath: @escaping @Sendable () async -> String? = { await LoginPath.once() },
    now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 },
    onState: @escaping @Sendable (GhState) -> Void = { _ in }
  ) {
    self.environment = environment
    self.ptyEnvironment = ptyEnvironment ?? environment
    self.lang = lang
    self.loginPath = loginPath
    self.now = now
    self.onState = onState
  }

  /// `searchPath` of run.ts: the login shell's PATH with Homebrew's and the system's after it.
  public nonisolated func searchPath() async -> String {
    GitRun.searchPath(loginPath: await loginPath(), environment: environment)
  }

  /// The executable `name` in the first absolute directory of `path` that has it (`executableOnPath`).
  static func executableOnPath(_ path: String, _ name: String) -> String? {
    for dir in path.jsSplit(":") where dir.hasPrefix("/") {
      let candidate = dir.hasSuffix("/") ? dir + name : "\(dir)/\(name)"
      if access(candidate, X_OK) == 0, FileSystem.isFile(candidate) { return candidate }
    }
    return nil
  }

  /// Runs gh (at most two at once); code -1 "gh not found" before detect found it. `cwd` defaults to the home folder.
  public func run(
    _ args: [String], cwd: String? = nil, tail: Int? = nil, timeoutMs: Int = PullRequestRules.ghTimeoutMs,
    input: String? = nil
  ) async -> Ran {
    guard let bin else { return Ran(code: -1, stdout: "", stderr: "gh not found") }
    if slots == 0 {
      await withCheckedContinuation { queue.append($0) }
    } else {
      slots -= 1
    }
    let env = PullRequestRules.ghEnv(base: ptyEnvironment, searchPath: await searchPath())
    let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    let ran = await ProcessRunner.run(
      bin, args,
      RunOptions(cwd: cwd ?? home, env: env, timeoutMs: timeoutMs, tail: tail, input: input, lang: lang))
    if queue.isEmpty { slots += 1 } else { queue.removeFirst().resume() }
    return ran
  }

  /// Whether gh is installed and logged in. A ready gh is not asked again unless `force`; a missing or signed-out one at
  /// most once per `ghRecheckMs`. `TR_GH=off` behaves as if gh were not installed.
  @discardableResult
  public func detect(force: Bool = false) async -> GhState {
    if let probe { return await probe.value }
    if !force && (state == .ready || (state != .checking && now() - checkedAt < Double(PullRequestRules.ghRecheckMs))) {
      return state
    }
    let task = Task { await self.probeOnce() }
    probe = task
    return await task.value
  }

  private func probeOnce() async -> GhState {
    var next: GhState
    var found: Set<String> = []
    if environment["TR_GH"] == "off" {
      bin = nil
      next = .missing
    } else {
      bin = Self.executableOnPath(await searchPath(), "gh")
      if bin == nil {
        next = .missing
      } else {
        var ran = await run(PullRequestRules.authStatusArgs(active: true), timeoutMs: PullRequestRules.authTimeoutMs)
        if ran.code != 0 && PullRequestRules.isUnknownFlag("\(ran.stdout)\n\(ran.stderr)") {
          ran = await run(PullRequestRules.authStatusArgs(active: false), timeoutMs: PullRequestRules.authTimeoutMs)
        }
        let printed = "\(ran.stdout)\n\(ran.stderr)"
        next = ran.code != 0 && PullRequests.isSignedOut(printed) ? .signedOut : .ready
        found = PullRequestRules.ghLoggedInHosts(printed)
      }
    }
    checkedAt = now()
    hosts = found
    let changed = next != state
    state = next
    probe = nil
    if changed { onState(next) }
    return next
  }

  /// `url` as a GitHub repository: github.com or a host gh is logged in to; nil for GitLab, Bitbucket and the like. A host
  /// gh did not list is asked about again once the list is `ghHostsRecheckMs` old (a login made while Wavi runs).
  public func gitHubRepo(fromUrl url: String) async -> GitHubRepo? {
    guard let repo = PullRequests.repoFromRemoteUrl(url.jsTrimmed) else { return nil }
    if repo.host == "github.com" { return repo }
    if await detect() == .ready, !hosts.contains(repo.host),
      now() - checkedAt >= Double(PullRequestRules.ghHostsRecheckMs)
    {
      await detect(force: true)
    }
    return hosts.contains(repo.host) ? repo : nil
  }

  /// A gh call hit GitHub's rate limit: every gh call waits.
  public func pauseForRateLimit() { pausedUntil = now() + Double(PullRequests.Poll.rateLimitMs) }

  /// Whether GitHub asked to wait (the pause has not ended).
  public var isPaused: Bool { pausedUntil > now() }

  nonisolated func currentTime() -> Double { now() }
}
