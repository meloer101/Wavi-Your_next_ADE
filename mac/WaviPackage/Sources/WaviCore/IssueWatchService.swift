// 自动领取 GitHub issue's entry point (PRD F26), the non-Electron part of src/main/issue-watch/index.ts: the watcher on
// `<userData>/issue-watch.json`, asked every 15 s to look (each project keeps its own interval), the GitHub calls
// through gh, and the acceptance command run in the session's worktree through the login shell, stopped after
// ACCEPT_TIMEOUT_MS. The window side (who is ready, the IPC checks) is the app's: it calls `windowReady` /
// `windowGone`, gets claimed issues through `fire` and every change through `changed`, and talks to `watcher` for the
// rest (state, saveProject, saveSettings, checkNow, report, accept, setLinked).
import Foundation
import WaviKit

public actor IssueWatchService {
  /// How often the watcher is asked to look (TICK_MS).
  public static let defaultTickInterval: Duration = .seconds(15)

  public nonisolated let watcher: IssueWatcher
  public nonisolated let github: IssueWatchGitHub
  private let tickInterval: Duration
  private var ticker: Task<Void, Never>?

  /// - Parameters:
  ///   - userData: the folder `issue-watch.json` lives in.
  ///   - searchPath: the PATH gh and git are found on and run with (the login shell's PATH plus /opt/homebrew/bin, /usr/local/bin, /usr/bin and /bin, as `searchPath` in the TS).
  ///   - environment: the app's environment; the acceptance's login shell is its SHELL unless `shell` is given.
  ///   - rootOf / workspaceOk: the workspace's project roots and folders.
  ///   - fire: hands a claimed issue to the window; false when none can take it yet.
  public init(
    userData: String,
    searchPath: @escaping @Sendable () async -> String,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: String = NSHomeDirectory(),
    shell: String? = nil,
    tickInterval: Duration = defaultTickInterval,
    acceptTimeout: Duration = .milliseconds(IssueWatch.acceptTimeoutMs),
    now: @escaping @Sendable () -> Double = WallClock.milliseconds,
    timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current },
    lang: @escaping @Sendable () -> Lang = { .zh },
    rootOf: @escaping @Sendable (String) -> String?,
    workspaceOk: @escaping @Sendable (String, String, String) -> Bool,
    fire: @escaping @Sendable (IssueWatchFire) -> Bool,
    changed: @escaping @Sendable (IssueWatchState) -> Void = { _ in },
    log: @escaping @Sendable (String) -> Void = { print("[issue-watch] \($0)") }
  ) {
    let github = IssueWatchGitHub(
      searchPath: searchPath, environment: environment, home: home, now: now, lang: lang, log: log)
    let runner = IssueWatchScriptRunner(environment: environment, shell: shell)
    let deps = IssueWatcherDeps(
      now: now, timeZone: timeZone, lang: lang, rootOf: rootOf, workspaceOk: workspaceOk,
      listIssues: { root, label in await github.listIssues(root: root, label: label) },
      viewer: { await github.viewerLogin() },
      canWrite: { repo, login in await github.canWrite(repo, login) },
      labelAt: { repo, number, label, updatedAt in
        await github.labelActorAt(repo, number: number, label: label, updatedAt: updatedAt)
      },
      claim: { repo, number in await github.claimIssue(repo, number: number) },
      issueOpen: { repo, number in await github.issueOpen(repo, number: number) },
      alreadyMerged: { record in await github.alreadyMerged(record) },
      runAcceptance: { key, cwd, script, timeout in
        await runIssueAcceptanceCommand(
          runner, key: "issue-accept:\(key)", cwd: cwd, script: script, timeout: timeout)
      },
      acceptTimeout: acceptTimeout, fire: fire, changed: changed, log: log)
    let file = IssueWatchFile(
      path: (userData as NSString).appendingPathComponent("issue-watch.json"), now: now, log: log)
    self.github = github
    self.watcher = IssueWatcher(file: file, deps: deps)
    self.tickInterval = tickInterval
  }

  /// Starts the clock. The first check that can claim runs when a window says it is ready: nothing is claimed before
  /// a window can open its session.
  public func start() {
    guard ticker == nil else { return }
    let watcher = watcher
    let interval = tickInterval
    ticker = Task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: interval) } catch { return }
        await watcher.tick()
      }
    }
  }

  public func stop() {
    ticker?.cancel()
    ticker = nil
  }

  /// The window can open sessions (its workspace is loaded); a reload says it again. It checks at once.
  public func windowReady() async {
    await watcher.windowReady()
    await watcher.tick()
  }

  /// The ready window closed or started loading again: what was handed to it is offered to the next ready one.
  public func windowGone() async {
    await watcher.windowGone()
  }
}
