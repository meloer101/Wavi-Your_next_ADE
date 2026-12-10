// How a GUI session's agent is started (PRD F23 / §6.17): the argument vector per protocol, the `wavi` PATH prefix,
// and the short reason shown when the process could not start or died. Port of src/main/gui/launch.ts (the attachment
// helpers are GuiAttachments.swift) with the version parsing it needs from src/main/update-check.ts. Pure: the app
// supplies the hooks, the dispatch launch and the binary. Replayed against Vectors/gui-launch.json.

/// What `GuiLaunchCommand.argv` needs (`GuiArgvInput` of launch.ts).
public struct GuiArgvInput: Hashable, Sendable {
  public var agent: CliAgent
  /// The folder the agent runs in, resolved (Codex's per-launch trust names it).
  public var realCwd: String
  public var model: String?
  public var resumeAt: String?
  public var permission: GuiPermission?
  public var plan: Bool?
  public var effort: String?
  /// Continue this conversation (Claude `--resume`, Pi `--session-id`; Codex and ACP resume over their protocol).
  public var resume: String?
  /// Wavi's permission extension for Pi (resources/hooks/wavi-pi-gui.js), loaded with `-e`.
  public var piExtensionPath: String?
  /// Claude's per-launch hooks file.
  public var claudeSettingsPath: String?
  /// `claude --version`, when known: from 2.1.94 on it is asked for thinking summaries.
  public var claudeVersion: String?
  /// Arguments after the binary: the dispatch system prompt (Claude `--append-system-prompt`, Codex `-c …`).
  public var extraArgs: [String]

  public init(
    agent: CliAgent, realCwd: String, model: String? = nil, resumeAt: String? = nil, permission: GuiPermission? = nil,
    plan: Bool? = nil, effort: String? = nil, resume: String? = nil, piExtensionPath: String? = nil,
    claudeSettingsPath: String? = nil, claudeVersion: String? = nil, extraArgs: [String] = []
  ) {
    self.agent = agent
    self.realCwd = realCwd
    self.model = model
    self.resumeAt = resumeAt
    self.permission = permission
    self.plan = plan
    self.effort = effort
    self.resume = resume
    self.piExtensionPath = piExtensionPath
    self.claudeSettingsPath = claudeSettingsPath
    self.claudeVersion = claudeVersion
    self.extraArgs = extraArgs
  }

  /// The launch's model, `resumeAt`, permission, 计划 and effort.
  public init(
    agent: CliAgent, realCwd: String, launch: GuiLaunch, resume: String? = nil, piExtensionPath: String? = nil,
    claudeSettingsPath: String? = nil, claudeVersion: String? = nil, extraArgs: [String] = []
  ) {
    self.init(
      agent: agent, realCwd: realCwd, model: launch.model, resumeAt: launch.resumeAt, permission: launch.permission,
      plan: launch.plan, effort: launch.effort, resume: resume, piExtensionPath: piExtensionPath,
      claudeSettingsPath: claudeSettingsPath, claudeVersion: claudeVersion, extraArgs: extraArgs)
  }
}

/// How an agent process ended (`PipeExitInfo`): its exit code (1 when a signal ended it), the signal, and the tail of
/// what it wrote to stderr.
public struct GuiProcessExit: Hashable, Sendable {
  public var exitCode: Int
  public var signal: Int?
  public var stderr: String

  public init(exitCode: Int, signal: Int? = nil, stderr: String) {
    self.exitCode = exitCode
    self.signal = signal
    self.stderr = stderr
  }
}

public enum GuiLaunchCommand {
  /// The flags a long-lived headless Claude needs for a GUI (PRD F23 驱动).
  public static let claudeStreamArgs = [
    "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
    "--replay-user-messages", "--permission-prompt-tool", "stdio",
  ]

  /// The first Claude Code with `--thinking-display` (2.1.92 lacks it; there is no 2.1.93). An older one exits on it.
  static let thinkingDisplaySince = Semver(major: 2, minor: 1, patch: 94, prerelease: [])

  /// Current models send thinking without its text unless asked (display omitted); summarized gives the row under
  /// 「思考了 Ns」 something to open, as T3 Code, Paseo and Orca ask. Billed the same either way.
  static func thinkingDisplayArgs(_ version: String?) -> [String] {
    guard let version, !version.isEmpty, let parsed = Semver.parse(version),
      Semver.compare(parsed, thinkingDisplaySince) >= 0
    else { return [] }
    return ["--thinking-display", "summarized"]
  }

  /// Pi's `--thinking` levels (`pi --help`, 0.84.1).
  static let piThinking: Set<String> = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]

  /// `[binary, ...args]` for the agent's GUI protocol; nil for an agent without one.
  public static func argv(_ input: GuiArgvInput) -> [String]? {
    guard let driver = input.agent.gui else { return nil }
    let binary = GuiAgents.guiBinary(input.agent, agentBinary: input.agent.spec.binary)
    let model = input.model.flatMap { !$0.isEmpty && JSCheck.isModelName($0) ? ["--model", $0] : nil } ?? []
    switch driver {
    case .claudeStream:
      var resume: [String] = []
      if let id = input.resume, AgentLaunch.isSafeAgentSessionId(id) {
        resume = ["--resume", id]
        if let at = input.resumeAt, AgentLaunch.isSafeAgentSessionId(at) { resume += ["--resume-session-at", at] }
      }
      // The saved 权限 / 计划 (Figma 56); 询问 is Claude's default (its --permission-mode has no `default` choice).
      let mode: String? =
        input.plan == true ? "plan" : input.permission.flatMap { $0 == .ask ? nil : $0.claudeMode }
      // 完全访问 can be chosen mid-session only when the launch allows it (`bypass_not_launched` otherwise, 2.1.326); the
      // flag alone leaves the mode as it is (PRD v1.205).
      var argv = [binary] + claudeStreamArgs
      argv.append("--allow-dangerously-skip-permissions")
      argv += thinkingDisplayArgs(input.claudeVersion)
      if let mode { argv += ["--permission-mode", mode] }
      argv += resume
      if let settings = input.claudeSettingsPath, !settings.isEmpty { argv += ["--settings", settings] }
      return argv + input.extraArgs + model
    case .codexAppServer:
      // Global `-c` overrides go before the subcommand; trust for this folder only, nothing written to ~/.codex.
      return [
        binary, "-c", "check_for_update_on_startup=false", "-c",
        "projects={\(AgentLaunch.tomlString(input.realCwd))={trust_level=\"trusted\"}}",
      ] + input.extraArgs + ["app-server"]
    case .piRpc:
      // Model and thinking go on the command line: rpc `set_model` / `set_thinking_level` save them as Pi's defaults in
      // ~/.pi/agent/settings.json (agent-session.js, 0.84.1), these flags do not. A change restarts Pi (pi-driver.ts).
      let thinking = input.effort.flatMap { piThinking.contains($0) ? ["--thinking", $0] : nil } ?? []
      let session = input.resume.flatMap { AgentLaunch.isSafeAgentSessionId($0) ? ["--session-id", $0] : nil } ?? []
      let piExtension = input.piExtensionPath.flatMap { $0.isEmpty ? nil : ["-e", $0] } ?? []
      return [binary, "--mode", "rpc"] + model + thinking + session + piExtension + input.extraArgs
    case .acp(let args, _, _):
      // A permission mode set at launch goes before the agent's ACP arguments (`grok --permission-mode auto agent stdio`).
      return [binary]
        + GuiAgents.launchPermissionArgs(input.agent, permission: input.permission, plan: input.plan) + args
    case .acpAdapter(let adapter):
      return [binary]
        + GuiAgents.launchPermissionArgs(input.agent, permission: input.permission, plan: input.plan) + adapter.args
    }
  }

  /// The agent's own environment for its GUI protocol (ACP agents' auto-update switches) on top of its CLI row's, in
  /// the order a JavaScript object spread gives (a later value replaces an earlier one in place).
  public static func env(_ agent: CliAgent, permission: GuiPermission? = nil) -> [EnvVar] {
    var out: [EnvVar] = []
    func put(_ vars: [EnvVar]) {
      for v in vars {
        if let at = out.firstIndex(where: { $0.name == v.name }) { out[at] = v } else { out.append(v) }
      }
    }
    put(agent.spec.env ?? [])
    if case .acp(_, let env, _)? = agent.gui { put(env ?? []) }
    put(GuiAgents.launchPermissionEnv(agent, permission: permission))
    // Figma 90G: Claude keeps a file checkpoint per message, so 回退 can put the code back (`rewind_files`).
    // Figma 59J: the task list. Claude Code 2.1.233+ offers no todo tools on current models unless asked (PRD §6.17);
    // TASKS=0 picks TodoWrite (the whole list each call) over TaskCreate / TaskUpdate, which the chat reads.
    if agent.gui == .claudeStream {
      put([
        EnvVar("CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING", "true"), EnvVar("CLAUDE_CODE_ENABLE_TODO_TOOLS", "1"),
        EnvVar("CLAUDE_CODE_ENABLE_TASKS", "0"),
      ])
    }
    return out
  }

  /// The command run for the argv. With a PATH prefix (`wavi`, PRD F21) a POSIX `sh` puts it first, then becomes the
  /// agent.
  public static func command(_ argv: [String], pathPrefix: String? = nil) -> (command: String, args: [String]) {
    guard let pathPrefix, !pathPrefix.isEmpty else { return (argv.first ?? "", Array(argv.dropFirst())) }
    let line = argv.map(AgentLaunch.shellQuote).joined(separator: " ")
    return ("/bin/sh", ["-c", "PATH=\(AgentLaunch.shellQuote(pathPrefix)):\"$PATH\"; export PATH; exec \(line)"])
  }

  /// Why the agent process ended, for the line above the composer.
  public static func exitReason(_ exit: GuiProcessExit, binary: String, lang: Lang) -> String {
    if exit.exitCode == 127 { return localized("找不到 \(binary)", lang) }
    let lines = exit.stderr.jsSplit("\n").map(JSText.trim).filter { !$0.isEmpty }
    let tail = lines.suffix(2).joined(separator: " ")
    let clipped = tail.jsLength > 300 ? "…" + tail.jsSlice(-300) : tail
    let how =
      exit.signal.map { $0 != 0 } == true
      ? localized("\(binary) 被结束了", lang) : localized("\(binary) 退出了（退出码 \(exit.exitCode)）", lang)
    return clipped.isEmpty ? how : localized("\(how)：\(clipped)", lang)
  }
}

/// A semantic version (`Semver` of update-check.ts).
struct Semver: Hashable, Sendable {
  var major: Int
  var minor: Int
  var patch: Int
  /// Dot-separated pre-release identifiers; empty for a normal release.
  var prerelease: [String]

  /// `parseSemver`: `v?MAJOR.MINOR.PATCH(-pre)?(+build)?` after trimming.
  static func parse(_ value: String) -> Semver? {
    var rest = Substring(JSText.trim(value))
    if rest.first == "v" { rest = rest.dropFirst() }
    func isIdent(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "." || c == "-") }
    var build: Substring?
    if let plus = rest.firstIndex(of: "+") {
      build = rest[rest.index(after: plus)...]
      rest = rest[..<plus]
    }
    if let build, build.isEmpty || !build.allSatisfy(isIdent) { return nil }
    var pre: Substring?
    if let dash = rest.firstIndex(of: "-") {
      pre = rest[rest.index(after: dash)...]
      rest = rest[..<dash]
    }
    if let pre, pre.isEmpty || !pre.allSatisfy(isIdent) { return nil }
    let parts = rest.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    var numbers: [Int] = []
    for part in parts {
      // `\d+` and Number.isSafeInteger.
      guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Double(part),
        n <= 9_007_199_254_740_991
      else { return nil }
      numbers.append(Int(n))
    }
    return Semver(
      major: numbers[0], minor: numbers[1], patch: numbers[2],
      prerelease: pre.map { $0.split(separator: ".", omittingEmptySubsequences: false).map(String.init) } ?? [])
  }

  /// `compareSemver`: negative when a < b, 0 when equal, positive when a > b.
  static func compare(_ a: Semver, _ b: Semver) -> Int {
    if a.major != b.major { return a.major - b.major }
    if a.minor != b.minor { return a.minor - b.minor }
    if a.patch != b.patch { return a.patch - b.patch }
    return comparePrerelease(a.prerelease, b.prerelease)
  }

  private static func comparePrerelease(_ a: [String], _ b: [String]) -> Int {
    // A version without a pre-release outranks the same version with one.
    if a.isEmpty || b.isEmpty { return a.count == b.count ? 0 : a.isEmpty ? 1 : -1 }
    for i in 0..<max(a.count, b.count) {
      guard i < a.count else { return -1 }
      guard i < b.count else { return 1 }
      let x = a[i]
      let y = b[i]
      let xNumeric = !x.isEmpty && x.allSatisfy { $0.isASCII && $0.isNumber }
      let yNumeric = !y.isEmpty && y.allSatisfy { $0.isASCII && $0.isNumber }
      if xNumeric && yNumeric {
        let (nx, ny) = (Double(x) ?? 0, Double(y) ?? 0)
        if nx != ny { return nx < ny ? -1 : 1 }
      } else if xNumeric != yNumeric {
        return xNumeric ? -1 : 1
      } else if x != y {
        return Array(x.utf16).lexicographicallyPrecedes(Array(y.utf16)) ? -1 : 1
      }
    }
    return 0
  }
}

/// The agent's own name for its conversation, as a session title (port of `cleanTitle`, src/main/hooks/agent-title.ts).
public enum AgentTitle {
  static let maxChars = 80

  /// One line, no control characters, at most 80 code points; nil when nothing is left.
  public static func clean(_ raw: String) -> String? {
    let replaced = raw.utf16.map { unit -> UInt16 in
      switch unit {
      case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: 0x20
      default: unit
      }
    }
    let line = JSText.string(JSText.collapseWhitespace(replaced))
    if line.isEmpty { return nil }
    let scalars = line.unicodeScalars
    guard scalars.count > maxChars else { return line }
    var out = String.UnicodeScalarView()
    out.append(contentsOf: scalars.prefix(maxChars))
    return String(out) + "…"
  }
}

/// What a GUI session says above its composer when it cannot do something (the messages of src/main/gui/host.ts).
public enum GuiHostText {
  public static func closed(_ lang: Lang) -> String { localized("会话已关闭", lang) }
  public static func startFailed(_ binary: String, _ why: String, _ lang: Lang) -> String {
    localized("没能启动 \(binary)：\(why)", lang)
  }
  public static func exited(_ lang: Lang) -> String { localized("智能体已经退出了", lang) }
  public static func sendFailed(_ lang: Lang) -> String { localized("没能发给智能体", lang) }
  public static func cantRewind(_ lang: Lang) -> String { localized("这个会话不能回退", lang) }
  public static func cantEdit(_ lang: Lang) -> String { localized("这个会话不能改之前的消息", lang) }
  public static func codeRewound(_ why: String, _ lang: Lang) -> String { localized("代码已回退，对话没有：\(why)", lang) }
  public static func stopFirst(_ lang: Lang) -> String { localized("先停止这一轮再改", lang) }
  public static func noMessage(_ lang: Lang) -> String { localized("找不到这条消息", lang) }
  public static func notInTranscript(_ lang: Lang) -> String { localized("对话记录里找不到这条消息", lang) }
}
