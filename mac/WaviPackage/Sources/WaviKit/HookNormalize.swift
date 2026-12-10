// Raw agent hook payload -> normalized AgentEvent and prompt parts (PRD §3, F3, §6.6, §6.7). Port of
// src/main/hooks/normalize.ts, cli-normalize.ts and notification.ts; Tests/WaviKitTests/Vectors/hook-normalize.json
// holds their outputs. Pure: where the TS reads the environment (Claude's auto-compaction rule), the clock (`at`) or
// the interface language, the caller passes them.
import Foundation

/// A Bash call's result for the turn's checks (check-commands.ts `BashResult`).
public struct BashResult: Hashable, Sendable {
  /// Nil when the agent does not report one (Codex 0.142.5) or the call failed without one (a timeout).
  public var exitCode: Double?
  /// stdout + stderr (or the failure text), only its tail.
  public var output: String
  /// The user interrupted the call.
  public var interrupted: Bool

  public init(exitCode: Double?, output: String, interrupted: Bool) {
    self.exitCode = exitCode
    self.output = output
    self.interrupted = interrupted
  }
}

public struct BashCall: Hashable, Sendable {
  public var command: String
  public var dir: String?
  public var result: BashResult
}

public struct PermissionDraft: Hashable, Sendable {
  public var tool: String
  public var input: [String: JSONValue]
  public var summary: String
  /// The agent's `permission_suggestions` we can hand back as `updatedPermissions`.
  public var suggestions: [JSONValue]
}

/// A successful todo-tool call for the session's todo list (PRD F12).
public struct TodoCall: Hashable, Sendable {
  public var tool: String
  public var input: [String: JSONValue]
  /// Nil when the payload had no `tool_response`.
  public var response: JSONValue?
}

public struct NormalizedHook: Hashable, Sendable {
  /// What this event proves about prompts still pending for the session: `tool` = only this same call's, `all` = the
  /// turn moved on.
  public enum Clears: String, Hashable, Sendable { case none, tool, all }

  public var events: [AgentEvent] = []
  /// A PermissionRequest the UI can answer; nil for tools whose dialog must stay in the TUI.
  public var permission: PermissionDraft?
  /// AskUserQuestion questions, from its PreToolUse.
  public var questions: [AgentQuestion]?
  public var clears: Clears = .none
  /// Plan usage read from this call (Claude statusLine).
  public var usage: VendorUsage?
  public var todoCall: TodoCall?
  /// The conversation was cleared (/clear): its todo list and context reading are gone.
  public var cleared = false
  /// A finished Bash call, for the turn's checks.
  public var bashCall: BashCall?
  /// The user (not a background task waking the agent) started a turn.
  public var newTurn = false
  /// Claude's PermissionRequest for AskUserQuestion: the call's tool_input, held while a phone can answer it.
  public var questionHold: [String: JSONValue]?

  init(_ events: [AgentEvent] = [], clears: Clears = .none) {
    self.events = events
    self.clears = clears
  }

  static let nothing = NormalizedHook()
}

public enum HookNormalize {
  static let maxSummary = 160
  /// A Bash call's output can be megabytes; only the end carries a test runner's summary.
  static let outputTailChars = 16_000
  /// A dispatched session's whole last message is its report, so a generous tail is kept.
  static let replyTailChars = 48_000
  static let maxCrons = 50
  /// Task states of a background task that has ended; anything else still runs.
  static let endedTask: Set<String> = ["completed", "failed", "killed", "stopped"]
  /// Tools whose PermissionRequest dialog has no allow / deny meaning here: left to the TUI.
  static let tuiOnlyPermissionTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

  typealias Rec = [String: JSONValue]

  // MARK: Summaries and questions

  /// Last two path segments: enough to tell `src/a/index.ts` from `src/b/index.ts`.
  static func shortPath(_ path: String) -> String {
    let parts = path.jsSplit("/").filter { !$0.isEmpty }
    let joined = parts.suffix(2).joined(separator: "/")
    return joined.isEmpty ? path : joined
  }

  /// `/^mcp__(.+?)__(.+)$/`: an MCP tool's server and tool names.
  static func mcpParts(_ tool: String) -> (server: String, tool: String)? {
    guard tool.jsStarts(with: "mcp__") else { return nil }
    let rest = Array(tool.utf16.dropFirst(5))
    guard !rest.contains(where: StartupScreen.isLineTerminator), rest.count >= 4 else { return nil }
    for at in 1..<(rest.count - 2) where rest[at] == 0x5F && rest[at + 1] == 0x5F {
      return (JSText.string(rest[..<at]), JSText.string(rest[(at + 2)...]))
    }
    return nil
  }

  /// One-line description of a tool call for the permission prompt, e.g. "运行 pnpm test".
  public static func summarizeToolUse(_ tool: String, _ input: [String: JSONValue], lang: Lang) -> String {
    let file =
      input["file_path"].nonEmptyString ?? input["notebook_path"].nonEmptyString ?? input["path"].nonEmptyString
    switch tool {
    case "Bash":
      guard let command = input["command"].nonEmptyString else { return localized("运行命令", lang) }
      let line = command.jsSplit("\n")[0].jsTruncated(maxSummary)
      return localized("运行 \(line)", lang)
    case "Edit", "MultiEdit":
      guard let file else { return localized("编辑文件", lang) }
      return localized("编辑 \(shortPath(file))", lang)
    case "NotebookEdit":
      guard let file else { return localized("编辑 notebook", lang) }
      return localized("编辑 \(shortPath(file))", lang)
    case "Write":
      guard let file else { return localized("写入文件", lang) }
      return localized("写入 \(shortPath(file))", lang)
    case "Read":
      guard let file else { return localized("读取文件", lang) }
      return localized("读取 \(shortPath(file))", lang)
    case "WebFetch":
      guard let url = input["url"].nonEmptyString else { return localized("抓取网页", lang) }
      let shown = url.jsTruncated(maxSummary)
      return localized("抓取 \(shown)", lang)
    case "WebSearch":
      guard let query = input["query"].nonEmptyString else { return localized("联网搜索", lang) }
      let shown = query.jsTruncated(maxSummary)
      return localized("搜索 \(shown)", lang)
    case "Grep", "Glob":
      guard let pattern = input["pattern"].nonEmptyString else { return localized("搜索文件", lang) }
      let shown = pattern.jsTruncated(maxSummary)
      return localized("搜索 \(shown)", lang)
    case "Task", "Agent":
      guard let description = input["description"].nonEmptyString else { return localized("启动子任务", lang) }
      let shown = description.jsTruncated(maxSummary)
      return localized("子任务 \(shown)", lang)
    case "ExitPlanMode":
      // `确认计划` is also current-action's key, with another English text.
      return String(
        localized: LocalizedStringResource(
          "normalize.confirmPlan", defaultValue: "确认计划", locale: lang.locale,
          bundle: .atURL(Bundle.module.bundleURL)))
    default:
      if let mcp = mcpParts(tool) { return localized("调用 \(mcp.server) · \(mcp.tool)", lang) }
      return localized("使用 \(tool)", lang)
    }
  }

  static func parseOptions(_ value: JSONValue?) -> [QuestionOption] {
    (value?.array ?? []).compactMap { item in
      guard let item = item.object, let label = item["label"].nonEmptyString else { return nil }
      return QuestionOption(label: label, description: item["description"].nonEmptyString)
    }
  }

  /// AskUserQuestion's `tool_input.questions`. Malformed entries are dropped.
  public static func parseQuestions(_ input: [String: JSONValue]) -> [AgentQuestion] {
    (input["questions"]?.array ?? []).compactMap { item in
      guard let item = item.object, let question = item["question"].nonEmptyString else { return nil }
      return AgentQuestion(
        header: item["header"].nonEmptyString, question: question, multiSelect: item["multiSelect"] == .bool(true),
        options: parseOptions(item["options"]))
    }
  }

  /// Which of Claude's `permission_suggestions` "allow always" may hand back: never `setMode` (it switched the session
  /// to acceptEdits) or anything persisted to `userSettings` (the user's global config, PRD §6.2).
  public static func safeSuggestions(_ raw: JSONValue?) -> [JSONValue] {
    (raw?.array ?? []).filter { s in
      guard let s = s.object else { return false }
      return s["type"] != .string("setMode") && s["destination"] != .string("userSettings")
    }
  }

  /// The subagent a hook fired in (`agent_id`); nil on the main thread or when odd.
  static func agentIdOf(_ payload: Rec) -> String? {
    guard let id = payload["agent_id"].nonEmptyString, id.jsLength <= 128 else { return nil }
    return id
  }

  // MARK: Bash results

  static func tail(_ text: String) -> String {
    text.jsLength > outputTailChars ? text.jsSlice(-outputTailChars) : text
  }

  /// `/^Exit code:? (\d+)/`
  static func leadingExitCode(_ text: String) -> Double? {
    let units = Array(text.utf16)
    let head = Array("Exit code".utf16)
    guard units.starts(with: head) else { return nil }
    var i = head.count
    if i < units.count, units[i] == 0x3A { i += 1 }
    guard i < units.count, units[i] == 0x20 else { return nil }
    let digits = units[(i + 1)...].prefix(while: JSCheck.isDigit)
    return digits.isEmpty ? nil : Double(JSText.string(digits))
  }

  /// Claude's Bash result (PRD §6.6): PostToolUse means exit 0, PostToolUseFailure carries `error: "Exit code 1\n…"`.
  /// A background run has no result yet, so it is not a check run.
  static func claudeBashCall(_ event: String, _ payload: Rec, _ input: Rec) -> BashCall? {
    guard let command = input["command"].nonEmptyString, input["run_in_background"] != .bool(true) else { return nil }
    let dir = payload["cwd"].nonEmptyString
    if event == "PostToolUse" {
      let response = payload["tool_response"]?.object ?? [:]
      if response["backgroundTaskId"].nonEmptyString != nil { return nil }
      let output = tail(
        [response["stdout"].nonEmptyString, response["stderr"].nonEmptyString].compactMap { $0 }
          .joined(separator: "\n"))
      return BashCall(
        command: command, dir: dir,
        result: BashResult(exitCode: 0, output: output, interrupted: response["interrupted"] == .bool(true)))
    }
    let error = payload["error"].nonEmptyString ?? ""
    return BashCall(
      command: command, dir: dir,
      result: BashResult(
        exitCode: leadingExitCode(error), output: tail(error), interrupted: payload["is_interrupt"] == .bool(true)))
  }

  // MARK: Claude

  /// Claude workflow runs still going after the turn (Stop `background_tasks`, PRD F25).
  public static func liveWorkflowTasks(_ payload: [String: JSONValue]) -> Int {
    (payload["background_tasks"]?.array ?? []).filter { task in
      guard let task = task.object else { return false }
      let workflow = task["type"] == .string("workflow") || task["type"] == .string("local_workflow")
      return workflow && !endedTask.contains(task["status"].nonEmptyString ?? "")
    }.count
  }

  static func stopEvent(_ payload: Rec) -> AgentEvent {
    let workflows = liveWorkflowTasks(payload)
    return .stop(
      message: payload["last_assistant_message"].nonEmptyString?.jsSlice(-replyTailChars),
      workflows: workflows > 0 ? workflows : nil)
  }

  /// Claude's own session timers (`session_crons`, PRD F24): absent from older Claudes, so no event then.
  static func cronsEvent(_ payload: Rec) -> [AgentEvent] {
    guard let raw = payload["session_crons"]?.array else { return [] }
    let items = raw.compactMap { item -> SessionCron? in
      guard let item = item.object,
        let schedule = item["schedule"].nonEmptyString ?? item["cron"].nonEmptyString
      else { return nil }
      return SessionCron(
        schedule: schedule.jsSlice(0, 100), recurring: item["recurring"] != .bool(false),
        prompt: (item["prompt"].nonEmptyString ?? "").jsSlice(0, 500))
    }
    return [.crons(Array(items.prefix(maxCrons)))]
  }

  /// SessionStart: carries the conversation id (`session_id`) that `--resume` needs after a restart.
  static func sessionStart(_ payload: Rec) -> AgentEvent {
    let id = payload["session_id"].nonEmptyString
    return .sessionStart(agentSessionId: AgentLaunch.isSafeAgentSessionId(id) ? id : nil)
  }

  static func stopFailure(_ payload: Rec) -> AgentEvent {
    .stopFailure(
      message: payload["last_assistant_message"].nonEmptyString ?? payload["error"].nonEmptyString,
      reason: payload["error"].nonEmptyString)
  }

  static func normalizeClaude(_ event: String, _ payload: Rec, at: Double, rule: AutoCompactRule, lang: Lang)
    -> NormalizedHook
  {
    let tool = payload["tool_name"].nonEmptyString ?? "unknown"
    let input = payload["tool_input"]?.object ?? [:]
    let agent = agentIdOf(payload)
    switch event {
    case "SessionStart":
      var out = NormalizedHook([sessionStart(payload)])
      out.cleared = payload["source"] == .string("clear")
      return out
    // Not a hook: our statusLine relay posts the statusLine JSON under this name.
    case "StatusLine":
      let reading = SessionMeta.parseClaudeStatusLine(.object(payload), at: at, rule: rule)
      var out = NormalizedHook(reading.context.map { [.context($0)] } ?? [])
      out.usage = reading.usage
      return out
    case "UserPromptSubmit":
      var out = NormalizedHook([.promptSubmit(prompt: payload["prompt"].nonEmptyString ?? "")], clears: .all)
      // Claude's own wake-up after a background task (source `system`) continues the turn.
      out.newTurn = payload["source"] != .string("system")
      return out
    case "PreToolUse":
      var out = NormalizedHook([.toolStart(tool: tool, input: input, agentId: agent)])
      if tool == "AskUserQuestion" {
        let questions = parseQuestions(input)
        if !questions.isEmpty { out.questions = questions }
      }
      return out
    case "PostToolUse", "PostToolUseFailure":
      let ok = event == "PostToolUse"
      var out = NormalizedHook([.toolEnd(tool: tool, input: input, ok: ok, agentId: agent)], clears: .tool)
      if ok && HookPayload.isTodoTool(tool) {
        out.todoCall = TodoCall(tool: tool, input: input, response: payload["tool_response"])
      }
      if tool == "Bash" { out.bashCall = claudeBashCall(event, payload, input) }
      return out
    case "PermissionRequest":
      // AskUserQuestion already waits from its PreToolUse; the request is only held while a phone may answer.
      if tool == "AskUserQuestion" {
        var out = NormalizedHook()
        out.questionHold = input
        return out
      }
      var out = NormalizedHook([.permissionRequest(tool: tool, input: input, agentId: agent)])
      // Plan approval waits on the user too, but is no allow / deny for a prompt bar.
      if tuiOnlyPermissionTools.contains(tool) { return out }
      out.permission = PermissionDraft(
        tool: tool, input: input, summary: summarizeToolUse(tool, input, lang: lang),
        suggestions: safeSuggestions(payload["permission_suggestions"]))
      return out
    case "SubagentStop":
      guard let agent else { return .nothing }
      return NormalizedHook([.subagentStop(agentId: agent)])
    case "Notification":
      let kind = classifyNotification(
        payload["notification_type"].nonEmptyString, payload["message"].nonEmptyString ?? "")
      return NormalizedHook([.notification(kind: kind)])
    case "Stop":
      return NormalizedHook([stopEvent(payload)] + cronsEvent(payload), clears: .all)
    case "StopFailure":
      return NormalizedHook([stopFailure(payload)], clears: .all)
    case "SessionEnd":
      return NormalizedHook([.sessionEnd(reason: payload["reason"].nonEmptyString)], clears: .all)
    default:
      return .nothing
    }
  }

  // MARK: Codex

  /// Files an apply_patch body touches (`*** Add|Update|Delete File: x` lines), in order, with whether every one is new.
  public static func parsePatchFiles(_ patch: String) -> (files: [String], allNew: Bool) {
    var files: [String] = []
    var allNew = true
    let lines = patch.utf16.split(omittingEmptySubsequences: false, whereSeparator: StartupScreen.isLineTerminator)
    for line in lines {
      for verb in ["Add", "Update", "Delete"] {
        let prefix = Array("*** \(verb) File: ".utf16)
        guard line.starts(with: prefix) else { continue }
        let rest = Array(line.dropFirst(prefix.count))
        guard !rest.isEmpty else { break }
        // `(.+?)\s*$`: trailing whitespace goes, but the lazy group keeps at least one unit.
        let end = Swift.max(1, (rest.lastIndex { !JSText.isWhitespace($0) } ?? -1) + 1)
        files.append(JSText.string(rest[..<end]))
        if verb != "Add" { allNew = false }
        break
      }
    }
    return (files, !files.isEmpty && allNew)
  }

  /// Codex's tool vocabulary in Claude's terms: shell -> Bash `{command}`; apply_patch -> Edit / Write
  /// `{file_path, files}`; request_user_input -> AskUserQuestion. Identical for every hook of one call.
  public static func mapCodexTool(_ tool: String, _ rawInput: JSONValue?) -> (tool: String, input: [String: JSONValue])
  {
    let input: Rec =
      if let object = rawInput?.object { object } else if case .string(let s)? = rawInput {
        ["command": .string(s)]
      } else {
        [:]
      }
    switch tool {
    case "Bash":
      guard let command = input["command"].nonEmptyString else { return ("Bash", [:]) }
      return ("Bash", ["command": .string(command)])
    case "apply_patch":
      let (files, allNew) = parsePatchFiles(input["command"].nonEmptyString ?? "")
      let mapped: Rec =
        files.first.map { ["file_path": .string($0), "files": .array(files.map { .string($0) })] } ?? [:]
      return (allNew ? "Write" : "Edit", mapped)
    case "request_user_input":
      return ("AskUserQuestion", input)
    default:
      return (tool, input)
    }
  }

  /// The command line of a Codex shell call: a string, `{ command: string }`, or an argv (`["bash", "-lc", "npm test"]`).
  static func codexCommand(_ raw: JSONValue?) -> String? {
    let value = raw?.object.map { $0["command"] } ?? raw
    if case .string(let s)? = value { return s.isEmpty ? nil : s }
    guard let items = value?.array else { return nil }
    let argv = items.compactMap(\.string)
    guard argv.count == items.count else { return nil }
    let shell = ["sh", "bash", "zsh"].contains { (name: String) in
      argv.first == name || argv.first?.jsEnds(with: "/" + name) == true
    }
    if argv.count == 3 && shell && (argv[1] == "-c" || argv[1] == "-lc") { return argv[2].isEmpty ? nil : argv[2] }
    let line = argv.joined(separator: " ")
    return line.isEmpty ? nil : line
  }

  /// Codex's Bash result (PRD §6.7): the output as a string with no exit code (0.142.5); a leading `Exit code: N` or an
  /// object with `exit_code` is used when a version gives one.
  static func codexBashCall(_ payload: Rec) -> BashCall? {
    guard let command = codexCommand(payload["tool_input"]) else { return nil }
    var exitCode: Double?
    var output = ""
    switch payload["tool_response"] {
    case .string(let s)?:
      output = s
      exitCode = leadingExitCode(s)
    case .object(let response)?:
      output = [response["output"], response["stdout"], response["stderr"]].compactMap(\.nonEmptyString)
        .joined(separator: "\n")
      let code = response["exit_code"].nullishOr(response["exitCode"])
      if let n = code?.number, JSCheck.isInteger(n) { exitCode = n }
    default:
      break
    }
    return BashCall(
      command: command, dir: payload["cwd"].nonEmptyString,
      result: BashResult(exitCode: exitCode, output: tail(output), interrupted: false))
  }

  static func normalizeCodex(_ event: String, _ payload: Rec, lang: Lang) -> NormalizedHook {
    let (tool, input) = mapCodexTool(payload["tool_name"].nonEmptyString ?? "unknown", payload["tool_input"])
    switch event {
    case "SessionStart":
      return NormalizedHook([sessionStart(payload)])
    case "UserPromptSubmit":
      var out = NormalizedHook([.promptSubmit(prompt: payload["prompt"].nonEmptyString ?? "")], clears: .all)
      out.newTurn = true
      return out
    case "PreToolUse":
      var out = NormalizedHook([.toolStart(tool: tool, input: input, agentId: nil)])
      if tool == "AskUserQuestion" {
        let questions = parseQuestions(input)
        if !questions.isEmpty { out.questions = questions }
      }
      return out
    // The payload has no success flag, so every PostToolUse is `ok`.
    case "PostToolUse":
      var out = NormalizedHook([.toolEnd(tool: tool, input: input, ok: true, agentId: nil)], clears: .tool)
      if tool == "Bash" { out.bashCall = codexBashCall(payload) }
      return out
    case "PermissionRequest":
      // No `permission_suggestions`: Codex's "don't ask again" would persist a rule in ~/.codex.
      var out = NormalizedHook([.permissionRequest(tool: tool, input: input, agentId: nil)])
      out.permission = PermissionDraft(
        tool: tool, input: input, summary: summarizeToolUse(tool, input, lang: lang), suggestions: [])
      return out
    case "Stop":
      return NormalizedHook([stopEvent(payload)], clears: .all)
    default:
      return .nothing
    }
  }

  // MARK: Gemini, Qwen, adapters (cli-normalize.ts)

  /// Gemini / Qwen tool names in Claude's terms; the input keeps only what the status line shows.
  public static func mapGeminiTool(_ tool: String, _ rawInput: JSONValue?) -> (tool: String, input: [String: JSONValue])
  {
    let input = rawInput?.object ?? [:]
    let path =
      input["file_path"].nonEmptyString ?? input["absolute_path"].nonEmptyString ?? input["path"].nonEmptyString
    let file: Rec = path.map { ["file_path": .string($0)] } ?? [:]
    switch tool {
    case "run_shell_command":
      return ("Bash", input["command"].nonEmptyString.map { ["command": .string($0)] } ?? [:])
    case "replace", "edit": return ("Edit", file)
    case "write_file": return ("Write", file)
    case "read_file": return ("Read", file)
    case "grep_search", "search_file_content":
      return ("Grep", input["pattern"].nonEmptyString.map { ["pattern": .string($0)] } ?? [:])
    case "glob":
      return ("Glob", input["pattern"].nonEmptyString.map { ["pattern": .string($0)] } ?? [:])
    default:
      return (tool, input)
    }
  }

  static func plainStop(_ message: String?) -> AgentEvent {
    .stop(message: message?.jsSlice(-replyTailChars), workflows: nil)
  }

  /// Gemini CLI. Its hooks see every turn but can never approve a call: the dialog is the TUI's.
  static func normalizeGemini(_ event: String, _ payload: Rec) -> NormalizedHook {
    let (tool, input) = mapGeminiTool(payload["tool_name"].nonEmptyString ?? "unknown", payload["tool_input"])
    switch event {
    case "SessionStart":
      var out = NormalizedHook([sessionStart(payload)])
      out.cleared = payload["source"] == .string("clear")
      return out
    case "BeforeAgent":
      var out = NormalizedHook([.promptSubmit(prompt: payload["prompt"].nonEmptyString ?? "")], clears: .all)
      out.newTurn = true
      return out
    case "BeforeTool":
      return NormalizedHook([.toolStart(tool: tool, input: input, agentId: nil)])
    case "AfterTool":
      let error = payload["tool_response"]?.object?["error"]
      return NormalizedHook(
        [.toolEnd(tool: tool, input: input, ok: error == nil || error == .null, agentId: nil)], clears: .tool)
    case "Notification":
      // `ToolPermission` is its only kind: the approval dialog is up.
      if payload["notification_type"] == .string("ToolPermission") {
        let details = payload["details"]?.object ?? [:]
        let name = details["tool_name"].nonEmptyString ?? details["name"].nonEmptyString ?? "unknown"
        let call = mapGeminiTool(name, details["tool_input"].nullishOr(details["args"]))
        return NormalizedHook([.permissionRequest(tool: call.tool, input: call.input, agentId: nil)])
      }
      return NormalizedHook([
        .notification(kind: classifyNotification(nil, payload["message"].nonEmptyString ?? ""))
      ])
    case "AfterAgent":
      return NormalizedHook([plainStop(payload["prompt_response"].nonEmptyString)], clears: .all)
    case "SessionEnd":
      return NormalizedHook([.sessionEnd(reason: payload["reason"].nonEmptyString)], clears: .all)
    default:
      return .nothing
    }
  }

  /// Qwen Code: Claude's event names and fields, Gemini's tool names. Pi reports through Wavi's own extension, which
  /// posts the same (`normalizeAdapter`).
  static func normalizeQwen(_ event: String, _ payload: Rec) -> NormalizedHook {
    let (tool, input) = mapGeminiTool(payload["tool_name"].nonEmptyString ?? "unknown", payload["tool_input"])
    switch event {
    case "SessionStart":
      var out = NormalizedHook([sessionStart(payload)])
      out.cleared = payload["source"] == .string("clear")
      return out
    case "UserPromptSubmit":
      var out = NormalizedHook([.promptSubmit(prompt: payload["prompt"].nonEmptyString ?? "")], clears: .all)
      out.newTurn = true
      return out
    case "PreToolUse":
      return NormalizedHook([.toolStart(tool: tool, input: input, agentId: nil)])
    case "PostToolUse", "PostToolUseFailure":
      return NormalizedHook(
        [.toolEnd(tool: tool, input: input, ok: event == "PostToolUse", agentId: nil)], clears: .tool)
    // Answered at once (no `permission` draft): Qwen draws its dialog only after this returns.
    case "PermissionRequest":
      return NormalizedHook([.permissionRequest(tool: tool, input: input, agentId: nil)])
    case "Notification":
      let kind = classifyNotification(
        payload["notification_type"].nonEmptyString, payload["message"].nonEmptyString ?? "")
      return NormalizedHook([.notification(kind: kind)])
    case "Stop":
      return NormalizedHook([plainStop(payload["last_assistant_message"].nonEmptyString)], clears: .all)
    case "StopFailure":
      return NormalizedHook([stopFailure(payload)], clears: .all)
    case "SessionEnd":
      return NormalizedHook([.sessionEnd(reason: payload["reason"].nonEmptyString)], clears: .all)
    default:
      return .nothing
    }
  }

  // MARK: Entry points

  static func settingUnit(_ u: UInt16) -> Bool { JSCheck.isAlnum(u) || "_.:-[]".utf16.contains(u) }

  /// `/^[\w.:\-[\]]{1,80}$/`
  static func setting(_ value: JSONValue?) -> String? {
    guard let s = value?.string,
      JSCheck.matches(s, all: settingUnit, min: 1, max: 80)
    else { return nil }
    return s
  }

  /// What this payload says about the agent's model, effort and permission mode (PRD F22 v1.144, §6.16); nil when
  /// it says nothing. Always an `.agentSettings` event.
  public static func agentSettings(_ agent: HookAgent, _ event: String, _ raw: JSONValue) -> AgentEvent? {
    guard let payload = HookPayload.trimHookPayload(raw).object else { return nil }
    var model: String?
    var effort: String?
    var permission: String?
    switch agent {
    case .claude:
      if event == "StatusLine" {
        model = setting(payload["model"]?.object?["id"])
      } else if event == "SessionStart" {
        model = setting(payload["model"])
      }
      effort = setting(payload["effort"]?.object?["level"])
      permission = setting(payload["permission_mode"])
    case .codex:
      // Codex's `permission_mode` stays "default" whatever /permissions says (measured), so only the model is read.
      model = setting(payload["model"])
    default:
      break
    }
    guard model != nil || effort != nil || permission != nil else { return nil }
    return .agentSettings(model: model, effort: effort, permission: permission)
  }

  /// Unknown events and non-object payloads normalize to nothing. The payload is clipped first. `at` is the reading's
  /// time (epoch ms), `rule` Claude's auto-compaction rule from the environment it was launched with.
  public static func normalizeHook(
    _ agent: HookAgent, _ event: String, _ raw: JSONValue, at: Double, rule: AutoCompactRule, lang: Lang
  ) -> NormalizedHook {
    guard let payload = HookPayload.trimHookPayload(raw).object else { return .nothing }
    switch agent {
    case .claude: return normalizeClaude(event, payload, at: at, rule: rule, lang: lang)
    case .codex: return normalizeCodex(event, payload, lang: lang)
    case .gemini: return normalizeGemini(event, payload)
    case .qwen, .opencode, .pi: return normalizeQwen(event, payload)
    }
  }

  /// What a Notification hook is about, from its type or (for agents that send none) its wording.
  public static func classifyNotification(_ type: String?, _ message: String) -> NotificationKind {
    switch type {
    case "permission_prompt", "worker_permission_prompt": return .permission
    case "elicitation_dialog", "elicitation_url_dialog": return .question
    case "idle_prompt": return .idle
    default: break
    }
    guard type == nil || type == "" else { return .other }
    let lower = message.asciiLowercased
    if ["permission", "approval", "approve"].contains(where: lower.jsIncludes) { return .permission }
    if ["question", "elicitation"].contains(where: lower.jsIncludes) { return .question }
    if ["waiting for your input", "idle"].contains(where: lower.jsIncludes) { return .idle }
    return .other
  }
}
