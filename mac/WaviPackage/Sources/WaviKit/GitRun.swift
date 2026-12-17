// The pure half of src/main/git/run.ts (PRD §6.21): the environment every git process gets, the arguments that pin
// what the user's git config would change about Wavi's merges, rebases, fetches and pushes, the ssh command that never
// prompts, and the texts the runner adds when it stops a command. WaviCore's GitRunner runs the processes.

/// A read-only command's time (status, rev-parse, log): longer ones (commit hooks, push, fetch) pass their own.
public let gitTimeoutMs = 15_000
/// stdout past this many UTF-16 units stops the command (code -1), unless the caller keeps only a tail.
public let maxStdoutUnits = 8 * 1024 * 1024
/// stderr keeps only its last this many UTF-16 units, besides its head (`maxStderrHeadUnits`).
public let maxStderrUnits = 8 * 1024
/// A stderr longer than its head and tail together keeps its first lines up to this many UTF-16 units too: a long
/// server message (GitHub's list of secrets) starts with the line that names the failure.
public let maxStderrHeadUnits = 2 * 1024
/// Where Homebrew and the system keep git and gh: an app started from Finder gets a minimal PATH.
public let extraPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
/// For commands that only read while an agent may be writing: never take the index lock (status would refresh it).
public let noOptionalLocks = ["GIT_OPTIONAL_LOCKS": "0"]
/// git always speaks English: the failure classes and the parsers read its words, and a gettext-built git (Homebrew's)
/// translates them under a Chinese login locale. UTF-8, so non-ASCII paths still work. gh gets it too.
public let englishLocale = ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "LANGUAGE": "en"]

public enum GitRun {
  /// The end of what a command printed, on one line (an error to show): `lastLines` of run.ts.
  public static func lastLines(_ text: String, lines: Int = 3, max: Int = 500) -> String {
    let all = JSText.trim(text).jsSplit("\n")
    // `slice(-lines)`: 0 keeps every line, as in JavaScript.
    let start = -lines < 0 ? Swift.max(0, all.count - lines) : Swift.min(-lines, all.count)
    return all[start...].joined(separator: " ").jsSlice(0, max)
  }

  /// The head a long stderr keeps: its whole lines within `maxStderrHeadUnits` (the first units of one longer line).
  public static func stderrHead(_ text: String) -> String {
    let head = text.jsSlice(0, maxStderrHeadUnits)
    guard let newline = head.utf16.lastIndex(of: 0x0A) else { return head + "\n" }
    return JSText.string(head.utf16[...newline])
  }

  /// A stderr cut in the middle: its head, a line saying something was left out, its tail.
  public static func cutStderr(head: String, tail: String) -> String { head + "…\n" + tail }

  /// `PATH` of `environment` (empty entries dropped) with `extraPath` after it: `appPath` of run.ts.
  public static func appPath(_ environment: [String: String]) -> String {
    let own = (environment["PATH"] ?? "").jsSplit(":").filter { !$0.isEmpty }
    return (own + extraPath).joined(separator: ":")
  }

  /// git's environment: `base` (the app's own), never a credential prompt, the app's PATH; `extra` wins, except over
  /// the English locale: `gitEnv` of run.ts.
  public static func gitEnv(base: [String: String], extra: [String: String] = [:]) -> [String: String] {
    var env = base
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["PATH"] = appPath(base)
    env.merge(extra) { _, new in new }
    env.merge(englishLocale) { _, new in new }
    return env
  }

  /// `PATH` for gh and the agents' CLIs: the login shell's PATH (else `environment`'s) with `extraPath` after it, empty
  /// entries dropped: `searchPath` of run.ts with the login shell's PATH passed in.
  public static func searchPath(loginPath: String?, environment: [String: String]) -> String {
    let own = (loginPath ?? environment["PATH"] ?? "").jsSplit(":")
    return (own + extraPath).filter { !$0.isEmpty }.joined(separator: ":")
  }

  /// ssh for fetch and push, never prompting: the user's own command (GIT_SSH_COMMAND, core.sshCommand) with BatchMode
  /// added, so multi-account keys and agents keep working. GIT_SSH (a program, not a command line) is left alone.
  public static func sshCommand(environment: [String: String], coreSshCommand: String) -> String? {
    if let own = environment["GIT_SSH_COMMAND"], !own.isEmpty { return "\(own) -o BatchMode=yes" }
    if !coreSshCommand.isEmpty { return "\(coreSshCommand) -o BatchMode=yes" }
    if let program = environment["GIT_SSH"], !program.isEmpty { return nil }
    return "ssh -o BatchMode=yes"
  }

  /// What the runner adds to stderr when the command ran past `timeout` and was stopped.
  public static func timedOut(seconds: Int, lang: Lang) -> String {
    localized("超过 \(seconds) 秒没有结束，已停止", lang)
  }

  /// What the runner adds to stderr when stdout grew past its limit and the command was stopped.
  public static func tooMuchOutput(mib: Int, lang: Lang) -> String {
    localized("输出超过 \(mib) MiB，已停止", lang)
  }
}

/// Arguments for Wavi's own merges, rebases, fetches and pushes with what the user's git config would change about them
/// pinned on the command line (`pinned` of run.ts, which lists the config keys). Signing and hooks stay the user's, and
/// so does push.recurseSubmodules.
public enum PinnedGit {
  /// The caller says --ff, --ff-only or --no-ff.
  public static func merge(_ args: String...) -> [String] { merge(args) }
  public static func merge(_ args: [String]) -> [String] {
    ["-c", "merge.autoStash=false", "merge", "--no-squash", "--commit", "--no-log"] + args
  }

  public static func rebase(_ args: String...) -> [String] { rebase(args) }
  public static func rebase(_ args: [String]) -> [String] {
    [
      "-c", "rebase.autoStash=false", "-c", "rebase.updateRefs=false", "-c", "rebase.rebaseMerges=false", "-c",
      "rebase.backend=merge", "rebase", "--no-autosquash", "--no-autostash",
    ] + args
  }

  public static func fetch(_ args: String...) -> [String] { fetch(args) }
  public static func fetch(_ args: [String]) -> [String] {
    ["fetch", "--no-prune", "--no-prune-tags", "--no-recurse-submodules", "--no-tags"] + args
  }

  /// `fetch` with git's tag auto-follow as git has it (no `--no-tags`), for the Git graph, which draws tags. Not
  /// `--tags`: that refuses a tag the remote moved ("would clobber existing tag") and fails the whole fetch.
  public static func fetchFollowingTags(_ args: String...) -> [String] {
    ["fetch", "--no-prune", "--no-prune-tags", "--no-recurse-submodules"] + args
  }

  public static func push(_ args: String...) -> [String] { push(args) }
  public static func push(_ args: [String]) -> [String] {
    ["-c", "push.pushOption=", "push", "--no-follow-tags"] + args
  }
}
