// Launch preparation against src/main/hooks/index.ts and its helpers (settings.ts, codex-config.ts, cli-adapters.ts,
// shell-agents.ts, user-statusline.ts). Samples/electron-hooks.json is what Electron's own builders printed for the same
// inputs: those five files copied as they are, with their `@shared` imports stubbed (shellQuote / tomlString copied from
// src/shared/agent-launch.ts), run under Node 24 with --experimental-transform-types. Real files in a temporary profile;
// the hook scripts are the repository's resources/hooks; the daemon socket and the Codex probe are stubbed.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private let repoHooks = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("resources/hooks").path
private let appScript = "/Applications/Wavi.app/Contents/Resources/hooks/tr-hook.sh"

private func strings(_ json: OrderedJSON) -> [String] { json.array?.compactMap(\.string) ?? [] }

private func stringMap(_ json: OrderedJSON) -> [String: String] {
  Dictionary(uniqueKeysWithValues: json.object?.entries.compactMap { e in e.value.string.map { (e.key, $0) } } ?? [])
}

/// `{ key: currentHash }` for every event, as `hooks/list` reports our session-flag hooks.
private func allHashes() -> JSONObject {
  JSONObject(
    HookSettings.codexEvents.enumerated().map { i, event in
      (
        "/<session-flags>/config.toml:\(HookSettings.snake(event)):0:0",
        .string("sha256:" + String(repeating: "\(i)", count: 64))
      )
    })
}

@Suite struct HookSettingsTests {
  @Test func claudeSettingsFileIsElectronsByteForByte() throws {
    #expect(HookSettings.claudeSettingsText(hookScript: appScript) == (try electronText("claude")))
  }

  @Test func codexOverridesAndTrustPinAreElectrons() throws {
    #expect(HookSettings.codexHookOverrides(hookScript: appScript) == strings(try electron("codex")))
    let hashes = JSONObject([
      ("/<session-flags>/config.toml:stop:0:0", .string("sha256:" + String(repeating: "a", count: 64))),
      ("k2", .string("sha256:" + String(repeating: "b", count: 64))),
    ])
    #expect(HookSettings.codexTrustOverride(hashes) == (try electronText("trust")))
    #expect(HookSettings.codexTrustOverride(JSONObject()) == nil)
  }

  @Test func sessionFlagHashesKeepOnlyOurHooksAndNeedEveryEvent() throws {
    let list = try #require(
      OrderedJSON.parse(
        #"{"data":[{"hooks":[{"key":"/Users/x/.codex/hooks.json:stop:0:0","source":"user","currentHash":"sha256:\#(String(repeating: "c", count: 64))"},{"key":"k","source":"sessionFlags","currentHash":"md5:abc"},{"key":"/<session-flags>/config.toml:stop:0:0","source":"sessionFlags","currentHash":"sha256:\#(String(repeating: "d", count: 64))"}]}]}"#
      ))
    #expect(HookSettings.sessionFlagHashes(list).keys == ["/<session-flags>/config.toml:stop:0:0"])
    #expect(HookSettings.sessionFlagHashes(nil).isEmpty)
    #expect(HookSettings.coversAllEvents(allHashes()))
    var partial = allHashes()
    partial["/<session-flags>/config.toml:pre_tool_use:0:0"] = nil
    #expect(!HookSettings.coversAllEvents(partial))
  }

  @Test func geminiAndQwenDefaultsAreElectrons() throws {
    #expect(
      HookSettings.cliDefaults(.gemini, hookScript: appScript, admin: nil).stringify(indent: 2)
        == (try electronText("gemini")))
    let admin = OrderedJSON.parse(#"{"model":"x","hooks":{"Stop":[{"matcher":"a","hooks":[]}],"Other":1},"z":2}"#)?
      .object
    #expect(
      HookSettings.cliDefaults(.qwen, hookScript: appScript, admin: admin).stringify(indent: 2)
        == (try electronText("qwenAdmin")))
    let commented = HookSettings.readAdminDefaults("/x") { _ in "// admin\n  // more\n{\"a\": 1}\n" }
    #expect(commented == JSONObject([("a", .number(1))]))
    let paths = try #require(HookSettings.paths(.qwen))
    #expect(
      HookSettings.adminDefaultsPath(paths, env: [:]) == "/Library/Application Support/QwenCode/system-defaults.json")
    #expect(
      HookSettings.adminDefaultsPath(paths, env: ["QWEN_CODE_SYSTEM_SETTINGS_PATH": "/etc/qwen/settings.json"])
        == "/etc/qwen/system-defaults.json")
  }

  @Test func shimFilesAndShellEnvironmentAreElectrons() throws {
    #expect(AgentShims.shimFile(.claude, script: "/x/agent-shim.sh") == (try electronText("shim")))
    #expect(AgentShims.zshEnv == (try electronText("zsh")))
    #expect(AgentShims.fishConf == (try electronText("fish")))
    let dirs = ShimDirs(root: "/root/agent-shims")
    let zsh = AgentShims.shellIntegrationEnv(
      shell: "/bin/zsh", base: ["PATH": "/usr/bin::/root/agent-shims/bin:/bin", "ZDOTDIR": "/u"], dirs: dirs)
    #expect(zsh == stringMap(try electron("zshEnv")))
    #expect(
      AgentShims.shellIntegrationEnv(shell: "/opt/homebrew/bin/fish", base: [:], dirs: dirs)
        == stringMap(try electron("fishEnv")))
    #expect(AgentShims.agents == [.claude, .codex])
  }

  @Test func userStatusLineFollowsClaudesPrecedence() {
    let files = [
      "/p/.claude/settings.local.json": #"{"model":"x"}"#,
      "/p/.claude/settings.json": #"{"statusLine":{"type":"command","command":"  my-line  "}}"#,
      "/h/.claude/settings.json": #"{"statusLine":{"type":"command","command":"home-line"}}"#,
    ]
    let read: (String) -> String? = { files[$0] }
    #expect(UserStatusLine.resolve(cwd: "/p", home: "/h", configDir: nil, readFile: read) == "my-line")
    #expect(UserStatusLine.resolve(cwd: "~/q", home: "/h", configDir: nil, readFile: read) == "home-line")
    #expect(UserStatusLine.resolve(cwd: "/p", home: "/h", configDir: "/c", readFile: { _ in nil }) == nil)
    let own = #"{"statusLine":{"type":"command","command":"sh /x/tr-statusline.sh"}}"#
    #expect(UserStatusLine.resolve(cwd: "/p", home: "/h", configDir: nil, readFile: { _ in own }) == nil)
  }
}

@MainActor
private final class LaunchFixture {
  let root: String
  let profile: String
  let project: String
  let relay: HookRelay
  let launcher: HookLauncher
  let endpoint = HookEndpointInfo(socketPath: "/tmp/wavi-test-hooks.sock", token: "tok", permissionRelayMs: 125_000)

  /// `claudeFunction`: what the login shell prints for the `claude` function probe.
  init(socket: Bool = true, codexHashes: JSONObject? = allHashes(), claudeFunction: String = "") throws {
    root =
      FileManager.default.temporaryDirectory.appendingPathComponent("wavi-hooks-\(UUID().uuidString.prefix(8))").path
    profile = (root as NSString).appendingPathComponent("profile")
    project = (root as NSString).appendingPathComponent("project")
    try FileManager.default.createDirectory(
      atPath: (project as NSString).appendingPathComponent(".claude"), withIntermediateDirectories: true)
    try Data(#"{"statusLine":{"type":"command","command":"my-line"}}"#.utf8)
      .write(to: URL(fileURLWithPath: (project as NSString).appendingPathComponent(".claude/settings.json")))
    relay = HookRelay(endpoint: endpoint, lang: .zh, scheduler: ManualScheduler())
    let missing = (root as NSString).appendingPathComponent("no-admin.json")
    let env = [
      "SHELL": "/bin/zsh", "GEMINI_CLI_SYSTEM_DEFAULTS_PATH": missing, "QWEN_CODE_SYSTEM_DEFAULTS_PATH": missing,
    ]
    launcher = HookLauncher(
      endpoint: endpoint, profileDir: profile, hooksDir: repoHooks, relay: relay, environment: env,
      home: (root as NSString).appendingPathComponent("home"), socketAnswers: { _ in socket },
      codexProbe: { _, _ in
        guard let codexHashes else {
          throw CodexProbeError(.notInstalled, "codex was not found on PATH in a login shell")
        }
        return codexHashes
      }, claudeFunctionProbe: { _ in claudeFunction })
  }

  func ready(_ kind: AgentKind, _ session: String) async throws -> AgentLaunchHooks {
    let result = await launcher.prepareAgent(kind, sessionId: session, cwd: project)
    guard case .ready(let hooks) = result else {
      Issue.record("not ready: \(result)")
      throw CancellationError()
    }
    return hooks
  }

  func mode(_ path: String) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }
}

@MainActor
@Suite struct HookLauncherTests {
  @Test func claudeGetsTheSettingsFileTheHookEnvironmentAndItsUsersStatusLine() async throws {
    let f = try LaunchFixture()
    let hooks = try await f.ready(.agent(.claude), "s1")
    let settings = (f.profile as NSString).appendingPathComponent("daemon/claude-settings.json")
    #expect(hooks.settingsPath == settings && hooks.codexConfig == nil && hooks.extraArgs == nil)
    #expect(
      hooks.env == [
        "TR_SESSION_ID": "s1", "TR_HOOK_SOCK": f.endpoint.socketPath, "TR_HOOK_TOKEN": "tok",
        "TR_USER_STATUSLINE": "my-line",
      ])
    let script = (repoHooks as NSString).appendingPathComponent("tr-hook.sh")
    #expect(
      try String(contentsOfFile: settings, encoding: .utf8) == HookSettings.claudeSettingsText(hookScript: script))
    #expect(f.mode(settings) == 0o600)
    #expect(FileManager.default.fileExists(atPath: script))
    #expect(f.relay.isAttached("s1"))
    let argv = try AgentLaunch.argv(
      .claude, realCwd: f.project, options: hooks.applied(to: AgentLaunchOptions(model: "opus")))
    #expect(argv == ["claude", "--settings", settings, "--model", "opus"])
  }

  @Test func aClaudeFunctionWithItsOwnSettingsGetsOneFileWithBoth() async throws {
    // The function's `--settings` comes after the call's arguments: it would win, so the launch skips the function.
    let userFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("wavi-user-\(UUID().uuidString.prefix(8)).json").path
    defer { try? FileManager.default.removeItem(atPath: userFile) }
    let userSettings =
      #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"#
      + #""permissions":{"allow":["Read"]},"statusLine":{"type":"command","command":"their-line"}}"#
    try userSettings.write(toFile: userFile, atomically: true, encoding: .utf8)
    let probe =
      "rc noise\n__WAVI_CLAUDE_FUNCTION__\nclaude () {\n\tcommand claude \"$@\" --settings \(userFile)\n}\n"
      + "__WAVI_CLAUDE_FUNCTION_END__\n"
    let f = try LaunchFixture(claudeFunction: probe)
    let hooks = try await f.ready(.agent(.claude), "s1")
    let path = try #require(hooks.settingsPath)
    let daemonDir = (f.profile as NSString).appendingPathComponent("daemon")
    #expect(path.hasPrefix(daemonDir + "/claude-settings-") && path.hasSuffix(".json"))
    #expect(hooks.skipShellFunction && hooks.env["TR_USER_STATUSLINE"] == "their-line")
    #expect(f.mode(path) == 0o600)
    let merged = try #require(OrderedJSON.parse(try String(contentsOfFile: path, encoding: .utf8)))
    #expect(merged["model"]?.string == "opus")
    let stop = merged["hooks"]?["Stop"]?.array ?? []
    #expect(stop.count == 2 && stop.first?["hooks"]?.array?.first?["command"]?.string == "say done")
    #expect(merged["hooks"]?["SessionStart"] != nil)
    #expect(merged["permissions"]?["allow"]?.array?.compactMap(\.string) == ["Read", "Bash(wavi:*)"])
    #expect(merged["statusLine"]?["command"]?.string?.contains("tr-statusline.sh") == true)
    let args = try AgentLaunch.shellArgs(
      .agent(.claude), realCwd: f.project, shell: "/bin/zsh", options: hooks.applied(to: AgentLaunchOptions()))
    #expect(args.last?.contains("then command 'claude' '--settings' '\(path)'") == true)

    // Its `--settings` before the arguments: our file is last anyway, the function runs.
    let before = try LaunchFixture(
      claudeFunction: "__WAVI_CLAUDE_FUNCTION__\n"
        + "claude() { command claude --settings '{\"model\":\"sonnet\"}' \"$@\"; }\n__WAVI_CLAUDE_FUNCTION_END__")
    let inline = try await before.ready(.agent(.claude), "s2")
    #expect(!inline.skipShellFunction)
    let inlinePath = try #require(inline.settingsPath)
    let inlineMerged = try #require(OrderedJSON.parse(try String(contentsOfFile: inlinePath, encoding: .utf8)))
    #expect(inlineMerged["model"]?.string == "sonnet" && inlineMerged["hooks"]?["Stop"] != nil)
    #expect(inline.env["TR_USER_STATUSLINE"] == "my-line")

    // No function, or one whose settings cannot be read: the plain hooks file, as before.
    let plain = try await LaunchFixture().ready(.agent(.claude), "s3")
    #expect(plain.settingsPath?.hasSuffix("daemon/claude-settings.json") == true && !plain.skipShellFunction)
    let unreadable = try await LaunchFixture(
      claudeFunction: "__WAVI_CLAUDE_FUNCTION__\nclaude() { command claude --settings $SOMEWHERE/x.json \"$@\"; }\n"
        + "__WAVI_CLAUDE_FUNCTION_END__"
    ).ready(.agent(.claude), "s4")
    #expect(unreadable.settingsPath?.hasSuffix("daemon/claude-settings.json") == true)
  }

  @Test func codexGetsTheHookOverridesAndTheTrustPinAsDashC() async throws {
    let f = try LaunchFixture()
    let hooks = try await f.ready(.agent(.codex), "s2")
    let script = (repoHooks as NSString).appendingPathComponent("tr-hook.sh")
    let expected = HookSettings.codexHookOverrides(hookScript: script) + [HookSettings.codexTrustOverride(allHashes())!]
    #expect(hooks.codexConfig == expected && hooks.settingsPath == nil)
    #expect(hooks.env == ["TR_SESSION_ID": "s2", "TR_HOOK_SOCK": f.endpoint.socketPath, "TR_HOOK_TOKEN": "tok"])
    let argv = try AgentLaunch.argv(.codex, realCwd: "/work", options: hooks.applied(to: AgentLaunchOptions()))
    #expect(
      argv
        == ["codex", "-c", "check_for_update_on_startup=false", "-c", #"projects={"/work"={trust_level="trusted"}}"#]
        + expected.flatMap { ["-c", $0] })
    #expect(f.relay.isAttached("s2"))
  }

  @Test func codexWithoutTrustedHooksStartsWithoutThem() async throws {
    let missing = try LaunchFixture(codexHashes: nil)
    #expect(
      await missing.launcher.prepareAgent(.agent(.codex), sessionId: "s", cwd: nil)
        == .unavailable(detail: "codex was not found on PATH in a login shell"))
    #expect(!missing.relay.isAttached("s"))
    var partial = allHashes()
    partial["/<session-flags>/config.toml:stop:0:0"] = nil
    let short = try LaunchFixture(codexHashes: partial)
    #expect(
      await short.launcher.prepareAgent(.agent(.codex), sessionId: "s", cwd: nil)
        == .unavailable(detail: "codex did not report trust hashes for every hook event"))
  }

  @Test func geminiQwenAndPiGetTheirAdapters() async throws {
    let f = try LaunchFixture()
    let script = (repoHooks as NSString).appendingPathComponent("tr-hook.sh")
    let gemini = try await f.ready(.agent(.gemini), "g")
    let geminiFile = (f.profile as NSString).appendingPathComponent("daemon/gemini-defaults.json")
    #expect(gemini.env["GEMINI_CLI_SYSTEM_DEFAULTS_PATH"] == geminiFile && gemini.extraArgs == ["--skip-trust"])
    #expect(
      try String(contentsOfFile: geminiFile, encoding: .utf8)
        == HookSettings.cliDefaults(.gemini, hookScript: script, admin: nil).stringify(indent: 2))
    #expect(f.mode(geminiFile) == 0o600)
    let qwen = try await f.ready(.agent(.qwen), "q")
    #expect(
      qwen.env["QWEN_CODE_SYSTEM_DEFAULTS_PATH"]
        == (f.profile as NSString).appendingPathComponent("daemon/qwen-defaults.json"))
    #expect(qwen.extraArgs == nil)
    let pi = try await f.ready(.agent(.pi), "p")
    let piExtension = (repoHooks as NSString).appendingPathComponent("wavi-pi.js")
    #expect(pi.extraArgs == ["-e", piExtension] && FileManager.default.fileExists(atPath: piExtension))
    #expect(pi.env == ["TR_SESSION_ID": "p", "TR_HOOK_SOCK": f.endpoint.socketPath, "TR_HOOK_TOKEN": "tok"])
    #expect(
      try AgentLaunch.argv(.pi, realCwd: "/w", options: pi.applied(to: AgentLaunchOptions())).starts(with: [
        "pi", "-e", piExtension,
      ]))
  }

  @Test func agentsWithoutHooksAndPlainTerminalsGetNone() async throws {
    let f = try LaunchFixture()
    for agent in CliAgent.allCases where !agent.hasHooks {
      #expect(await f.launcher.prepareAgent(.agent(agent), sessionId: "x", cwd: nil) == AgentHookLaunch.none)
    }
    #expect(await f.launcher.prepareAgent(.shell, sessionId: "x", cwd: nil) == AgentHookLaunch.none)
    #expect(!f.relay.isAttached("x"))
  }

  @Test func aSocketThatDoesNotAnswerMakesHooksUnavailable() async throws {
    let f = try LaunchFixture(socket: false)
    #expect(
      await f.launcher.prepareAgent(.agent(.claude), sessionId: "s", cwd: nil)
        == .unavailable(detail: "the pty daemon hook socket does not answer"))
    #expect(await f.launcher.prepareShell(sessionId: "s", shell: "/bin/zsh", base: [:], cwd: nil) == nil)
  }

  @Test func aPlainTerminalGetsTheShimsFirstOnPathAndTheHookVariables() async throws {
    let f = try LaunchFixture()
    let env = try #require(
      await f.launcher.prepareShell(sessionId: "t", shell: "/bin/zsh", base: ["PATH": "/usr/bin:/bin"], cwd: f.project))
    let shims = (f.profile as NSString).appendingPathComponent("agent-shims")
    let bin = (shims as NSString).appendingPathComponent("bin")
    let script = (repoHooks as NSString).appendingPathComponent("tr-hook.sh")
    let codexFile = (shims as NSString).appendingPathComponent("codex-config")
    #expect(
      env == [
        "WAVI_SHIM_DIR": bin, "PATH": "\(bin):/usr/bin:/bin",
        "ZDOTDIR": (shims as NSString).appendingPathComponent("zsh"),
        "TR_SESSION_ID": "t", "TR_HOOK_SOCK": f.endpoint.socketPath, "TR_HOOK_TOKEN": "tok", "TR_HOOK_SCRIPT": script,
        "TR_CLAUDE_SETTINGS": (f.profile as NSString).appendingPathComponent("daemon/claude-settings.json"),
        "TR_CODEX_CONFIG": codexFile, "TR_USER_STATUSLINE": "my-line",
      ])
    let shim = (bin as NSString).appendingPathComponent("claude")
    #expect(
      try String(contentsOfFile: shim, encoding: .utf8)
        == AgentShims.shimFile(.claude, script: (repoHooks as NSString).appendingPathComponent("agent-shim.sh")))
    #expect(f.mode(shim) == 0o755)
    let overrides =
      HookSettings.codexHookOverrides(hookScript: script) + [HookSettings.codexTrustOverride(allHashes())!]
    #expect(try String(contentsOfFile: codexFile, encoding: .utf8) == overrides.joined(separator: "\n") + "\n")
    #expect(f.relay.isAttached("t"))
  }

  @Test func theDaemonConnectionHandsRelayedHooksToTheApp() {
    // The hook handler type the app sets on DaemonConnection is the relay's own.
    let relay = HookRelay(endpoint: nil, lang: .en, scheduler: ManualScheduler())
    let handler: (RelayedHook, @escaping HookReply) -> Void = { relay.handle($0, reply: $1) }
    var answer: (Int, String)?
    handler(RelayedHook(sessionId: "nobody", event: "Stop", agent: "claude", payload: .null)) { answer = ($0, $1) }
    #expect(answer?.0 == 404 && answer?.1 == "")
  }
}

@Test func theLaunchMarkerKeyIsMadeOnceAndKeptPrivate() throws {
  let profile = FileManager.default.temporaryDirectory
    .appendingPathComponent("wavi-key-\(UUID().uuidString.prefix(8))").path
  defer { try? FileManager.default.removeItem(atPath: profile) }
  let key = try #require(LaunchMarkerKey.load(profileDir: profile))
  #expect(key.count == 32)
  #expect(LaunchMarkerKey.load(profileDir: profile) == key)
  let path = (profile as NSString).appendingPathComponent(LaunchMarkerKey.fileName)
  let mode = (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
  #expect(mode == 0o600)
  // A file that is not a key is never replaced (every live session's token comes from it): no key, the file as it was.
  try "junk".write(toFile: path, atomically: true, encoding: .utf8)
  #expect(LaunchMarkerKey.load(profileDir: profile) == nil)
  #expect(try String(contentsOfFile: path, encoding: .utf8) == "junk")
}

@MainActor
@Test func launchRecordsOutliveTheRunAndStayPrivate() throws {
  let profile = FileManager.default.temporaryDirectory
    .appendingPathComponent("wavi-records-\(UUID().uuidString.prefix(8))").path
  defer { try? FileManager.default.removeItem(atPath: profile) }
  let records = LaunchRecords(profileDir: profile)
  records.launched("a", .init(signed: true, settings: "/d/claude-settings-1.json"))
  records.launched("b", .init(signed: false))
  let next = LaunchRecords(profileDir: profile)
  #expect(next.signed("a") && !next.signed("b") && !next.signed("never"))
  #expect(next.settingsInUse == ["/d/claude-settings-1.json"])
  next.forget("a")
  #expect(LaunchRecords(profileDir: profile).records == ["b": .init(signed: false)])
  let path = (profile as NSString).appendingPathComponent(LaunchRecords.fileName)
  let mode = (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
  #expect(mode == 0o600)
}

@Test func mergedSettingsNoOpenSessionReadsAreDeleted() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-sweep-\(UUID().uuidString.prefix(8))")
    .path
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: dir) }
  func file(_ name: String) -> String { (dir as NSString).appendingPathComponent(name) }
  for name in [
    "claude-settings.json", "claude-settings-aaa.json", "claude-settings-bbb.json", "claude-settings-new.json",
  ] {
    try "{}".write(toFile: file(name), atomically: true, encoding: .utf8)
  }
  let old = Date().addingTimeInterval(-3600)
  for name in ["claude-settings-aaa.json", "claude-settings-bbb.json"] {
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file(name))
  }
  HookLauncher.sweepMergedSettings(dir: dir, keep: [file("claude-settings-aaa.json")])
  let left = try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
  // Ours stays, the one in use stays, the one just written stays; the old unused copy goes.
  #expect(left == ["claude-settings-aaa.json", "claude-settings-new.json", "claude-settings.json"])
}
