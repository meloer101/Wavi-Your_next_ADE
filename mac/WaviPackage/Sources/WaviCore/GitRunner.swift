// git as the app runs it: the process half of src/main/git/run.ts (`runGit`, `gitText`, `git`, `gitOut`, `refExists`,
// `pushEnv`, PRD §6.21). Every call gets `GitRun.gitEnv` (English, never a credential prompt, the app's PATH); the
// modules on top pass what is their own (a longer timeout for a push, an editor that never opens).
import Foundation
import WaviKit

/// A git command that exited with a code its caller does not accept (`gitText`'s rejection).
public struct GitCommandError: Error, Sendable, Equatable, CustomStringConvertible {
  public var message: String
  public var description: String { message }
}

public struct GitRunner: Sendable {
  /// The language of the runner's own texts (a stopped command).
  public var lang: Lang
  /// The app's environment, which every process starts from.
  public var environment: [String: String]

  public init(lang: Lang, environment: [String: String] = ProcessInfo.processInfo.environment) {
    self.lang = lang
    self.environment = environment
  }

  /// Runs git in `cwd`; never throws. `cancellable: false` for a clean-up that must run to its end even in a cancelled
  /// task (`rebase --abort`).
  public func runGit(
    _ cwd: String, _ args: [String], timeoutMs: Int = gitTimeoutMs, env: [String: String] = [:], input: String? = nil,
    maxStdout: Int? = nil, cancellable: Bool = true
  ) async -> Ran {
    await ProcessRunner.run(
      "git", args,
      RunOptions(
        cwd: cwd, env: GitRun.gitEnv(base: environment, extra: env), timeoutMs: timeoutMs, maxStdout: maxStdout,
        input: input, lang: lang, cancellable: cancellable))
  }

  /// stdout of git, or a `GitCommandError` when its exit code is not in `ok`. `message` words the error (default: the
  /// last lines git printed).
  public func gitText(
    _ cwd: String, _ args: [String], ok: [Int32] = [0], message: ((Ran) -> String)? = nil,
    timeoutMs: Int = gitTimeoutMs, env: [String: String] = [:], input: String? = nil, maxStdout: Int? = nil,
    cancellable: Bool = true
  ) async throws -> String {
    let ran = await runGit(
      cwd, args, timeoutMs: timeoutMs, env: env, input: input, maxStdout: maxStdout, cancellable: cancellable)
    if ok.contains(ran.code) { return ran.stdout }
    let text = message?(ran) ?? GitRun.lastLines(ran.stderr.isEmpty ? ran.stdout : ran.stderr)
    throw GitCommandError(message: text.isEmpty ? "git exited with \(ran.code)" : text)
  }

  /// git without optional locks (an agent may be writing in the same worktree; status would refresh the index); never
  /// throws. `env` wins over the lock setting.
  public func git(
    _ cwd: String, _ args: [String], timeoutMs: Int = gitTimeoutMs, env: [String: String] = [:], input: String? = nil,
    maxStdout: Int? = nil, cancellable: Bool = true
  ) async -> Ran {
    await runGit(
      cwd, args, timeoutMs: timeoutMs, env: noOptionalLocks.merging(env) { _, new in new }, input: input,
      maxStdout: maxStdout, cancellable: cancellable)
  }

  /// stdout of `git` (no optional locks), "" when it failed.
  public func gitOut(_ cwd: String, _ args: [String]) async -> String {
    let ran = await git(cwd, args)
    return ran.code == 0 ? ran.stdout : ""
  }

  /// Whether `ref` names a commit.
  public func refExists(_ cwd: String, _ ref: String) async -> Bool {
    await git(cwd, ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"]).code == 0
  }

  /// The environment a fetch or push in `cwd` needs on top of gitEnv: ssh that never prompts.
  public func pushEnv(_ cwd: String) async -> [String: String] {
    let core = (await gitOut(cwd, ["config", "--get", "core.sshCommand"])).jsTrimmed
    guard let ssh = GitRun.sshCommand(environment: environment, coreSshCommand: core) else { return [:] }
    return ["GIT_SSH_COMMAND": ssh]
  }
}
