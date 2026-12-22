// 派活 (PRD F21): the part of src/shared/dispatch.ts that main uses to serve the `wavi` command — the one validation of a
// command both `wavi` and the app share (`parseWaviCommand`), the result format `wavi` reads back, how a message reaches
// each agent (`reportChannelOf`), a leader's launch flags, the one-line system prompt per CLI, and the checks on what a
// window asks main to deliver. The window's side (briefs, reports, notices, the report queue) is not here yet.
// JavaScript semantics where the TS depends on them: lengths in UTF-16 units, `trim()` / `\s` whitespace, JSON key order.
import CryptoKit
import Foundation

public enum DispatchLimits {
  /// User's session → child → grandchild.
  public static let depth = 2
  public static let openChildren = 4
  public static let tree = 8
  public static let task = 20_000
  public static let title = 80
  public static let message = 20_000
  /// What a waiting request gets before it counts as declined.
  public static let confirmMs = 10 * 60_000
  /// How long `wavi` waits for the app's answer before saying Wavi is not answering.
  public static let responseMs = 5_000
  /// The same for `wavi browser …`.
  public static let browserResponseMs = 30_000
  public static let debounceMs = 3_000
  public static let wakesPerHour = 20
  public static let reportBudget = 12_000
  public static let excerpt = 4_000
  public static let readPage = 16_000
}

/// `head`: a new branch off the dispatcher's branch. `snapshot`: a detached copy of its working tree.
public enum WaviBase: String, Hashable, Sendable {
  case head, snapshot
}

/// `--every 30m|2h` · `--daily 09:00` · `--weekdays 09:00` · `--at 14:30|2026-11-12T09:00`.
public enum WaviWhen: Hashable, Sendable {
  case every(minutes: Int)
  case daily(String)
  case weekdays(String)
  case at(String)

  var json: OrderedJSON {
    switch self {
    case .every(let minutes): .fields([("every", .number(Double(minutes)))])
    case .daily(let time): .fields([("daily", .string(time))])
    case .weekdays(let time): .fields([("weekdays", .string(time))])
    case .at(let at): .fields([("at", .string(at))])
    }
  }
}

/// One `wavi browser <op>`; `address` is what the address bar takes (a port, host:port or a URL).
public enum WaviBrowserOp: Hashable, Sendable {
  case open(address: String)
  case reload, snapshot, console, network
  /// `full`: the whole page, not only the viewport (PRD v1.364).
  case screenshot(full: Bool)
  case click(ref: String)
  case type(ref: String, text: String)
  case press(key: String)
  case eval(js: String)
  // PRD v1.364.
  case hover(ref: String)
  case scroll(ScrollTarget)
  case select(ref: String, option: String)
  case upload(ref: String, paths: [String])
  case wait(WaitFor, value: String, timeout: Int?)
  /// accept (with the prompt's text, if given) or dismiss.
  case dialog(accept: Bool, text: String?)
  case appearance(Scheme)
  /// nil: the desktop.
  case device(BrowserRules.Device?, landscape: Bool)
  /// PRD v1.365: what the user should do on the agent's tab.
  case handoff(text: String)

  public enum ScrollTarget: Hashable, Sendable {
    case ref(String)
    case up, down, top, bottom
  }

  public enum WaitFor: String, Hashable, Sendable { case text, gone, url }
  public enum Scheme: String, Hashable, Sendable { case dark, light, system }

  public static let names = [
    "open", "reload", "snapshot", "click", "type", "press", "screenshot", "console", "network", "eval", "hover",
    "scroll", "select", "upload", "wait", "dialog", "appearance", "device", "handoff",
  ]
  public static let handoffMax = 500
  /// `wavi browser wait --timeout`: seconds, inside the 30 s a browser command may take.
  public static let waitDefaultSeconds = 10
  public static let waitMaxSeconds = 25
  public static let uploadMaxFiles = 10
  public static let uploadMaxPath = 4096
  static let scrollEdges: [(String, ScrollTarget)] = [("up", .up), ("down", .down), ("top", .top), ("bottom", .bottom)]
  /// The device names `wavi browser device` takes, the desktop's first.
  public static let deviceNames = ["desktop"] + BrowserRules.Device.allCases.map(\.rawValue)

  var json: OrderedJSON {
    let op = { (name: String, rest: [(String, OrderedJSON?)]) in OrderedJSON.fields([("do", .string(name))] + rest) }
    switch self {
    case .open(let address): return op("open", [("address", .string(address))])
    case .reload: return op("reload", [])
    case .snapshot: return op("snapshot", [])
    case .screenshot(let full): return op("screenshot", [("full", full ? .bool(true) : nil)])
    case .console: return op("console", [])
    case .network: return op("network", [])
    case .click(let ref): return op("click", [("ref", .string(ref))])
    case .type(let ref, let text): return op("type", [("ref", .string(ref)), ("text", .string(text))])
    case .press(let key): return op("press", [("key", .string(key))])
    case .eval(let js): return op("eval", [("js", .string(js))])
    case .hover(let ref): return op("hover", [("ref", .string(ref))])
    case .scroll(let target):
      if case .ref(let ref) = target { return op("scroll", [("ref", .string(ref))]) }
      let edge = Self.scrollEdges.first { $0.1 == target }?.0 ?? "down"
      return op("scroll", [("to", .string(edge))])
    case .select(let ref, let option): return op("select", [("ref", .string(ref)), ("option", .string(option))])
    case .upload(let ref, let paths): return op("upload", [("ref", .string(ref)), ("paths", .strings(paths))])
    case .wait(let kind, let value, let timeout):
      return op(
        "wait",
        [("for", .string(kind.rawValue)), ("value", .string(value)), ("timeout", timeout.map { .number(Double($0)) })])
    case .dialog(let accept, let text):
      return op("dialog", [("answer", .string(accept ? "accept" : "dismiss")), ("text", text.map { .string($0) })])
    case .appearance(let scheme): return op("appearance", [("scheme", .string(scheme.rawValue))])
    case .handoff(let text): return op("handoff", [("text", .string(text))])
    case .device(let device, let landscape):
      return op(
        "device", [("device", .string(device?.rawValue ?? "desktop")), ("landscape", landscape ? .bool(true) : nil)])
    }
  }
}

/// A checked `wavi` command, as the window acts on it.
public enum WaviCommand: Hashable, Sendable {
  /// `ui`: `--ui` when given; `card`: `--task <seq>`, the 任务看板 card the session is bound to.
  case run(
    agent: CliAgent, task: String, title: String?, model: String?, base: WaviBase, ui: SessionUi?, card: Int?)
  case send(id: String, text: String)
  case report(text: String)
  /// `all`: a leader's `wavi ls --all`.
  case ls(all: Bool)
  case read(id: String, offset: Int)
  case stop(id: String)
  case adopt(id: String, task: String)
  case tell(text: String)
  case schedule(text: String, when: WaviWhen, title: String?, agent: CliAgent?)
  case schedules
  case unschedule(id: String)
  case taskAdd(title: String, parent: Int?, body: String?)
  case taskUpdate(seq: Int, title: String?, note: String?, done: Bool, cancel: Bool)
  /// `todo`: `wavi task ls --todo`, the project's 待办 root cards in the order the task list takes them (v1.371).
  case taskLs(all: Bool, todo: Bool = false)
  case taskShow(seq: Int)
  case browser(WaviBrowserOp)

  /// The command as the TS app sends it to its window (same keys, same order).
  public var json: OrderedJSON {
    let name: (String) -> (String, OrderedJSON?) = { ("name", .string($0)) }
    let int: (Int?) -> OrderedJSON? = { $0.map { .number(Double($0)) } }
    let str: (String?) -> OrderedJSON? = { $0.map { .string($0) } }
    let yes: (Bool) -> OrderedJSON? = { $0 ? .bool(true) : nil }
    switch self {
    case .run(let agent, let task, let title, let model, let base, let ui, let card):
      return .fields([
        name("run"), ("agent", .string(agent.rawValue)), ("task", .string(task)), ("base", .string(base.rawValue)),
        ("title", str(title)), ("model", str(model)), ("ui", str(ui?.rawValue)), ("card", int(card)),
      ])
    case .send(let id, let text): return .fields([name("send"), ("id", .string(id)), ("text", .string(text))])
    case .report(let text): return .fields([name("report"), ("text", .string(text))])
    case .ls(let all): return .fields([name("ls"), ("all", yes(all))])
    case .read(let id, let offset):
      return .fields([name("read"), ("id", .string(id)), ("offset", .number(Double(offset)))])
    case .stop(let id): return .fields([name("stop"), ("id", .string(id))])
    case .adopt(let id, let task): return .fields([name("adopt"), ("id", .string(id)), ("task", .string(task))])
    case .tell(let text): return .fields([name("tell"), ("text", .string(text))])
    case .schedule(let text, let when, let title, let agent):
      return .fields([
        name("schedule"), ("text", .string(text)), ("when", when.json), ("title", str(title)),
        ("agent", str(agent?.rawValue)),
      ])
    case .schedules: return .fields([name("schedules")])
    case .unschedule(let id): return .fields([name("unschedule"), ("id", .string(id))])
    case .taskAdd(let title, let parent, let body):
      return .fields([name("task-add"), ("title", .string(title)), ("parent", int(parent)), ("body", str(body))])
    case .taskUpdate(let seq, let title, let note, let done, let cancel):
      return .fields([
        name("task-update"), ("seq", .number(Double(seq))), ("title", str(title)), ("note", str(note)),
        ("done", yes(done)), ("cancel", yes(cancel)),
      ])
    case .taskLs(let all, let todo): return .fields([name("task-ls"), ("all", yes(all)), ("todo", yes(todo))])
    case .taskShow(let seq): return .fields([name("task-show"), ("seq", .number(Double(seq)))])
    case .browser(let op): return .fields([name("browser"), ("op", op.json)])
    }
  }

  /// How long `wavi` waits for the answer to this command, and so how long the app may take over it.
  public var responseMs: Int {
    if case .browser = self { return DispatchLimits.browserResponseMs }
    return DispatchLimits.responseMs
  }
}

/// Returned to the agent as text (never thrown), so it can tell a refusal from a broken tool.
public enum WaviFailure: String, CaseIterable, Hashable, Sendable {
  case invalidRequest = "invalid_request"
  case notAllowed = "not_allowed"
  case agentUnavailable = "agent_unavailable"
  case limit, duplicate
  case notFound = "not_found"
  case waviUnavailable = "wavi_unavailable"
  case failed
}

public enum WaviResult: Hashable, Sendable {
  case ok(String)
  case fail(WaviFailure, String)

  /// `{ ok, text }` / `{ ok, failure, text }`, what `wavi` reads from its `res/<id>.json`.
  public var json: OrderedJSON {
    switch self {
    case .ok(let text): .fields([("ok", .bool(true)), ("text", .string(text))])
    case .fail(let failure, let text):
      .fields([("ok", .bool(false)), ("failure", .string(failure.rawValue)), ("text", .string(text))])
    }
  }

  /// What `wavi` prints: the text, failures tagged so the agent can tell them apart.
  public var output: String {
    switch self {
    case .ok(let text): text
    case .fail(let failure, let text): "[\(failure.rawValue)] \(text)"
    }
  }

  public var isOk: Bool {
    if case .ok = self { return true }
    return false
  }
}

/// How a message reaches a session of this kind (PRD F21 覆盖, §6.14).
public enum ReportChannel: String, Hashable, Sendable {
  case claudeInbox = "claude-inbox"
  case codexQueue = "codex-queue"
  case piExtension = "pi-extension"
  case send, manual
}

/// What main found on this machine that keeps an agent from being a leader (PRD F21 v1.198 · 不改代码).
public struct LeaderCheck: Hashable, Sendable {
  /// The user's `$CODEX_HOME/config.toml` sets `sandbox_mode`, so Codex ignores the read-only permission profile.
  public let codexSandboxMode: Bool

  public init(codexSandboxMode: Bool) { self.codexSandboxMode = codexSandboxMode }
}

/// How an agent takes Wavi's dispatch instructions for one launch (PRD F21 v1.380).
public enum InstructionChannel: String, Hashable, Sendable {
  /// Launch flags carry the text (auggie's --rule names a file Wavi writes).
  case args
  /// An environment variable names a file or folder Wavi writes under the session's WAVI_DIR.
  case env
  /// A launch flag names a file Wavi writes under WAVI_DIR.
  case file
  /// No clean channel: the hint starts the first message Wavi sends the session.
  case firstMessage
}

/// What one launch adds to hand an agent Wavi's instructions (PRD F21 v1.380).
public struct InstructionLaunch: Hashable, Sendable {
  public let channel: InstructionChannel
  public let args: [String]
  public let env: [String: String]
  /// Files Wavi writes under the session's WAVI_DIR, relative path to contents.
  public let files: [String: String]

  public init(
    channel: InstructionChannel, args: [String] = [], env: [String: String] = [:], files: [String: String] = [:]
  ) {
    self.channel = channel
    self.args = args
    self.env = env
    self.files = files
  }
}

/// What a leader's launch adds to turn file-editing tools off (PRD F21 v1.380).
public struct LeaderLaunch: Hashable, Sendable {
  public let args: [String]
  public let env: [String: String]
  public let files: [String: String]

  public init(args: [String] = [], env: [String: String] = [:], files: [String: String] = [:]) {
    self.args = args
    self.env = env
    self.files = files
  }
}

/// A window's request to put a message into a session through its agent's own channel.
public struct DeliverRequest: Hashable, Sendable {
  public let sessionId: String
  public let agent: CliAgent
  /// Codex's thread id for `codex queue`.
  public let agentSessionId: String?
  public let text: String
}

/// `no-channel`: the agent has no way in that does not type into its terminal; the window types it or offers 送进去.
public enum DeliverResult: String, Hashable, Sendable {
  case delivered
  case noChannel = "no-channel"
  case failed
}

public enum Dispatch {
  /// The one line the top-level agent gets for its launch (PRD F21 注入).
  public static let systemPrompt =
    "You are running inside Wavi. To hand a self-contained piece of work to another coding agent (Claude Code, Codex, Gemini, Grok, Pi and others), each in its own git worktree, run `wavi` in the shell; run `wavi --skill` first to learn how. Results come back to you as a message. `wavi browser` drives your own tab of the built-in browser in Wavi: after you change a web page, open it there and check it before you call the work done (run `wavi --skill`)."

  /// What Wavi puts at the start of the first message an agent with no launch channel gets (PRD F21 v1.380).
  public static let firstMessageHint =
    "You are running inside Wavi: run `wavi --skill` to learn how to hand work to other agents."

  /// Appended to the launch's system prompt for a project's leader whose editing tools are off (PRD F21 v1.198 · 不改代码).
  public static let leaderPrompt = [
    "You are this project's leader session in Wavi: the user talks to you, and you get their work done through other sessions.",
    "Plan the work, start sessions with `wavi run`, take over the user's own sessions with `wavi adopt`, follow up with `wavi send`, and check results with `wavi ls --all` and `wavi read`; answer your sessions' questions yourself.",
    "Do not change code or files yourself: your file-editing tools are off, and writing files from the shell asks the user.",
    "Bring the user only what needs their decision, with `wavi tell \"<what to decide>\"`, then end your turn. Run `wavi --skill` first.",
  ].joined(separator: " ")

  /// The leader prompt for an agent whose editing tools cannot be turned off: it is told not to change code or files
  /// and to hand that work to other sessions (PRD F21 v1.380).
  public static let leaderPromptInstructionOnly = [
    "You are this project's leader session in Wavi: the user talks to you, and you get their work done through other sessions.",
    "Plan the work, start sessions with `wavi run`, take over the user's own sessions with `wavi adopt`, follow up with `wavi send`, and check results with `wavi ls --all` and `wavi read`; answer your sessions' questions yourself.",
    "Do not change code or files yourself; hand that work to other sessions.",
    "Bring the user only what needs their decision, with `wavi tell \"<what to decide>\"`, then end your turn. Run `wavi --skill` first.",
  ].joined(separator: " ")

  /// Claude Code's file-changing tools, off for a leader.
  public static let leaderClaudeDisallowed = ["Edit", "Write", "NotebookEdit", "MultiEdit"]
  /// The Codex permission profile a leader runs with.
  public static let leaderCodexProfile = "wavi-leader"
  /// Claude's mode for the 自动 权限 a leader launches at (gui-chat.ts `CLAUDE_MODE_OF.auto`).
  static let leaderClaudeMode = "auto"

  // MARK: Agents

  private static let native: [CliAgent: ReportChannel] = [
    .claude: .claudeInbox, .codex: .codexQueue, .pi: .piExtension,
  ]

  /// A vendor's channel: its native one, else typing when its status is exact, else the user's 送进去.
  public static func reportChannel(of agent: CliAgent) -> ReportChannel {
    native[agent] ?? (agent.spec.status == .title ? .manual : .send)
  }

  /// Whether a turn's end is only guessed from the terminal title.
  public static func turnEndEstimated(_ agent: CliAgent) -> Bool { agent.spec.status == .title }

  /// Whether a session of this kind and 界面 can be its project's leader: every terminal agent (PRD F21 v1.380).
  public static func canLead(_ kind: AgentKind, ui: SessionUi = .cli) -> Bool {
    kind.agent != nil && ui != .gui
  }

  /// Who can lead one card of the task board: any terminal agent.
  public static func canLeadCard(_ kind: AgentKind, ui: SessionUi = .cli) -> Bool {
    kind.agent != nil && ui != .gui
  }

  /// Why this agent cannot be the leader here (the new-session panel's agent menu), or nil when it can.
  public static func leaderBlock(_ kind: AgentKind, ui: SessionUi, check: LeaderCheck?, lang: Lang) -> String? {
    if !canLead(kind, ui: ui) {
      return ui == .gui && kind.agent != nil
        ? localized("GUI 会话还不能当 leader", lang) : localized("终端不能当 leader", lang)
    }
    if kind == .agent(.codex), check?.codexSandboxMode == true {
      return localized("config.toml 设了 sandbox_mode", lang)
    }
    return nil
  }

  /// Whether a leader of this agent gets its editing tools turned off on the command line instead of only being
  /// told not to change files (PRD F21 v1.380).
  public static func leaderHardLimited(_ agent: CliAgent) -> Bool {
    switch agent {
    case .claude, .codex, .pi, .grok, .qwen, .codebuddy, .kimi, .copilot, .auggie, .opencode, .kiro: true
    case .gemini, .amp, .cline, .goose, .crush, .cursor, .antigravity, .dsh, .droid: false
    }
  }

  /// The leader prompt for this agent: whether its editing tools are off or only the instructions say so.
  public static func leaderPromptFor(_ agent: CliAgent) -> String {
    leaderHardLimited(agent) ? leaderPrompt : leaderPromptInstructionOnly
  }

  /// How an agent takes Wavi's launch instructions (PRD F21 v1.380).
  public static func instructionChannel(_ agent: CliAgent) -> InstructionChannel {
    switch agent {
    // Launch flags. Sources: claude / codex / pi / grok `--help`; qwen github.com/QwenLM/qwen-code
    // packages/cli/src/config/parse-arguments.ts (--append-system-prompt) and top-level-options.ts;
    // codebuddy codebuddy.ai/docs/cli/cli-reference (--append-system-prompt);
    // auggie docs.augmentcode.com/cli/reference (--rule <path>).
    case .claude, .codex, .pi, .grok, .qwen, .codebuddy, .auggie: .args
    // Environment variables naming a file or folder Wavi writes under WAVI_DIR.
    // copilot docs.github.com/en/copilot/how-tos/copilot-cli/add-custom-instructions
    // (COPILOT_CUSTOM_INSTRUCTIONS_DIRS); opencode opencode.ai/docs/config and
    // github.com/anomalyco/opencode packages/core/src/config.ts + packages/cli/src/server-process.ts
    // (OPENCODE_CONFIG_CONTENT); goose goose-docs.ai/docs/guides/context-engineering/using-persistent-instructions
    // (GOOSE_MOIM_MESSAGE_FILE).
    case .copilot, .opencode, .goose: .env
    // A launch flag naming a file Wavi writes.
    // kimi kimi.com/code/docs/en/kimi-code-cli/customization/agents (--agent-file).
    case .kimi: .file
    // No clean channel: the hint starts the first message Wavi sends the session.
    case .cursor, .gemini, .amp, .kiro, .crush, .antigravity, .dsh, .cline, .droid: .firstMessage
    }
  }

  /// What one launch adds to hand this agent Wavi's instructions, and (for a leader) turn its file-editing tools off.
  /// `waviDir` is the session's own folder outside the worktree; nothing is written to the user's config or the tree.
  public static func instructionLaunch(
    _ agent: CliAgent, text: String, leader: Bool = false, waviDir: String?
  ) -> InstructionLaunch {
    let channel = instructionChannel(agent)
    var args: [String] = []
    var env: [String: String] = [:]
    var files: [String: String] = [:]
    func under(_ name: String) -> String { waviDir.map { $0 + "/" + name } ?? name }
    switch agent {
    case .claude, .pi, .qwen, .codebuddy:
      args = ["--append-system-prompt", text]
    case .codex:
      args = ["-c", "developer_instructions=\(AgentLaunch.tomlString(text))"]
    case .grok:
      args = ["--rules", text]
    case .auggie:
      let name = "wavi-instructions.md"
      files[name] = text
      args = ["--rule", under(name)]
    case .copilot:
      let folder = "copilot-instructions"
      files["\(folder)/AGENTS.md"] = text
      env["COPILOT_CUSTOM_INSTRUCTIONS_DIRS"] = under(folder)
    case .opencode:
      let name = "opencode-instructions.md"
      files[name] = text
      var fields: [(String, OrderedJSON?)] = [("instructions", .strings([under(name)]))]
      if leader {
        // V2 permissions: the edit action covers edit, write and patch (opencode.ai/docs/tools, config schema).
        fields.append(
          (
            "permissions",
            .array([
              .fields([
                ("action", .string("edit")), ("resource", .string("*")), ("effect", .string("deny")),
              ])
            ])
          ))
      }
      env["OPENCODE_CONFIG_CONTENT"] = OrderedJSON.fields(fields).stringify()
    case .goose:
      let name = "goose-instructions.md"
      files[name] = text
      env["GOOSE_MOIM_MESSAGE_FILE"] = under(name)
    case .kimi:
      let name = "kimi-agent.md"
      files[name] = kimiAgentFile(text, disallowEdits: leader)
      // A leader takes --agent-file from leaderLaunch when the two are combined; on its own it is still named here.
      args = leader ? [] : ["--agent-file", under(name)]
    case .cursor, .gemini, .amp, .kiro, .crush, .antigravity, .dsh, .cline, .droid:
      break
    }
    var launch = InstructionLaunch(channel: channel, args: args, env: env, files: files)
    if leader {
      let hard = leaderLaunch(.agent(agent), waviDir: waviDir)
      launch = InstructionLaunch(
        channel: channel, args: launch.args + hard.args,
        env: launch.env.merging(hard.env) { _, new in new },
        files: launch.files.merging(hard.files) { _, new in new })
    }
    return launch
  }

  /// The Kimi custom agent file: frontmatter plus the system prompt as its body. A leader forbids the editing tools.
  private static func kimiAgentFile(_ text: String, disallowEdits: Bool) -> String {
    var lines = ["---", "name: wavi", "description: Wavi instructions"]
    if disallowEdits {
      lines += ["disallowedTools:", "  - Write", "  - Edit"]
    }
    lines += ["---", "", text]
    return lines.joined(separator: "\n")
  }

  /// What a leader's launch adds to turn file-editing tools off, leaving the shell so `wavi run` still works
  /// (PRD F21 v1.380); empty for an agent that cannot lead or is only constrained by instructions.
  public static func leaderLaunch(_ kind: AgentKind, waviDir: String?) -> LeaderLaunch {
    guard let agent = kind.agent, canLead(kind) else { return LeaderLaunch() }
    switch agent {
    case .claude:
      return LeaderLaunch(args: ["--permission-mode", leaderClaudeMode, "--disallowedTools"] + leaderClaudeDisallowed)
    case .codex:
      let filesystem = waviDir.map { ", filesystem={\(AgentLaunch.tomlString($0))=\"write\"}" } ?? ""
      return LeaderLaunch(args: [
        "-c", "default_permissions=\(AgentLaunch.tomlString(leaderCodexProfile))",
        "-c", "permissions.\(leaderCodexProfile)={extends=\":read-only\"\(filesystem)}",
        "-c", "approval_policy=\"on-request\"",
        "-c", "approvals_reviewer=\"auto_review\"",
      ])
    // pi `--exclude-tools` measured; with edit and write excluded only read and bash remain.
    case .pi:
      return LeaderLaunch(args: ["--exclude-tools", "edit,write"])
    // grok permission rules: grok --help and its 22-permissions-and-safety docs; bare tool names deny all calls.
    case .grok:
      return LeaderLaunch(args: ["--deny", "Edit", "--deny", "Write"])
    // qwen github.com/QwenLM/qwen-code packages/core/src/tools/tool-names.ts: edit, write_file, notebook_edit.
    case .qwen:
      return LeaderLaunch(args: ["--exclude-tools", "edit,write_file,notebook_edit"])
    // codebuddy codebuddy.ai/docs/cli/cli-reference --disallowedTools.
    case .codebuddy:
      return LeaderLaunch(args: ["--disallowedTools", "Edit", "Write", "NotebookEdit", "MultiEdit"])
    // copilot docs.github.com/en/copilot/how-tos/copilot-cli/allowing-tools --deny-tool=write.
    case .copilot:
      return LeaderLaunch(args: ["--deny-tool=write"])
    // auggie docs.augmentcode.com/cli/reference --remove-tool (repeatable).
    case .auggie:
      return LeaderLaunch(args: ["--remove-tool", "edit", "--remove-tool", "write"])
    // kimi's editing tools are forbidden by the disallowedTools in its --agent-file (instructionLaunch).
    case .kimi:
      guard let dir = waviDir else { return LeaderLaunch() }
      return LeaderLaunch(args: ["--agent-file", dir + "/kimi-agent.md"])
    // opencode's leader permission is in its OPENCODE_CONFIG_CONTENT (instructionLaunch).
    case .opencode:
      return LeaderLaunch()
    // kiro kiro.dev/docs/cli/v3/upgrade-agent (KIRO_AGENT_CONFIG_DIR) and custom-agents configuration reference.
    case .kiro:
      guard let dir = waviDir else { return LeaderLaunch() }
      let folder = "kiro-agents"
      let agentFile = OrderedJSON.fields([
        ("name", .string("wavi-leader")),
        ("description", .string("Wavi's leader session: dispatch work, do not edit files")),
        ("tools", .strings(["@builtin", "@mcp"])),
        ("excludedTools", .strings(["write"])),
        (
          "permissions",
          .fields([
            (
              "rules",
              .array([
                .fields([
                  ("capability", .string("fs_write")), ("match", .strings(["*"])), ("effect", .string("deny")),
                ])
              ])
            )
          ])
        ),
      ]).stringify()
      return LeaderLaunch(
        args: ["--agent", "wavi-leader"], env: ["KIRO_AGENT_CONFIG_DIR": dir + "/" + folder],
        files: ["\(folder)/wavi-leader.json": agentFile])
    case .gemini, .amp, .cline, .goose, .crush, .cursor, .antigravity, .dsh, .droid:
      return LeaderLaunch()
    }
  }

  /// A leader's launch arguments after its binary; empty for an agent without hard limits.
  public static func leaderLaunchArgs(_ kind: AgentKind, waviDir: String?) -> [String] {
    leaderLaunch(kind, waviDir: waviDir).args
  }

  /// What a Codex leader's launch adds when the user's config sets `sandbox_mode` (main/dispatch/leader.ts).
  public static func codexLeaderSandboxArgs(_ check: LeaderCheck) -> [String] {
    check.codexSandboxMode ? ["--sandbox", "read-only"] : []
  }

  /// Prefix the hint line to the first message Wavi sends an agent with no launch channel (PRD F21 v1.380).
  public static func withFirstMessageHint(_ text: String, agent: CliAgent) -> String {
    guard instructionChannel(agent) == .firstMessage else { return text }
    return firstMessageHint + "\n\n" + text
  }

  // MARK: Text checks

  /// `/^[A-Za-z0-9._:-]{1,128}$/`: session ids `wavi` and main agree on (a WAVI_DIR is named after one).
  public static func isSessionIdText(_ value: String) -> Bool {
    let units = Array(value.utf16)
    return (1...128).contains(units.count) && units.allSatisfy(JSCheck.alnum(or: "._:-"))
  }

  /// The `WAVI_TOKEN` of a session (src/main/dispatch/requests.ts `waviTokenFor`): derived from the profile's secret,
  /// so it stays the same after the app restarts while the session's agent keeps running in the daemon.
  public static func waviToken(secret: String, sessionId: String) -> String {
    let mac = HMAC<SHA256>.authenticationCode(
      for: Data("wavi:\(sessionId)".utf8), using: SymmetricKey(data: Data(secret.utf8)))
    return String(mac.map { String(format: "%02x", $0) }.joined().prefix(40))
  }

  /// A message Wavi itself wrote (a report or notice), not a task.
  public static func looksLikeReport(_ text: String) -> Bool {
    let units = Array(text.utf16)
    let start = units.firstIndex { !JSText.isWhitespace($0) } ?? units.count
    return units[start...].starts(with: "[Wavi".utf16)
  }

  /// A session's name from the given title, else the task's first line, at most 80 code points.
  public static func titleFor(task: String, title: String?) -> String {
    let given = title.map { JSText.string(JSText.collapseWhitespace($0.utf16)) } ?? ""
    let line =
      given.isEmpty
      ? (task.jsSplit("\n").map { JSText.trim($0) }.first { !$0.isEmpty } ?? "") : given
    let scalars = Array(line.unicodeScalars)
    guard scalars.count > DispatchLimits.title else { return line }
    var out = String.UnicodeScalarView()
    out.append(contentsOf: scalars.prefix(DispatchLimits.title - 1))
    return String(out) + "…"
  }

  /// `30m` / `2h` → minutes; nil when it is not one, or outside 10 minutes … 7 days.
  public static func parseEvery(_ raw: OrderedJSON?) -> Int? {
    guard let text = raw?.string else { return nil }
    let units = Array(JSText.trim(text).utf16)
    guard let unit = units.last, unit == 0x6D || unit == 0x68 else { return nil }
    let digits = units.dropLast()
    guard (1...4).contains(digits.count), digits.allSatisfy(JSCheck.isDigit) else { return nil }
    let minutes = Int(JSText.string(digits))! * (unit == 0x68 ? 60 : 1)
    return minutes >= 10 && minutes <= 7 * 24 * 60 ? minutes : nil
  }

  // MARK: Results

  /// A result from a window or a `res/<id>.json`; nil when it is not one.
  public static func parseWaviResult(_ raw: OrderedJSON?) -> WaviResult? {
    guard let v = raw?.object, let full = v["text"]?.string else { return nil }
    let text = JSText.string(full.utf16.prefix(200_000))
    if v["ok"] == .bool(true) { return .ok(text) }
    guard v["ok"] == .bool(false), let name = v["failure"]?.string, let failure = WaviFailure(rawValue: name)
    else { return nil }
    return .fail(failure, text)
  }

  /// A window's deliver request, checked; nil when any part is wrong.
  public static func parseDeliverRequest(_ raw: OrderedJSON?) -> DeliverRequest? {
    guard let v = raw?.object, let sessionId = v["sessionId"]?.string, isSessionIdText(sessionId),
      let agent = v["agent"]?.string.flatMap(CliAgent.init(rawValue:)),
      let text = v["text"]?.string, !JSText.trim(text).isEmpty, text.utf16.count <= 64_000,
      !text.utf16.contains(0)
    else { return nil }
    var agentSessionId: String?
    if let given = v["agentSessionId"] {
      guard let id = given.string, (8...128).contains(id.utf16.count),
        id.utf16.allSatisfy(JSCheck.alnum(or: "-"))
      else { return nil }
      agentSessionId = id
    }
    return DeliverRequest(sessionId: sessionId, agent: agent, agentSessionId: agentSessionId, text: text)
  }
}

// MARK: - parseWaviCommand

extension Dispatch {
  public enum Parsed: Hashable, Sendable {
    case ok(WaviCommand)
    case error(String)
  }

  private static let noCard = "Pass the number of a card (wavi task ls shows them)."
  private static let noSession = "Pass the id of a session you started (wavi ls shows them)."
  private static let agentIds = CliAgent.allCases.map(\.rawValue).joined(separator: ", ")

  /// A card number: a whole number from 1, or `#12` / `12` as text.
  static func seqOf(_ value: OrderedJSON?) -> Int? {
    var n: Double?
    if let s = value?.string {
      var units = Array(JSText.trim(s).utf16)
      if units.first == 0x23 { units.removeFirst() }
      guard (1...9).contains(units.count), units.allSatisfy(JSCheck.isDigit) else { return nil }
      n = Double(JSText.string(units))
    } else {
      n = value?.number
    }
    // A whole number past Int's range (TS takes it) is refused here; no board numbers its cards that high.
    guard let n, n >= 1, let seq = Int(exactly: n) else { return nil }
    return seq
  }

  /// `/^[A-Za-z0-9._:-]{1,128}$/`.
  static func isIdText(_ value: OrderedJSON?) -> String? {
    guard let s = value?.string, isSessionIdText(s) else { return nil }
    return s
  }

  /// Checks a command (from `wavi`'s argv, or a request file main read): the one validation both sides share.
  public static func parseWaviCommand(_ raw: OrderedJSON?) -> Parsed {
    guard let v = raw?.object, let name = v["name"]?.string else { return .error("Unknown command.") }
    /// A non-blank string without NUL and at most `max` units long, trimmed.
    func text(_ key: String, _ max: Int) -> String? {
      guard let value = v[key]?.string, !JSText.trim(value).isEmpty, !value.utf16.contains(0),
        value.utf16.count <= max
      else { return nil }
      return JSText.trim(value)
    }
    let tooLong = { (what: String) in "\(what) is empty or longer than \(DispatchLimits.message) characters." }
    switch name {
    case "run":
      guard let agent = v["agent"]?.string.flatMap(CliAgent.init(rawValue:)) else {
        // `JSON.stringify(v.agent ?? '')`: a null agent prints as "" too.
        let given = v["agent"].flatMap { $0 == .null ? nil : $0 } ?? .string("")
        return .error("Unknown agent \(given.stringify()). One of: \(agentIds).")
      }
      guard let task = text("task", DispatchLimits.task) else {
        return .error("The task is empty or longer than \(DispatchLimits.task) characters.")
      }
      if looksLikeReport(task) { return .error("That is a Wavi message, not a task; write the task itself.") }
      if let title = v["title"], title.string == nil { return .error("--title must be text.") }
      if let model = v["model"], model.string.map(JSCheck.isModelName) != true {
        return .error("--model is not a model name.")
      }
      let base = v["base"]
      if let base, base != .string("head"), base != .string("snapshot") {
        return .error("--base is head or snapshot.")
      }
      let ui = v["ui"].map { $0.string.flatMap(SessionUi.init(rawValue:)) }
      if ui == .some(nil) { return .error("--ui is gui or cli.") }
      if v["card"] != nil, seqOf(v["card"]) == nil {
        return .error("--task is the number of a card on the board (wavi task ls shows them).")
      }
      let title = v["title"]?.string.flatMap { JSText.trim($0).isEmpty ? nil : $0 }
      return .ok(
        .run(
          agent: agent, task: task, title: title.map { titleFor(task: task, title: $0) }, model: v["model"]?.string,
          base: base == .string("snapshot") ? .snapshot : .head, ui: ui ?? nil, card: seqOf(v["card"])))
    case "send":
      let message = text("text", DispatchLimits.message)
      guard let to = isIdText(v["id"]) else { return .error(noSession) }
      return message.map { .ok(.send(id: to, text: $0)) } ?? .error(tooLong("The message"))
    case "report":
      return text("text", DispatchLimits.message).map { .ok(.report(text: $0)) }
        ?? .error(
          "The report is empty or longer than \(DispatchLimits.message) characters; put a long one in a file and report its path."
        )
    case "ls":
      return .ok(.ls(all: v["all"] == .bool(true)))
    case "read":
      guard let to = isIdText(v["id"]) else { return .error(noSession) }
      let offset = v["offset"] ?? .number(0)
      guard let n = offset.number, n >= 0, let at = Int(exactly: n) else {
        return .error("--offset is a whole number.")
      }
      return .ok(.read(id: to, offset: at))
    case "stop":
      return isIdText(v["id"]).map { .ok(.stop(id: $0)) } ?? .error(noSession)
    case "adopt":
      guard let to = isIdText(v["id"]) else {
        return .error("Pass the id of a session of this project (wavi ls --all shows them).")
      }
      guard let task = text("task", DispatchLimits.task) else {
        return .error("The task is empty or longer than \(DispatchLimits.task) characters.")
      }
      if looksLikeReport(task) { return .error("That is a Wavi message, not a task; write the task itself.") }
      return .ok(.adopt(id: to, task: task))
    case "tell":
      return text("text", DispatchLimits.message).map { .ok(.tell(text: $0)) } ?? .error(tooLong("The message"))
    case "schedule":
      return parseSchedule(v, message: text("text", DispatchLimits.message))
    case "schedules":
      return .ok(.schedules)
    case "unschedule":
      return v["id"]?.string.flatMap { Schedule.isId($0) ? $0 : nil }.map { .ok(.unschedule(id: $0)) }
        ?? .error("Pass the id of a scheduled task you made (wavi schedules shows them).")
    case "task-add":
      let title = v["title"]?.string.map { JSText.string(JSText.collapseWhitespace($0.utf16)) } ?? ""
      if title.isEmpty || title.utf16.count > TaskLimits.title || title.utf16.contains(0) {
        return .error(
          "The title is empty or longer than \(TaskLimits.title) characters; the longer text goes in --body.")
      }
      if let body = v["body"],
        body.string.map({ $0.utf16.count > TaskLimits.body || $0.utf16.contains(0) }) != false
      {
        return .error("--body is text of at most \(TaskLimits.body) characters.")
      }
      if v["parent"] != nil, seqOf(v["parent"]) == nil { return .error("--parent: \(noCard)") }
      let body = v["body"]?.string.flatMap { JSText.trim($0).isEmpty ? nil : JSText.trim($0) }
      return .ok(.taskAdd(title: title, parent: seqOf(v["parent"]), body: body))
    case "task-update":
      guard let seq = seqOf(v["seq"]) else { return .error(noCard) }
      if let title = v["title"],
        title.string.map({ JSText.trim($0).isEmpty || $0.utf16.count > TaskLimits.title }) != false
      {
        return .error("--title is text of at most \(TaskLimits.title) characters.")
      }
      if let note = v["note"], note.string.map({ $0.utf16.count > TaskLimits.note }) != false {
        return .error("--note is one sentence of at most \(TaskLimits.note) characters.")
      }
      let done = v["done"] == .bool(true)
      let cancel = v["cancel"] == .bool(true)
      if done && cancel { return .error("Pass --done or --cancel, not both.") }
      if v["title"] == nil && v["note"] == nil && !done && !cancel {
        return .error("Nothing to change: pass --title, --note, --done or --cancel.")
      }
      return .ok(
        .taskUpdate(
          seq: seq, title: v["title"]?.string.map { JSText.string(JSText.collapseWhitespace($0.utf16)) },
          note: v["note"]?.string.map { JSText.trim($0) }, done: done, cancel: cancel))
    case "task-ls":
      let all = v["all"] == .bool(true)
      let todo = v["todo"] == .bool(true)
      if all && todo { return .error("Pass --all or --todo, not both.") }
      return .ok(.taskLs(all: all, todo: todo))
    case "task-show":
      return seqOf(v["seq"]).map { .ok(.taskShow(seq: $0)) } ?? .error(noCard)
    case "browser":
      return parseBrowserOp(v["op"])
    default:
      return .error("Unknown command \(OrderedJSON.string(name).stringify()). Run wavi --skill.")
    }
  }

  private static func parseSchedule(_ v: JSONObject, message: String?) -> Parsed {
    guard let message else {
      return .error("The message is empty or longer than \(DispatchLimits.message) characters.")
    }
    let w = v["when"]?.object ?? JSONObject()
    let set = ["every", "daily", "weekdays", "at"].filter { w[$0] != nil }
    if set.count != 1 {
      return .error("Give exactly one of --every 30m, --daily 09:00, --weekdays 09:00 or --at 14:30.")
    }
    let when: WaviWhen
    if let every = w["every"] {
      let minutes: Int?
      if let n = every.number {
        minutes = JSCheck.isInteger(n) && n >= 10 && n <= 7 * 24 * 60 ? Int(n) : nil
      } else {
        minutes = parseEvery(every)
      }
      guard let minutes else {
        return .error("--every is a number of minutes or hours, 10m at least (e.g. 30m, 2h).")
      }
      when = .every(minutes: minutes)
    } else if w["daily"] != nil || w["weekdays"] != nil {
      // `w.daily ?? w.weekdays`: a null daily falls through to weekdays.
      let daily = w["daily"].flatMap { $0 == .null ? nil : $0 }
      guard let time = (daily ?? w["weekdays"])?.string, Schedule.isClockTime(time) else {
        return .error("The time is HH:MM, 24-hour (e.g. 09:00).")
      }
      when = w["daily"] != nil ? .daily(time) : .weekdays(time)
    } else {
      guard let at = w["at"]?.string, isAt(at) else {
        return .error("--at is HH:MM (the next time it comes) or YYYY-MM-DDTHH:MM.")
      }
      when = .at(at)
    }
    if let title = v["title"], title.string == nil { return .error("--title must be text.") }
    let agentRaw = v["agent"]
    let agent = agentRaw?.string.flatMap(CliAgent.init(rawValue:))
    if let agentRaw, agent == nil {
      return .error("Unknown agent \(agentRaw.stringify()). One of: \(agentIds).")
    }
    let title = v["title"]?.string.flatMap { JSText.trim($0).isEmpty ? nil : titleFor(task: message, title: $0) }
    return .ok(.schedule(text: message, when: when, title: title, agent: agent))
  }

  /// `/^(\d{4}-\d{2}-\d{2}T)?([01]\d|2[0-3]):[0-5]\d$/`.
  static func isAt(_ s: String) -> Bool {
    let u = Array(s.utf16)
    if u.count == 5 { return Schedule.isClockTime(s) }
    guard u.count == 16 else { return false }
    let digits = [0, 1, 2, 3, 5, 6, 8, 9]
    guard digits.allSatisfy({ JSCheck.isDigit(u[$0]) }), u[4] == 0x2D, u[7] == 0x2D, u[10] == 0x54 else {
      return false
    }
    return Schedule.isClockTime(JSText.string(u[11...]))
  }

  private static func parseBrowserOp(_ raw: OrderedJSON?) -> Parsed {
    guard let o = raw?.object else { return .error("wavi browser needs a subcommand. Run wavi --skill.") }
    func read(_ key: String, _ max: Int) -> String? {
      guard let value = o[key]?.string, !JSText.trim(value).isEmpty, !value.utf16.contains(0),
        value.utf16.count <= max
      else { return nil }
      return value
    }
    func ref() -> String? {
      guard let value = o["ref"]?.string else { return nil }
      let r = Array(JSText.trim(value).utf16)
      guard r.first == 0x65, (2...7).contains(r.count), r.dropFirst().allSatisfy(JSCheck.isDigit) else {
        return nil
      }
      return JSText.string(r)
    }
    let noRef = "Pass a ref from the last snapshot, like e12 (wavi browser snapshot lists them)."
    switch o["do"]?.string {
    case "open":
      return read("address", 8192).map { .ok(.browser(.open(address: JSText.trim($0)))) }
        ?? .error("wavi browser open needs a port, a host:port or a URL, like 5173 or localhost:3000/login.")
    case "reload": return .ok(.browser(.reload))
    case "snapshot": return .ok(.browser(.snapshot))
    case "screenshot": return .ok(.browser(.screenshot(full: o["full"] == .bool(true))))
    case "console": return .ok(.browser(.console))
    case "network": return .ok(.browser(.network))
    case "click":
      return ref().map { .ok(.browser(.click(ref: $0))) } ?? .error(noRef)
    case "hover":
      return ref().map { .ok(.browser(.hover(ref: $0))) } ?? .error(noRef)
    case "scroll":
      if let r = ref() { return .ok(.browser(.scroll(.ref(r)))) }
      if let to = o["to"]?.string, let edge = WaviBrowserOp.scrollEdges.first(where: { $0.0 == to }) {
        return .ok(.browser(.scroll(edge.1)))
      }
      return .error(
        "wavi browser scroll takes a ref from the last snapshot (scrolls it into view), or up, down, top or bottom.")
    case "select":
      guard let r = ref() else { return .error(noRef) }
      return read("option", 1000).map { .ok(.browser(.select(ref: r, option: JSText.trim($0)))) }
        ?? .error("wavi browser select needs the text or value of the option to choose.")
    case "upload":
      guard let r = ref() else { return .error(noRef) }
      let paths = o["paths"]?.array ?? []
      let good = paths.compactMap { item -> String? in
        guard let p = item.string, !JSText.trim(p).isEmpty, !p.utf16.contains(0),
          p.utf16.count <= WaviBrowserOp.uploadMaxPath
        else { return nil }
        return JSText.trim(p)
      }
      guard !paths.isEmpty, good.count == paths.count, paths.count <= WaviBrowserOp.uploadMaxFiles else {
        return .error("wavi browser upload needs 1 to \(WaviBrowserOp.uploadMaxFiles) paths of files in this worktree.")
      }
      return .ok(.browser(.upload(ref: r, paths: good)))
    case "wait":
      guard let kind = o["for"]?.string.flatMap(WaviBrowserOp.WaitFor.init(rawValue:)), let value = read("value", 1000)
      else {
        return .error(
          "wavi browser wait needs the text to wait for (--gone: until it is gone), or --url with a part of the address."
        )
      }
      var timeout: Int?
      if let t = o["timeout"] {
        guard let n = t.number, JSCheck.isInteger(n), n >= 1, n <= Double(WaviBrowserOp.waitMaxSeconds) else {
          return .error("--timeout is whole seconds from 1 to \(WaviBrowserOp.waitMaxSeconds).")
        }
        timeout = Int(n)
      }
      return .ok(.browser(.wait(kind, value: value, timeout: timeout)))
    case "dialog":
      let answer = o["answer"]?.string
      guard answer == "accept" || answer == "dismiss" else {
        return .error("wavi browser dialog is accept [\"<text>\"] or dismiss.")
      }
      guard answer == "accept", let text = o["text"] else {
        return .ok(.browser(.dialog(accept: answer == "accept", text: nil)))
      }
      guard let value = text.string, !value.utf16.contains(0), value.utf16.count <= DispatchLimits.message else {
        return .error("The text is longer than \(DispatchLimits.message) characters.")
      }
      return .ok(.browser(.dialog(accept: true, text: value)))
    case "handoff":
      return read("text", WaviBrowserOp.handoffMax).map { .ok(.browser(.handoff(text: JSText.trim($0)))) }
        ?? .error(
          "wavi browser handoff needs what the user should do on the page (at most \(WaviBrowserOp.handoffMax) characters)."
        )
    case "appearance":
      guard let scheme = o["scheme"]?.string.flatMap(WaviBrowserOp.Scheme.init(rawValue:)) else {
        return .error("wavi browser appearance is dark, light or system.")
      }
      return .ok(.browser(.appearance(scheme)))
    case "device":
      let name = o["device"]?.string
      if name == "desktop" { return .ok(.browser(.device(nil, landscape: false))) }
      guard let device = name.flatMap(BrowserRules.Device.init(rawValue:)) else {
        return .error(
          "wavi browser device is one of: \(WaviBrowserOp.deviceNames.joined(separator: ", ")) (add --landscape for a device on its side)."
        )
      }
      return .ok(.browser(.device(device, landscape: o["landscape"] == .bool(true))))
    case "type":
      guard let r = ref() else { return .error(noRef) }
      guard let value = o["text"]?.string, !value.isEmpty, !value.utf16.contains(0),
        value.utf16.count <= DispatchLimits.message
      else { return .error("The text is empty or longer than \(DispatchLimits.message) characters.") }
      return .ok(.browser(.type(ref: r, text: value)))
    case "press":
      let key = o["key"]?.string.map { JSText.trim($0) } ?? ""
      return isBrowserKey(key)
        ? .ok(.browser(.press(key: key)))
        : .error(
          "wavi browser press takes one key, optionally with modifiers: Enter, Tab, Escape, ArrowDown, Backspace, a, Meta+a, Shift+Tab."
        )
    case "eval":
      return read("js", DispatchLimits.message).map { .ok(.browser(.eval(js: $0))) }
        ?? .error("wavi browser eval needs JavaScript (at most \(DispatchLimits.message) characters).")
    default:
      return .error("wavi browser is one of: \(WaviBrowserOp.names.joined(separator: ", ")). Run wavi --skill.")
    }
  }

  private static let modifiers = ["Meta", "Control", "Ctrl", "Alt", "Option", "Shift"]

  /// `/^(?:(?:Meta|Control|Ctrl|Alt|Option|Shift)\+){0,4}(?:\+|[^\s+]{1,20})$/`, backtracking included: up to four
  /// leading `<modifier>+` prefixes, then `+` alone or 1–20 UTF-16 units with no whitespace and no `+`.
  static func isBrowserKey(_ key: String) -> Bool {
    func isKey(_ rest: ArraySlice<UInt16>) -> Bool {
      if rest.count == 1 && rest.first == 0x2B { return true }
      return (1...20).contains(rest.count) && rest.allSatisfy { $0 != 0x2B && !JSText.isWhitespace($0) }
    }
    func match(_ rest: ArraySlice<UInt16>, _ prefixes: Int) -> Bool {
      if isKey(rest) { return true }
      guard prefixes < 4 else { return false }
      for modifier in modifiers {
        let head = Array((modifier + "+").utf16)
        if rest.starts(with: head), match(rest.dropFirst(head.count), prefixes + 1) { return true }
      }
      return false
    }
    return match(ArraySlice(key.utf16), 0)
  }
}

// MARK: - Claude's cross-session inbox

/// A Claude session's cross-session inbox (socket + token), from its environment or its SessionStart hook (§6.14).
public struct ClaudeInbox: Hashable, Sendable {
  public let socket: String
  public let token: String

  public init(socket: String, token: String) {
    self.socket = socket
    self.token = token
  }

  /// `{ socket, token }`, the inbox store's and the request file's format.
  public var json: OrderedJSON { .fields([("socket", .string(socket)), ("token", .string(token))]) }

  /// src/main/dispatch/requests.ts `parseInbox`: an absolute socket path under 1024 units without NUL, and a token of
  /// `[A-Za-z0-9._~+/=-]{1,512}`.
  public static func parse(_ raw: OrderedJSON?) -> ClaudeInbox? {
    guard let v = raw?.object, let socket = v["socket"]?.string, socket.jsStarts(with: "/"),
      socket.utf16.count < 1024, !socket.utf16.contains(0), let token = v["token"]?.string,
      (1...512).contains(token.utf16.count), token.utf16.allSatisfy(JSCheck.alnum(or: "._~+/=-"))
    else { return nil }
    return ClaudeInbox(socket: socket, token: token)
  }
}
