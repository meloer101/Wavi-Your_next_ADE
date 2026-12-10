// A repository's `.tr/settings.toml` scripts and the worktrees' TR_PORT blocks (PRD F4 · 脚本与端口), the port of
// src/main/repo-scripts.ts below its IPC handlers: reading the file from a worktree, asking before a repository's
// scripts run for the first time (and after they change; the sheet itself is the caller's `confirm`), and handing
// approved scripts to runs. Approvals (a hash per repository) and port blocks live in `<userData>/repo-scripts.json`;
// nothing is written to the repository or to the user's agent config. Directories passed in are already resolved
// (real paths of workspace folders, what the TS's `resolveRoot(workspaceFolder(dir))` gives).
import CryptoKit
import Darwin
import Foundation
import WaviKit

/// Where a folder's settings file is and which repository approvals it shares.
public struct RepoLocation: Sendable, Equatable {
  /// The worktree's top level (where `.tr/settings.toml` is read).
  public var top: String
  /// Same for every worktree of a repository: its git common dir (the folder itself outside git).
  public var key: String

  public init(top: String, key: String) {
    self.top = top
    self.key = key
  }
}

/// What the session header and the merge sheet show about a folder's scripts (`RepoScriptsInfo` in the TS).
public struct RepoScriptsInfo: Sendable, Equatable {
  public var scripts: RepoScripts
  public var problems: [String]
  /// TR_PORT of the folder; nil when every block is taken.
  public var port: Double?
  public var approved: Bool
}

/// The answer of an approval request (`ScriptApproval` in the TS).
public enum ScriptApproval: String, Sendable {
  /// The file has no such script.
  case none
  case approved
  case declined
}

/// A script that may run outside a terminal (`CapturedScript` in the TS).
public enum CapturedScriptName: String, Sendable {
  case test
  case archive
}

/// Why `approvedScript` handed nothing out (the TS's thrown Error messages).
public struct ScriptNotRunnable: Error, Sendable, Equatable, CustomStringConvertible {
  public var message: String
  public var description: String { message }
}

public actor RepoScriptsService {
  /// `<userData>/repo-scripts.json`.
  public let path: String
  private let lang: Lang
  private let git: GitRunner
  private let environment: [String: String]
  private let exists: @Sendable (String) -> Bool
  private let log: @Sendable (String, (any Error)?) -> Void
  public nonisolated let runs = ScriptRun()
  private var data: RepoScriptsStore?
  /// Sheets already on screen, by repository + content: a second session asking at the same time waits for the first.
  private var asking: [String: Task<Bool, Never>] = [:]
  /// Cancel and the start of a run for one directory stay in order (see `run`).
  private var runQueues: [String: Task<Void, Never>] = [:]

  static let gitTimeoutMs = 5_000

  public init(
    path: String, lang: Lang, environment: [String: String] = ProcessInfo.processInfo.environment,
    exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
    log: @escaping @Sendable (String, (any Error)?) -> Void = { message, error in
      print("[repo-scripts] \(message)", error.map { "\($0)" } ?? "")
    }
  ) {
    self.path = path
    self.lang = lang
    self.environment = environment
    self.git = GitRunner(lang: lang, environment: environment)
    self.exists = exists
    self.log = log
  }

  // MARK: Reading

  /// Hash of what an approval covers (every script of the file, see `RepoScripts.approvalInput`): the hex SHA-256 of
  /// its UTF-8, as Node's `createHash('sha256').update(text).digest('hex')`.
  public static func approvalHash(_ scripts: RepoScripts) -> String {
    SHA256.hash(data: Data(scripts.approvalInput.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// Where `realDir`'s settings file is and which repository approvals it shares.
  public static func locateRepo(_ realDir: String, git: GitRunner) async -> RepoLocation {
    let out =
      (try? await git.gitText(
        realDir, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"],
        message: { $0.stderr.jsTrimmed }, timeoutMs: gitTimeoutMs, env: noOptionalLocks)) ?? ""
    let lines = out.jsSplit("\n").map(\.jsTrimmed)
    guard lines.count >= 2, !lines[0].isEmpty, !lines[1].isEmpty, NodePath.isAbsolute(lines[0]),
      NodePath.isAbsolute(lines[1])
    else { return RepoLocation(top: realDir, key: realDir) }
    let common = lines[1]
    return RepoLocation(top: lines[0], key: common.jsEnds(with: "/") ? String(common.dropLast()) : common)
  }

  /// The scripts `.tr/settings.toml` at `top` names; a missing file has none. Throws when the file is there but
  /// cannot be read (the TS's rejected `readFile`).
  public static func readRepoSettings(_ top: String, lang: Lang) throws -> RepoSettings {
    let file = top + "/" + RepoScripts.settingsFile
    var info = stat()
    guard stat(file, &info) == 0 else { return RepoSettings() }
    if info.st_mode & S_IFMT != S_IFREG { return RepoSettings(problems: [RepoScripts.notAFile(lang)]) }
    if info.st_size > Int64(RepoScripts.maxSettingsBytes) {
      return RepoSettings(problems: [RepoScripts.tooLarge(lang)])
    }
    let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: file)), as: UTF8.self)
    return RepoScripts.parseSettings(text, lang: lang)
  }

  /// Whether the worktree at `top` has a setup script (worktree-create.ts: `readRepoSettings(top).scripts.setup !==
  /// undefined`); a failing read is false.
  public static func hasSetupScript(_ top: String) async -> Bool {
    ((try? readRepoSettings(top, lang: .en))?.scripts.setup) != nil
  }

  // MARK: The store

  /// The store, read from disk the first time (a missing or broken file starts empty).
  public func store() -> RepoScriptsStore {
    if let data { return data }
    var raw: OrderedJSON?
    do {
      if let text = try AtomicFile.read(path) { raw = OrderedJSON.parse(text) }
    } catch {
      // unreadable: start empty
    }
    let loaded = RepoScriptsStore.sanitize(raw)
    data = loaded
    return loaded
  }

  /// Changes the store and writes it (`.tmp`, then a rename); the actor keeps the writes in order.
  private func update(_ change: (inout RepoScriptsStore) -> Void) {
    var next = store()
    change(&next)
    data = next
    do {
      try AtomicFile.makeParent(of: path)
      try AtomicFile.write(next.fileText, to: path)
    } catch {
      log("could not save \(path)", error)
    }
  }

  /// First port of the block for the folder `realPath` (allocating one if it has none). Nil when every block is
  /// taken: the terminal then starts without TR_PORT rather than not at all.
  public func portFor(_ realPath: String, base: Double) -> Double? {
    let current = store()
    let exists = self.exists
    guard let result = PortBlocks.allocate(current.ports, path: realPath, base: base, exists: exists) else {
      return nil
    }
    if current.ports[realPath]?.number != result.index || result.assigned.count != current.ports.count {
      update { $0.ports = result.assigned }
    }
    return PortBlocks.port(base: base, index: result.index)
  }

  public func isApproved(_ key: String, _ scripts: RepoScripts) -> Bool {
    let hash = Self.approvalHash(scripts)
    return store().hashes(key).contains { $0.jsEquals(hash) }
  }

  public func rememberApproval(_ key: String, _ scripts: RepoScripts) {
    let hash = Self.approvalHash(scripts)
    update { store in
      let approved = store.approvals[key] == nil ? nil : store.hashes(key)
      store.approvals[key] = .array(RepoScriptsStore.withApproval(approved, hash).map(OrderedJSON.string))
    }
  }

  // MARK: What the IPC handlers did

  /// `repoScriptsGet`: the folder's scripts, problems, port and whether they are approved.
  public func info(_ dir: String, portBase: Double) async throws -> RepoScriptsInfo {
    let location = await Self.locateRepo(dir, git: git)
    let settings = try Self.readRepoSettings(location.top, lang: lang)
    return RepoScriptsInfo(
      scripts: settings.scripts, problems: settings.problems, port: portFor(dir, base: portBase),
      approved: isApproved(location.key, settings.scripts))
  }

  /// `repoScriptsApprove`: asks once (through `confirm`, the sheet) before the scripts of `dir`'s repository run.
  public func approve(
    _ dir: String, _ name: ScriptName, confirm: @escaping @Sendable (ScriptApprovalPrompt) async -> Bool
  ) async throws -> ScriptApproval {
    let location = await Self.locateRepo(dir, git: git)
    let scripts = try Self.readRepoSettings(location.top, lang: lang).scripts
    if scripts[name] == nil { return .none }
    if isApproved(location.key, scripts) { return .approved }
    let id = "\(location.key)\0\(Self.approvalHash(scripts))"
    let pending: Task<Bool, Never>
    if let existing = asking[id] {
      pending = existing
    } else {
      let key = location.key
      let repoName =
        key.jsEnds(with: "/.git")
        ? String(key.dropLast(5)).jsSplit("/").last ?? "" : location.top.jsSplit("/").last ?? ""
      let prompt = scripts.approvalPrompt(repo: repoName, lang)
      pending = Task { await confirm(prompt) }
      asking[id] = pending
    }
    let approved = await pending.value
    if asking[id] == pending { asking[id] = nil }
    if !approved { return .declined }
    rememberApproval(location.key, scripts)
    return .approved
  }

  /// The approved script for a run in `realCwd`. Throws when the file has no such script or it is not approved as it
  /// is now, so nothing runs that the user has not seen.
  public func approvedScript(_ realCwd: String, _ name: ScriptName) async throws -> String {
    let location = await Self.locateRepo(realCwd, git: git)
    let scripts = try Self.readRepoSettings(location.top, lang: lang).scripts
    guard let script = scripts[name] else {
      throw ScriptNotRunnable(message: "\(RepoScripts.settingsFile) has no \(name.rawValue) script")
    }
    guard isApproved(location.key, scripts) else {
      throw ScriptNotRunnable(message: "the \(name.rawValue) script of \(RepoScripts.settingsFile) is not approved")
    }
    return script
  }

  /// One captured run per directory and script: a second run of the same script replaces the first, while the merge
  /// test and the archive script of one worktree may run side by side.
  static func jobKey(_ dir: String, _ name: CapturedScriptName) -> String { "\(dir)\0\(name.rawValue)" }

  /// `repoScriptsRun`: queues a run of the approved `name` script of `dir` and returns its end to await. The start
  /// waits for a cancel or start of the same directory queued before it, and a later `cancel` waits for this start
  /// (the TS queues at call time; here the queue order is the order the calls reach the actor, so a caller that
  /// cancels issues `run` first and awaits the returned task after). A cancel never waits for a script to end.
  public func run(_ dir: String, _ name: CapturedScriptName, portBase: Double) -> Task<CapturedRun, any Error> {
    let started = enqueue(dir) { [self] in try await startCaptured(dir, name, portBase: portBase) }
    return Task { try await started.value.result() }
  }

  /// `repoScriptsCancel`: stops the merge test of `dir` (the only script a sheet cancels); an archive script runs to
  /// its end.
  public func cancel(_ dir: String) async {
    _ = try? await enqueue(dir) { [self] in runs.cancel(Self.jobKey(dir, .test)) }.value
  }

  /// Before the app quits.
  public nonisolated func cancelAll() { runs.cancelAll() }

  private func startCaptured(_ dir: String, _ name: CapturedScriptName, portBase: Double) async throws
    -> CapturedScriptRun
  {
    let script = try await approvedScript(dir, name == .test ? .test : .archive)
    let port = portFor(dir, base: portBase)
    return runs.start(
      key: Self.jobKey(dir, name), cwd: dir, script: script, baseEnv: environment,
      extraEnv: port.map { ["TR_PORT": OrderedJSON.number($0).stringify()] } ?? [:])
  }

  private func enqueue<T: Sendable>(_ key: String, _ work: @escaping @Sendable () async throws -> T) -> Task<T, Error> {
    let previous = runQueues[key]
    let task = Task<T, any Error> {
      await previous?.value
      return try await work()
    }
    runQueues[key] = Task { _ = try? await task.value }
    return task
  }
}
