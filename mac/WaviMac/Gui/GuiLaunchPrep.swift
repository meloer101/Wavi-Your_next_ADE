// How a GUI session's agent is started and its earlier conversation read (PRD F23): port of `prepare`, `history` and
// `readImage` of src/main/gui/index.ts. The argument vector and environment are WaviKit's GuiLaunchCommand; Claude gets
// its per-launch hooks (AgentHooks) and CLAUDE_CODE_ENTRYPOINT=wavi. In the pty daemon the agent runs inside the login
// shell, which finds it on its PATH; as the app's child (no daemon) it is looked up on that PATH first.
// Not ported yet: dispatch (`wavi` on PATH, the system prompt, PRD F21) and the worktree's TR_PORT.
import Foundation
import WaviCore
import WaviKit

@MainActor
enum GuiLaunchPrep {
  /// Claude's API takes pictures up to 5 MB; a bigger one goes as its path instead.
  nonisolated static let maxImageBytes = 5 * 1024 * 1024

  /// The process for a launch. `durable`: the agent runs in the pty daemon, whose hooks reach this app.
  static func prepare(_ launch: GuiLaunch, resume: String?, hooks: AgentHooks, durable: Bool) async throws
    -> PreparedLaunch
  {
    let agent = launch.agent
    guard let driver = agent.gui else {
      throw GuiLaunchFailure(
        GuiAgents.noGuiReason(agent, lang: lang) ?? String(localized: "这个智能体只能用 CLI"))
    }
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: launch.cwd, isDirectory: &isFolder), isFolder.boolValue else {
      throw GuiLaunchFailure(String(localized: "文件夹 \(launch.cwd) 不存在"))
    }
    let realCwd = URL(fileURLWithPath: launch.cwd).resolvingSymlinksInPath().path
    let base = ProcessInfo.processInfo.environment
    let claude = driver == .claudeStream
    let loginPath = await LoginPath.once() ?? base["PATH"] ?? ""
    // Claude keeps its hooks under -p (PRD §6.17): status, titles and the phone work as for a TUI.
    let version = claude ? await claudeVersion(loginPath, env: base) : nil
    let hookSet = claude ? await hooks.prepareGui(launch.sessionId, cwd: realCwd) : nil
    let piExtension =
      driver == .piRpc ? HookResources.directory().map { ($0 as NSString).appendingPathComponent("wavi-pi-gui.js") } : nil
    guard
      var argv = GuiLaunchCommand.argv(
        GuiArgvInput(
          agent: agent, realCwd: realCwd, launch: launch, resume: resume, piExtensionPath: piExtension,
          claudeSettingsPath: hookSet?.settingsPath, claudeVersion: version)),
      !argv.isEmpty
    else { throw GuiLaunchFailure(String(localized: "这个智能体只能用 CLI")) }
    var env = base
    for variable in GuiLaunchCommand.env(agent, permission: launch.permission) { env[variable.name] = variable.value }
    for (name, value) in hookSet?.env ?? [:] { env[name] = value }
    // Mandatory (PRD F23 / §6.17): the GUI's own label, not the `sdk-cli` one -p would otherwise report.
    if claude { env["CLAUDE_CODE_ENTRYPOINT"] = "wavi" }
    let home = AgentsInstalled.home(base)
    // An agent that is only an app bundle's launcher runs by its absolute path when PATH lacks it.
    if agent.spec.fallbackPaths != nil, argv[0] == agent.spec.binary,
      let path = AgentsInstalled.agentBinaryPath(agent, loginPath, home: home)
    {
      argv[0] = path
    }
    if !durable {
      // AgentProcess runs no shell: the binary by its path, with the login shell's PATH.
      if !argv[0].hasPrefix("/") {
        guard let path = AgentsInstalled.executableOnPath(loginPath, argv[0]) else {
          throw GuiLaunchFailure(String(localized: "找不到 \(argv[0])"))
        }
        argv[0] = path
      }
      if !loginPath.isEmpty { env["PATH"] = loginPath }
    }
    let (command, args) = GuiLaunchCommand.command(argv)
    // Claude's hooks carry its status only when they reach this app: through the daemon's hook socket, for a process
    // the daemon hosts. Otherwise the status comes from the stream, so it is never reported twice.
    let synthStatus = claude && (hookSet == nil || !durable)
    return PreparedLaunch(command: command, args: args, env: env, binary: argv[0], synthStatus: synthStatus)
  }

  /// The earlier conversation `agentSessionId` names, from the agent's own transcript (Claude, Codex, Pi).
  static func history(_ agent: CliAgent, cwd: String, agentSessionId: String) async -> [ChatItem]? {
    let env = ProcessInfo.processInfo.environment
    let home = AgentsInstalled.home(env)
    let dirs = GuiHistoryPaths.defaultAgentDataDirs(env: env, home: home)
    switch agent {
    case .claude:
      guard let path = GuiHistory.claudeTranscriptFor(cwd, agentSessionId: agentSessionId, dirs: dirs) else {
        return nil
      }
      return await GuiHistory.readTranscript(TranscriptSource(agent: .claude, path: path), lang: lang)
    case .codex:
      guard let path = await GuiHistory.codexRolloutFor(agentSessionId, codexHome: dirs.codexHome) else { return nil }
      return await GuiHistory.readTranscript(TranscriptSource(agent: .codex, path: path), lang: lang)
    case .pi:
      let sessions = GuiHistoryPaths.piSessionsDir(env: env, home: home)
      guard let path = await GuiHistory.piSessionFileFor(agentSessionId, sessionsDir: sessions, cwd: cwd) else {
        return nil
      }
      return await GuiHistory.readPiHistory(path, cwd: cwd, lang: lang)
    default:
      return nil
    }
  }

  /// A picture sent with a message, inline; nil for one too big or of a type the agents do not take (it then goes as
  /// its path).
  static func image(_ path: String) async -> ImageBlock? {
    await Task.detached { () -> ImageBlock? in
      guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size <= maxImageBytes,
        let data = FileManager.default.contents(atPath: path), let type = Remote.sniffPhoto(data)
      else { return nil }
      let media: String? =
        switch type {
        case .jpg: "image/jpeg"
        case .png: "image/png"
        case .gif: "image/gif"
        case .webp: "image/webp"
        case .heic: nil
        }
      return media.map { ImageBlock(mediaType: $0, data: data.base64EncodedString()) }
    }.value
  }

  /// The language of what the session says above its composer.
  static var lang: Lang { Bundle.main.preferredLocalizations.first == "en" ? .en : .zh }

  /// `claude --version` (agents-installed.ts `agentVersion`), once per run; nil when it gives none within 5 s.
  private static func claudeVersion(_ loginPath: String, env: [String: String]) async -> String? {
    if let known = version { return known }
    guard let binary = AgentsInstalled.agentBinaryPath(.claude, loginPath, home: AgentsInstalled.home(env)) else {
      return nil
    }
    var runEnv = env
    runEnv["NO_COLOR"] = "1"
    runEnv["CI"] = "1"
    let ran = await ProcessRunner.run(
      binary, ["--version"], RunOptions(cwd: NSHomeDirectory(), env: runEnv, timeoutMs: 5000, lang: lang))
    let found = (ran.stdout + ran.stderr).firstMatch(of: /\bv?(\d+\.\d+(?:\.\d+)?(?:[-+][0-9A-Za-z.-]+)?)\b/)
      .map { String($0.1) }
    version = found
    return found
  }

  private static var version: String?
}
