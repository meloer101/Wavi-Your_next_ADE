// How a session's agent is started inside the user's login shell (PRD §6.2, §6.6–§6.9, §6.15): the port of
// src/shared/agent-launch.ts. Pure: the caller supplies the shell and the real cwd. Replayed against
// Vectors/agent-launch.json.
import CryptoKit

/// Wavi's permission levels, least to most access (PRD v1.205): 询问, 接受编辑, 自动, 完全访问.
public enum GuiPermission: String, CaseIterable, Hashable, Sendable {
  case ask
  case acceptEdits = "accept-edits"
  case auto
  case fullAccess = "full-access"

  /// Claude's permission mode for the level (`CLAUDE_MODE_OF`).
  public var claudeMode: String {
    switch self {
    case .ask: "default"
    case .acceptEdits: "acceptEdits"
    case .auto: "auto"
    case .fullAccess: "bypassPermissions"
    }
  }

  /// The level a Claude permission mode stands for; `plan` stands for the level it returns to, any other mode 询问.
  public static func claudeLevel(_ mode: String?, before: GuiPermission?) -> GuiPermission {
    switch mode {
    case "plan": before ?? .ask
    case "acceptEdits": .acceptEdits
    case "auto": .auto
    case "bypassPermissions": .fullAccess
    default: .ask
    }
  }
}

/// How a terminal session starts at one 权限 level: arguments after the binary, and variables for this launch only.
public struct CliPermissionLaunch: Hashable, Sendable {
  public var args: [String]?
  public var env: [EnvVar]?

  public init(args: [String]? = nil, env: [EnvVar]? = nil) {
    self.args = args
    self.env = env
  }
}

public struct AgentLaunchOptions: Hashable, Sendable {
  /// Hooks-only settings JSON for Claude (`--settings`).
  public var claudeSettingsPath: String?
  /// TOML `key=value` overrides for Codex, each passed as its own `-c`.
  public var codexConfig: [String]?
  /// Continue this earlier conversation; ignored unless it is a safe id.
  public var resumeAgentSessionId: String?
  /// A command to run first in the same login shell (the repository's setup script).
  public var before: String?
  /// A folder put first on PATH by the script itself, after the user's rc files ran (`<userData>/bin` with `wavi`).
  public var pathPrefix: String?
  /// A model for this launch.
  public var model: String?
  /// Reasoning effort for this launch, for the CLIs with such a flag; ignored when resuming.
  public var effort: String?
  /// A folder Claude may read besides the session's own (`--add-dir`).
  public var addDir: String?
  /// A 定时任务's 权限 (PRD F24 v1.205).
  public var permission: GuiPermission?
  /// Wavi's Pi gate extension, loaded for Pi's 询问 / 接受编辑.
  public var piGatePath: String?
  /// The first message, passed on the command line where the CLI takes one. Ignored when resuming.
  public var initialPrompt: String?
  /// Arguments added after the binary: an agent's per-launch adapter and the dispatch system prompt.
  public var extraArgs: [String]?
  /// The launch script's marker carries the session's token from `AgentLaunch.markerTokenVariable`, which the
  /// launch's environment holds and the script takes out before the agent starts (`AgentLaunch.markerToken`).
  public var tokenMarker = false
  /// Starts the CLI with `command`, past a shell function of the same name (ClaudeFunctionSettings).
  public var skipShellFunction = false

  public init(
    claudeSettingsPath: String? = nil, codexConfig: [String]? = nil, resumeAgentSessionId: String? = nil,
    before: String? = nil, pathPrefix: String? = nil, model: String? = nil, effort: String? = nil,
    addDir: String? = nil, permission: GuiPermission? = nil, piGatePath: String? = nil,
    initialPrompt: String? = nil, extraArgs: [String]? = nil, tokenMarker: Bool = false
  ) {
    self.claudeSettingsPath = claudeSettingsPath
    self.codexConfig = codexConfig
    self.resumeAgentSessionId = resumeAgentSessionId
    self.before = before
    self.pathPrefix = pathPrefix
    self.model = model
    self.effort = effort
    self.addDir = addDir
    self.permission = permission
    self.piGatePath = piGatePath
    self.initialPrompt = initialPrompt
    self.extraArgs = extraArgs
    self.tokenMarker = tokenMarker
  }
}

public enum AgentLaunchError: Error, Equatable, Sendable {
  /// A level that needs Wavi's Pi gate was asked for without its path.
  case piGateMissing

  public var message: String { "the Pi permission gate (wavi-pi-gate.js) is missing" }
}

/// What the launch script reports about the agent process (OSC `AgentLaunch.markerOsc`).
public enum AgentMarker: Hashable, Sendable {
  /// The agent process ended (its exit code); the PTY now holds a plain login shell.
  case exit(code: Int)
  /// The CLI is not on the login shell's PATH.
  case missing
}

public enum AgentLaunch {
  /// The conversation id a session of a CLI without hooks saves once its agent has run: resume the latest in its folder.
  public static let continueLatest = "wavi-continue-latest"

  /// OSC number the launch script uses to tell the terminal what became of the agent process.
  public static let markerOsc = 7771

  /// The variable that hands a launch its marker token (`tokenMarker`).
  public static let markerTokenVariable = "WAVI_MARKER_TOKEN"

  /// A session's marker token: the first 32 hex digits of HMAC-SHA256(key, session id). Output that is not the launch
  /// script's (a file the agent prints, a program's own escapes) does not know it, so it cannot end a session's agent
  /// on the card; derived rather than stored, a session reattached by the next run of the app is still recognised.
  public static func markerToken(key: [UInt8], sessionId: String) -> String {
    let mac = HMAC<SHA256>.authenticationCode(for: Array(sessionId.utf8), using: SymmetricKey(data: key))
    return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  /// A marker as the session's last launch would print it: with its token when that launch signed it (`token` nil, as
  /// when the profile's key is unusable now: no marker of it counts), without one when it did not (a launch by an
  /// earlier build or while there was no key).
  public static func marker(_ payload: String, signedLaunch: Bool, token: String?) -> AgentMarker? {
    guard signedLaunch else { return parseMarker(payload) }
    return token.flatMap { parseMarker(payload, token: $0) }
  }

  /// A marker payload with the session's token in front (`<token>;exit;<code>`); nil for any other payload.
  public static func parseMarker(_ payload: String, token: String) -> AgentMarker? {
    let prefix = token + ";"
    guard !token.isEmpty, payload.jsStarts(with: prefix) else { return nil }
    return parseMarker(String(payload.dropFirst(prefix.count)))
  }

  /// Stands for Wavi's Pi gate extension until a launch puts its path in.
  static let piGate = "{waviPiGate}"

  /// Single-quotes a word for POSIX shells. Replaced per Unicode scalar: a `'` followed by a combining mark is one
  /// Character, which a Character-wise replace would leave unquoted.
  public static func shellQuote(_ value: String) -> String {
    var out = String.UnicodeScalarView()
    out.append("'")
    for scalar in value.unicodeScalars {
      if scalar == "'" { out.append(contentsOf: "'\\''".unicodeScalars) } else { out.append(scalar) }
    }
    out.append("'")
    return String(out)
  }

  /// TOML basic string.
  public static func tomlString(_ value: String) -> String {
    // Per Unicode scalar: a `"` or `\` followed by a combining mark is one Character, which Character-wise
    // replacing would leave unescaped.
    var out = String.UnicodeScalarView()
    out.append("\"")
    for scalar in value.unicodeScalars {
      if scalar == "\\" || scalar == "\"" { out.append("\\") }
      out.append(scalar)
    }
    out.append("\"")
    return String(out)
  }

  /// Agent conversation ids are UUID-like; this also keeps them safe as a shell word and as a CLI argument.
  public static func isSafeAgentSessionId(_ value: String?) -> Bool {
    guard let value else { return false }
    return JSCheck.matches(value, first: JSCheck.isAlnum, rest: JSCheck.alnum(or: "._:-"), maxRest: 127)
  }

  /// Whether a model id can go on a command line.
  public static func isLaunchModel(_ value: String) -> Bool { JSCheck.isModelName(value) }

  /// Whether an effort level can go on a command line.
  public static func isLaunchEffort(_ value: String) -> Bool {
    JSCheck.matches(
      value, first: { (0x61...0x7A).contains($0) }, rest: { JSCheck.isLowerOrDigit($0) || $0 == 0x2D },
      maxRest: 31)
  }

  // MARK: Permission levels

  /// PRD F24 v1.205: the 权限 levels each CLI can be launched with, and how (`CLI_PERMISSIONS`). A level is listed only
  /// where the CLI has a per-launch flag or variable for it; an empty launch is the CLI's own default.
  public static func permissions(_ agent: CliAgent) -> [GuiPermission: CliPermissionLaunch] {
    func mode(_ flag: String, _ values: [GuiPermission: String]) -> [GuiPermission: CliPermissionLaunch] {
      values.mapValues { CliPermissionLaunch(args: [flag, $0]) }
    }
    let plain = CliPermissionLaunch()
    switch agent {
    case .claude:
      var levels = mode(
        "--permission-mode",
        [.acceptEdits: "acceptEdits", .auto: "auto", .fullAccess: "bypassPermissions"])
      levels[.ask] = plain
      return levels
    case .codex:
      return [
        .ask: CliPermissionLaunch(args: ["-s", "read-only", "-a", "on-request"]),
        .acceptEdits: CliPermissionLaunch(args: ["-s", "workspace-write", "-a", "on-request"]),
        .auto: CliPermissionLaunch(args: ["--approve-for-me"]),
        .fullAccess: CliPermissionLaunch(args: ["--dangerously-bypass-approvals-and-sandbox"]),
      ]
    case .opencode: return [.fullAccess: CliPermissionLaunch(args: ["--auto"])]
    case .gemini:
      return mode("--approval-mode", [.ask: "default", .acceptEdits: "auto_edit", .fullAccess: "yolo"])
    case .qwen:
      return mode(
        "--approval-mode", [.ask: "default", .acceptEdits: "auto-edit", .auto: "auto", .fullAccess: "yolo"])
    case .pi:
      return [
        .ask: CliPermissionLaunch(args: ["-e", piGate], env: [EnvVar("WAVI_PI_PERMISSION", "ask")]),
        .acceptEdits: CliPermissionLaunch(args: ["-e", piGate], env: [EnvVar("WAVI_PI_PERMISSION", "accept-edits")]),
        .fullAccess: plain,
      ]
    case .copilot:
      return [
        .ask: plain, .acceptEdits: CliPermissionLaunch(args: ["--allow-tool", "write"]),
        .fullAccess: CliPermissionLaunch(args: ["--yolo"]),
      ]
    case .cursor:
      return [
        .ask: plain, .auto: CliPermissionLaunch(args: ["--auto-review"]),
        .fullAccess: CliPermissionLaunch(args: ["--yolo"]),
      ]
    case .grok, .codebuddy:
      return mode(
        "--permission-mode",
        [.ask: "default", .acceptEdits: "acceptEdits", .auto: "auto", .fullAccess: "bypassPermissions"])
    // Kimi Code's `--yolo` is "Ask When Needed" by fixed rules, not a judge of its own: not 自动.
    case .kimi: return [.ask: plain, .fullAccess: CliPermissionLaunch(args: ["--auto"])]
    case .droid, .auggie, .dsh: return [:]
    case .amp: return [.fullAccess: plain]
    case .kiro: return [.ask: plain, .fullAccess: CliPermissionLaunch(args: ["--trust-all-tools"])]
    case .crush: return [.ask: plain, .fullAccess: CliPermissionLaunch(args: ["-y"])]
    case .goose:
      return [
        .ask: CliPermissionLaunch(env: [EnvVar("GOOSE_MODE", "approve")]),
        .auto: CliPermissionLaunch(env: [EnvVar("GOOSE_MODE", "smart_approve")]),
        .fullAccess: CliPermissionLaunch(env: [EnvVar("GOOSE_MODE", "auto")]),
      ]
    case .cline:
      return [
        .ask: CliPermissionLaunch(args: ["--auto-approve", "false"]),
        .fullAccess: CliPermissionLaunch(args: ["--auto-approve", "true"]),
      ]
    case .antigravity:
      return [
        .ask: plain, .acceptEdits: CliPermissionLaunch(args: ["--mode", "accept-edits"]),
        .auto: CliPermissionLaunch(args: ["--mode", "auto"]),
        .fullAccess: CliPermissionLaunch(args: ["--dangerously-skip-permissions"]),
      ]
    }
  }

  /// The levels a terminal session of this CLI can be launched with, least to most access.
  public static func cliPermissionLevels(_ agent: CliAgent) -> [GuiPermission] {
    let levels = permissions(agent)
    return GuiPermission.allCases.filter { levels[$0] != nil }
  }

  /// The level that is the CLI's plain launch (nothing passed), if one is.
  public static func cliPlainPermission(_ agent: CliAgent) -> GuiPermission? {
    let levels = permissions(agent)
    return cliPermissionLevels(agent).first { level in
      let launch = levels[level]
      return (launch?.args ?? []).isEmpty && launch?.env == nil
    }
  }

  /// Whether no level is the CLI's plain launch: the 定时任务 form then offers 默认 (nothing passed) first.
  public static func cliPermissionHasDefault(_ agent: CliAgent) -> Bool { cliPlainPermission(agent) == nil }

  /// The 权限 levels a GUI session of this agent offers (gui-agents.ts `guiPermissionLevels`, Figma 56).
  public static func guiPermissionLevels(_ agent: CliAgent) -> [GuiPermission] {
    switch agent {
    case .claude, .codex, .grok: [.ask, .acceptEdits, .auto, .fullAccess]
    case .crush, .antigravity: []
    case .dsh: [.ask, .fullAccess]
    default: [.ask, .acceptEdits, .fullAccess]
    }
  }

  /// The 权限 a dispatching session runs at now, as far as Wavi knows it (PRD F21 v1.209).
  public static func dispatcherPermission(
    kind: AgentKind, ui: SessionUi, guiPermission: GuiPermission?, guiPlan: Bool?, reported: String?,
    leaderLevel: GuiPermission?
  ) -> GuiPermission? {
    if ui == .gui { return guiPlan == true ? nil : guiPermission }
    if kind == .agent(.claude), let reported {
      return reported == "plan" ? nil : GuiPermission.claudeLevel(reported, before: nil)
    }
    return leaderLevel
  }

  /// The 权限 a dispatched session starts at (PRD F21 v1.209).
  public static func childPermission(_ level: GuiPermission?, agent: CliAgent, ui: SessionUi) -> GuiPermission? {
    guard let level else { return nil }
    let levels = ui == .gui ? guiPermissionLevels(agent) : cliPermissionLevels(agent)
    if levels.contains(level) { return level }
    return level == .auto && levels.contains(.fullAccess) ? .fullAccess : nil
  }

  /// The launch of a level for this CLI; none when it has no such level or the session resumes.
  static func permissionLaunch(_ agent: CliAgent, _ options: AgentLaunchOptions) throws(AgentLaunchError)
    -> CliPermissionLaunch
  {
    guard let permission = options.permission, !isSafeAgentSessionId(options.resumeAgentSessionId) else {
      return CliPermissionLaunch()
    }
    var launch = permissions(agent)[permission] ?? CliPermissionLaunch()
    guard let args = launch.args, args.contains(piGate) else { return launch }
    guard let gate = options.piGatePath, !gate.isEmpty else { throw .piGateMissing }
    launch.args = args.map { $0 == piGate ? gate : $0 }
    return launch
  }

  // MARK: Argument vector

  static func effortArgs(_ agent: CliAgent, _ effort: String?) -> [String] {
    guard let effort, let spec = agent.spec.effort else { return [] }
    return spec.args.map { $0.replacing("{effort}", with: effort) }
  }

  /// Argument vector for the agent CLI (Codex trust and hooks per launch with `-c`, Claude's hooks with `--settings`).
  public static func argv(_ agent: CliAgent, realCwd: String, options: AgentLaunchOptions = AgentLaunchOptions())
    throws(AgentLaunchError) -> [String]
  {
    let resumeId = isSafeAgentSessionId(options.resumeAgentSessionId) ? options.resumeAgentSessionId : nil
    let model = options.model.flatMap { JSCheck.isModelName($0) ? $0 : nil }
    let effort = resumeId == nil ? options.effort.flatMap { isLaunchEffort($0) ? $0 : nil } : nil
    let hasPrompt = options.initialPrompt.map { !JSText.trim($0).isEmpty } ?? false
    let prompt = resumeId == nil && hasPrompt ? ["--", options.initialPrompt!] : []
    let extra = options.extraArgs ?? []
    switch agent {
    case .claude:
      // A leader's own `--permission-mode auto` wins over a 定时任务's 权限.
      let ownMode = extra.contains("--permission-mode")
      var out = ["claude"]
      if let resumeId { out += ["--resume", resumeId] }
      if let path = options.claudeSettingsPath, !path.isEmpty { out += ["--settings", path] }
      out += extra
      if let dir = options.addDir, !dir.isEmpty, resumeId == nil { out += ["--add-dir", dir] }
      if let model { out += ["--model", model] }
      out += effortArgs(agent, effort)
      if !ownMode { out += try permissionLaunch(agent, options).args ?? [] }
      return out + prompt
    case .codex:
      var out = ["codex"]
      if let resumeId { out += ["resume", resumeId] }
      out += [
        "-c", "check_for_update_on_startup=false", "-c", "projects={\(tomlString(realCwd))={trust_level=\"trusted\"}}",
      ]
      out += (options.codexConfig ?? []).flatMap { ["-c", $0] }
      out += extra
      // A leader's own permission profile wins over a 定时任务's 权限.
      if !extra.contains(where: { $0.jsStarts(with: "default_permissions=") }) {
        out += try permissionLaunch(agent, options).args ?? []
      }
      if let model { out += ["-m", model] }
      out += effortArgs(agent, effort)
      return out + prompt
    default:
      return try otherArgv(agent, resumeId: resumeId, model: model, effort: effort, options: options)
    }
  }

  /// Every other CLI, from its row: binary, its own fixed arguments, the adapter's, resume, model, first prompt.
  static func otherArgv(
    _ agent: CliAgent, resumeId: String?, model: String?, effort: String?, options: AgentLaunchOptions
  ) throws(AgentLaunchError) -> [String] {
    let spec = agent.spec
    let resume: [String]
    if let resumeId {
      resume =
        resumeId == continueLatest
        ? spec.continueLatest ?? []
        : (spec.resumeById ?? spec.continueLatest ?? []).map { $0.replacing("{id}", with: resumeId) }
    } else {
      resume = []
    }
    let text = resume.isEmpty ? options.initialPrompt.map { JSText.trim($0) } : nil
    var prompt: [String] = []
    if let text, !text.isEmpty {
      switch spec.prompt {
      case .type: break
      case .flag(let flag): prompt = [flag, options.initialPrompt ?? ""]
      case .argv(let separator):
        prompt = separator ? ["--", options.initialPrompt ?? ""] : [options.initialPrompt ?? ""]
      }
    }
    var out = [agent.cliBinary]
    out += spec.baseArgs ?? []
    out += options.extraArgs ?? []
    out += try permissionLaunch(agent, options).args ?? []
    out += resume
    if let model, let flag = spec.modelFlag { out += [flag, model] }
    out += effortArgs(agent, effort)
    return out + prompt
  }

  /// Whether a launch with this saved id goes on with an earlier conversation rather than starting a new one.
  public static func continuesConversation(_ agent: CliAgent, resume: String?) -> Bool {
    guard isSafeAgentSessionId(resume) else { return false }
    if agent.hasOwnAdapter { return true }
    let latest = agent.spec.continueLatest
    return resume == continueLatest ? latest != nil : (agent.spec.resumeById ?? latest) != nil
  }

  /// Whether a first message can ride on this CLI's command line; when not, it is sent once the TUI is up (§6.9).
  public static func promptOnCommandLine(_ agent: CliAgent) -> Bool { agent.spec.prompt != .type }

  public static func parseMarker(_ payload: String) -> AgentMarker? {
    if payload == "missing" { return .missing }
    guard payload.jsStarts(with: "exit;") else { return nil }
    let units = Array(payload.utf16.dropFirst(5))
    let digits = units.first == 0x2D ? units.dropFirst() : units[...]
    guard (1...3).contains(digits.count), digits.allSatisfy(JSCheck.isDigit) else { return nil }
    return .exit(code: Int(JSText.string(units))!)
  }

  /// Shell arguments that run the agent and then stay in an interactive login shell (PRD §6.2), reporting what became
  /// of the agent as an OSC marker: `missing` when the CLI is not installed, `exit;<code>` once it is gone.
  public static func shellArgs(
    _ kind: AgentKind, realCwd: String, shell: String, options: AgentLaunchOptions = AgentLaunchOptions()
  ) throws(AgentLaunchError) -> [String] {
    let fish = shell == "fish" || shell.jsEnds(with: "/fish")
    var path = ""
    if let prefix = options.pathPrefix, !prefix.isEmpty, kind != .shell {
      path =
        fish
        ? "set -gx PATH \(shellQuote(prefix)) $PATH; " : "PATH=\(shellQuote(prefix)):\"$PATH\"; export PATH; "
    }
    let setup = path + (options.before.flatMap { $0.isEmpty ? nil : "\($0); " } ?? "")
    guard case .agent(let agent) = kind else {
      return setup.isEmpty ? ["-l"] : ["-l", "-i", "-c", "\(setup)exec \(shellQuote(shell)) -l"]
    }
    // The token goes from the environment into a shell variable first thing: neither the setup script nor the agent
    // inherits it.
    let token = "__wavi_marker_token"
    let takeToken =
      !options.tokenMarker
      ? ""
      : fish
        ? "set -g \(token) $\(markerTokenVariable); set -e \(markerTokenVariable); "
        : "\(token)=$\(markerTokenVariable); unset \(markerTokenVariable); "
    let before = takeToken + setup
    // A level's variables (Goose `GOOSE_MODE`, Pi's `WAVI_PI_PERMISSION`) through `env`, for this launch only.
    let vars = (try permissionLaunch(agent, options).env ?? []).map { "\($0.name)=\($0.value)" }
    let words = (vars.isEmpty ? [] : ["env"] + vars) + (try argv(agent, realCwd: realCwd, options: options))
    // `env` already runs the binary itself, never a function.
    let skip = options.skipShellFunction && vars.isEmpty ? "command " : ""
    let line = skip + words.map(shellQuote).joined(separator: " ")
    let tokenArg = !options.tokenMarker ? "" : fish ? " $\(token)" : " \"$\(token)\""
    func marker(_ payload: String) -> String {
      options.tokenMarker
        ? "printf '\\033]\(markerOsc);%s;\(payload)\\007'\(tokenArg)" : "printf '\\033]\(markerOsc);\(payload)\\007'"
    }
    let check = "command -v \(agent.cliBinary) >/dev/null 2>&1"
    let script =
      fish
      ? "if \(check); \(line); \(marker("exit;%s")) $status; else; \(marker("missing")); end"
      : "if \(check); then \(line); \(marker("exit;%s")) \"$?\"; else \(marker("missing")); fi"
    return ["-l", "-i", "-c", "\(before)\(script); exec \(shellQuote(shell)) -l"]
  }
}
