// The per-launch hook definitions Wavi hands each CLI (PRD §6.2, §6.6, §6.7), without writing the user's own config:
// Claude's hooks-only `--settings` file (src/main/hooks/settings.ts), Codex's `-c` overrides and their trust pin
// (codex-config.ts), and the Gemini / Qwen system defaults file (cli-adapters.ts). Every command runs
// `/bin/sh <script>`, so a lost executable bit cannot silently disable the hooks (spike §1: status 126). JSON is built
// as OrderedJSON so the files come out byte for byte as Electron's `JSON.stringify` writes them.
import Foundation
import WaviKit

enum HookSettings {
  /// The Claude hook events the app listens to (`CLAUDE_HOOK_EVENTS`).
  static let claudeEvents = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest",
    "Notification", "Stop", "StopFailure", "SessionEnd",
    // A subagent finished: nothing of it waits on the user any more (two dialogs up at once, PRD §3.1).
    "SubagentStop",
    // Agent teams (PRD §6.20): a teammate took up a message / ended its turn.
    "SubagentStart", "TeammateIdle",
  ]

  /// Codex 0.142.5 events we listen to (`CODEX_HOOK_EVENTS`).
  static let codexEvents = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop",
  ]

  static let geminiEvents = [
    "SessionStart", "BeforeAgent", "BeforeTool", "AfterTool", "Notification", "AfterAgent", "SessionEnd",
  ]
  static let qwenEvents = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest",
    "Notification", "Stop", "StopFailure", "SessionEnd",
  ]

  /// Seconds. PermissionRequest outlives the app's own 120 s hold; the rest are fire-and-forget.
  static let permissionTimeoutS = 130.0
  static let defaultTimeoutS = 10.0

  static func timeout(_ event: String) -> Double { event == "PermissionRequest" ? permissionTimeoutS : defaultTimeoutS }

  static func hookCommand(_ script: String, _ event: String, _ agent: String) -> String {
    "/bin/sh \(AgentLaunch.shellQuote(script)) \(event) \(agent)"
  }

  /// The statusLine relay sits next to the hook relay (`statusLineScriptPath`).
  static func statusLineScript(_ hookScript: String) -> String { sibling(hookScript, "tr-statusline.sh") }

  /// Pi's extension (`piExtensionPath`).
  static func piExtension(_ hookScript: String) -> String { sibling(hookScript, "wavi-pi.js") }

  static func sibling(_ path: String, _ name: String) -> String {
    ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
  }

  static func object(_ entries: [(String, OrderedJSON)]) -> OrderedJSON { .object(JSONObject(entries)) }

  // MARK: Claude

  /// `buildClaudeHookSettings`: the hooks, our statusLine relay (it chains the user's own, PRD F11), the
  /// cross-session inbox Wavi's reports arrive through (PRD F21, §6.14) and `wavi` without an extra prompt.
  static func claudeSettings(hookScript: String) -> OrderedJSON {
    var hooks = JSONObject()
    for event in claudeEvents {
      let hook = object([
        ("type", .string("command")), ("command", .string(hookCommand(hookScript, event, "claude"))),
        ("timeout", .number(timeout(event))),
      ])
      hooks[event] = .array([object([("hooks", .array([hook]))])])
    }
    let statusLine = "/bin/sh \(AgentLaunch.shellQuote(statusLineScript(hookScript)))"
    return object([
      ("hooks", .object(hooks)),
      ("statusLine", object([("type", .string("command")), ("command", .string(statusLine))])),
      ("crossSessionInbound", .string("accept")),
      ("permissions", object([("allow", .array([.string("Bash(wavi:*)")]))])),
    ])
  }

  /// The settings file's text: `JSON.stringify(settings, null, 2)`.
  static func claudeSettingsText(hookScript: String) -> String {
    claudeSettings(hookScript: hookScript).stringify(indent: 2)
  }

  // MARK: Codex

  /// The `hooks.<Event>=[…]` overrides, one `-c` each (`buildCodexHookOverrides`).
  static func codexHookOverrides(hookScript: String) -> [String] {
    codexEvents.map { event in
      let command = AgentLaunch.tomlString(hookCommand(hookScript, event, "codex"))
      return "hooks.\(event)=[{hooks=[{type=\"command\",command=\(command),timeout=\(Int(timeout(event)))}]}]"
    }
  }

  /// The `hooks.state={…}` override pinning exactly these hashes as trusted; nil when there is nothing to trust.
  static func codexTrustOverride(_ hashes: JSONObject) -> String? {
    let entries = hashes.entries.compactMap { entry in entry.value.string.map { (entry.key, $0) } }
    guard !entries.isEmpty else { return nil }
    let pins = entries.map { "\(AgentLaunch.tomlString($0.0))={trusted_hash=\(AgentLaunch.tomlString($0.1))}" }
    return "hooks.state={\(pins.joined(separator: ","))}"
  }

  /// Our hooks out of a `hooks/list` result: the `sessionFlags` source is what `-c` produces, so the user's own hooks,
  /// project hooks and plugins are never touched. `{ key: currentHash }` in the order Codex listed them.
  static func sessionFlagHashes(_ listResult: OrderedJSON?) -> JSONObject {
    var hashes = JSONObject()
    for entry in listResult?["data"]?.array ?? [] {
      for hook in entry["hooks"]?.array ?? [] {
        guard hook["source"]?.string == "sessionFlags", let key = hook["key"]?.string,
          let hash = hook["currentHash"]?.string, isSha256(hash)
        else { continue }
        hashes[key] = .string(hash)
      }
    }
    return hashes
  }

  /// `/^sha256:[0-9a-f]{64}$/`
  static func isSha256(_ hash: String) -> Bool {
    let units = Array(hash.utf8)
    let prefix = Array("sha256:".utf8)
    guard units.count == prefix.count + 64, units.starts(with: prefix) else { return false }
    return units.dropFirst(prefix.count).allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  /// Whether `hashes` covers every event we configured (a partial result would leave some hooks untrusted).
  static func coversAllEvents(_ hashes: JSONObject) -> Bool {
    codexEvents.allSatisfy { event in hashes.keys.contains { $0.hasSuffix(":\(snake(event)):0:0") } }
  }

  /// `PreToolUse` -> `pre_tool_use` (the event segment of a hook key).
  static func snake(_ event: String) -> String {
    var out = ""
    for (i, c) in event.enumerated() {
      if c.isASCII && c.isUppercase {
        if i > 0 { out += "_" }
        out += c.lowercased()
      } else {
        out.append(c)
      }
    }
    return out
  }

  // MARK: Gemini and Qwen

  /// The variables that point at each CLI's system settings and defaults files, and their macOS default folder.
  struct CliPaths {
    var defaults: String
    var settings: String
    var dir: String
    var file: String
  }

  static func paths(_ agent: CliAgent) -> CliPaths? {
    switch agent {
    case .gemini:
      CliPaths(
        defaults: "GEMINI_CLI_SYSTEM_DEFAULTS_PATH", settings: "GEMINI_CLI_SYSTEM_SETTINGS_PATH",
        dir: "/Library/Application Support/GeminiCli", file: "gemini-defaults.json")
    case .qwen:
      CliPaths(
        defaults: "QWEN_CODE_SYSTEM_DEFAULTS_PATH", settings: "QWEN_CODE_SYSTEM_SETTINGS_PATH",
        dir: "/Library/Application Support/QwenCode", file: "qwen-defaults.json")
    default: nil
    }
  }

  /// The machine-wide defaults file the CLI would read without our variable (the user's own override of it first).
  static func adminDefaultsPath(_ paths: CliPaths, env: [String: String]) -> String {
    if let own = env[paths.defaults], !own.isEmpty { return own }
    let settings = env[paths.settings].flatMap { $0.isEmpty ? nil : $0 }
    let dir = settings.map { ($0 as NSString).deletingLastPathComponent } ?? paths.dir
    return (dir as NSString).appendingPathComponent("system-defaults.json")
  }

  /// The administrator's defaults (JSON, whole-line `//` comments allowed); nil when missing, unreadable or not an
  /// object.
  static func readAdminDefaults(_ path: String, read: (String) -> String?) -> JSONObject? {
    guard let text = read(path) else { return nil }
    let stripped = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      line.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" }).hasPrefix("//") ? "" : String(line)
    }
    return OrderedJSON.parse(stripped.joined(separator: "\n"))?.object
  }

  /// The defaults file: the administrator's settings with our hook definitions appended to their hook arrays.
  /// Timeouts: Gemini counts milliseconds, Qwen seconds. Matchers: `*` (every tool and lifecycle event).
  static func cliDefaults(_ agent: CliAgent, hookScript: String, admin: JSONObject?) -> OrderedJSON {
    let gemini = agent == .gemini
    let theirs = admin?["hooks"]?.object ?? JSONObject()
    var hooks = theirs
    for event in gemini ? geminiEvents : qwenEvents {
      let existing = theirs[event]?.array ?? []
      // Gemini names its hooks (in /hooks); Qwen's schema has no `name`.
      var hook: [(String, OrderedJSON)] = [("type", .string("command"))]
      if gemini { hook.append(("name", .string("wavi"))) }
      hook.append(("command", .string(hookCommand(hookScript, event, agent.rawValue))))
      hook.append(("timeout", .number(gemini ? 10_000 : 10)))
      hooks[event] = .array(existing + [object([("matcher", .string("*")), ("hooks", .array([object(hook)]))])])
    }
    var out = admin ?? JSONObject()
    out["hooks"] = .object(hooks)
    return .object(out)
  }
}
