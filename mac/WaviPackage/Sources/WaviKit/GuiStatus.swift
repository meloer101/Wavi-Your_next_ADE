// What a GUI session without hooks (Codex app-server, ACP; PRD F23) tells the status machine: the same AgentEvents the
// hook bridge sends for a TUI, derived from the session's GuiEvents, so the sidebar, overview, notifications and Dock
// badge treat it like any other session (PRD §3.1). Claude GUI sessions keep their hooks and do not use this. Port of
// src/main/gui/status.ts; replayed against Vectors/gui-status.json.

public enum GuiStatus {
  /// The tool input the 当前动作 line reads (CurrentAction), rebuilt from a chat item's name and argument.
  public static func toolInputOf(_ tool: String, _ arg: String) -> [String: JSONValue] {
    guard !arg.isEmpty else { return [:] }
    let key: String =
      switch tool {
      case "Bash": "command"
      case "Read", "Edit", "Write", "Delete", "Move": "file_path"
      case "Search", "Grep", "Glob": "pattern"
      case "WebSearch": "query"
      case "Fetch", "WebFetch": "url"
      default: "description"
      }
    return [key: .string(arg)]
  }

  fileprivate static func promptCall(_ prompt: GuiPrompt) -> (
    tool: String, input: [String: JSONValue], event: AgentEvent
  ) {
    switch prompt {
    case .question(_, let questions):
      let input: [String: JSONValue] = ["questions": .array(questions.map(\.jsonValue))]
      // AskUserQuestion's PreToolUse is what makes a TUI session "等你回答".
      return ("AskUserQuestion", input, .toolStart(tool: "AskUserQuestion", input: input, agentId: nil))
    case .plan(_, let plan):
      let input: [String: JSONValue] = ["plan": .string(plan)]
      return ("ExitPlanMode", input, .permissionRequest(tool: "ExitPlanMode", input: input, agentId: nil))
    case .permission(let p):
      let input = toolInputOf(p.tool, p.detail)
      return (p.tool, input, .permissionRequest(tool: p.tool, input: input, agentId: nil))
    }
  }
}

extension GuiQuestion {
  fileprivate var jsonValue: JSONValue {
    .fields([
      ("question", .string(question)), ("header", header.map(JSONValue.string)),
      (
        "options",
        .array(
          options.map {
            .fields([("label", .string($0.label)), ("description", $0.description.map(JSONValue.string))])
          })
      ),
      ("multiSelect", .bool(multiSelect)),
    ])
  }
}

/// `createGuiStatusTracker()`: one per GUI session.
public final class GuiStatusTracker {
  private enum Seen { case running, done }
  /// By chat item id: the last state seen of each tool row.
  private var tools: [String: Seen] = [:]
  private var prompts: [String: (tool: String, input: [String: JSONValue])] = [:]
  private var lastReply: String?

  public init() {}

  /// The agent is up (`agentSessionId`: Codex thread id, ACP session id).
  public func started(_ agentSessionId: String? = nil) -> [AgentEvent] {
    [.sessionStart(agentSessionId: agentSessionId.flatMap { $0.isEmpty ? nil : $0 })]
  }

  /// A message went to the agent: a new turn (UserPromptSubmit).
  public func sent(_ text: String) -> [AgentEvent] {
    lastReply = nil
    return [.promptSubmit(prompt: text)]
  }

  /// What the session's GuiEvents say: tools starting and ending, permissions and questions asked and answered.
  public func events(_ events: [GuiEvent]) -> [AgentEvent] {
    var out: [AgentEvent] = []
    for event in events {
      switch event {
      case .items(let changes):
        for change in changes {
          if case .text(let text) = change.item { lastReply = text.text }
          guard case .tool(let item) = change.item else { continue }
          let seen = tools[item.id]
          let input = GuiStatus.toolInputOf(item.name, item.arg)
          if item.state == .running {
            if seen == nil { out.append(.toolStart(tool: item.name, input: input, agentId: nil)) }
            tools[item.id] = .running
            continue
          }
          if seen == .done { continue }
          // Finished without a running state first (a fast call): it still was the current action for a moment.
          if seen == nil { out.append(.toolStart(tool: item.name, input: input, agentId: nil)) }
          out.append(.toolEnd(tool: item.name, input: input, ok: item.state == .ok, agentId: nil))
          tools[item.id] = .done
        }
      case .prompt(let prompt):
        if prompts[prompt.id] != nil { continue }
        let call = GuiStatus.promptCall(prompt)
        prompts[prompt.id] = (call.tool, call.input)
        out.append(call.event)
      case .promptDone(let id):
        guard let call = prompts.removeValue(forKey: id) else { continue }
        // Answered (or withdrawn): the ask is gone, like the PostToolUse of the call it was about.
        out.append(.toolEnd(tool: call.tool, input: call.input, ok: true, agentId: nil))
      case .busy(false, _):
        // A turn that ends takes its asks with it (GuiState.apply drops the prompts too).
        prompts = [:]
      default:
        continue
      }
    }
    return out
  }

  /// The turn ended (Stop / StopFailure); `message` overrides the last reply as the failure's text.
  public func turnEnd(failed: Bool, message: String? = nil) -> [AgentEvent] {
    prompts = [:]
    let reply = lastReply
    lastReply = nil
    if failed { return [.stopFailure(message: (message ?? reply).flatMap { $0.isEmpty ? nil : $0 }, reason: nil)] }
    return [.stop(message: reply.flatMap { $0.isEmpty ? nil : $0 }, workflows: nil)]
  }

  /// The agent process ended.
  public func exit() -> [AgentEvent] {
    prompts = [:]
    tools = [:]
    return [.sessionEnd(reason: "exit")]
  }
}
