// The subagents Claude Code starts inside its own session (PRD F21 v1.109, Figma 44B): the pure half of
// src/main/hooks/subagents.ts and the model label of src/shared/terminal-settings.ts. Claude writes
// `<transcript without .jsonl>/subagents/agent-<agent_id>.meta.json` as it starts one (`description`, `agentType`,
// `requestShape`, sometimes `model`) and the subagent's own transcript beside it (PRD §6.14, measured on 2.1.316).
// Only Claude has subagent files the TS reads; Codex, Gemini, Qwen, OpenCode and Pi are not covered. WaviCore's
// SubagentWatcher reads the files after hooks; Vectors/subagents.json holds these functions' outputs.

/// What `agent-<id>.meta.json` says.
public struct SubagentMeta: Hashable, Sendable {
  public var title: String?
  public var model: String?
  /// A foreground subagent cannot outlive its turn; a background one can.
  public var foreground: Bool
  /// An agent-teams teammate (`taskKind: in_process_teammate`): drawn in the team's lanes, not as a subagent.
  public var teammate: Bool

  public init(title: String? = nil, model: String? = nil, foreground: Bool, teammate: Bool = false) {
    self.title = title
    self.model = model
    self.foreground = foreground
    self.teammate = teammate
  }
}

public enum Subagents {
  /// The meta file is a few hundred bytes. The model is in the subagent transcript's `model` attachment, ~87 KB in,
  /// the first assistant line at ~255 KB (2.1.316, PRD §6.14 v1.110).
  public static let metaBytes = 64 * 1024
  public static let headBytes = 1024 * 1024
  /// A subagent whose meta or model was not there yet is read again on a later hook, at most this often.
  public static let retryMs = 2_000
  /// And on its own this many times, `retryMs` apart: a subagent in one long tool call sends no hook to retry on.
  public static let timedRetries = 3

  /// Claude's `agent_id` (`/^[A-Za-z0-9_-]{1,128}$/`; `a` + 16 hex on 2.1.316), never a compaction's own run
  /// (`acompact-<id>`); anything else never becomes part of a path.
  public static func subagentId(of payload: JSONValue) -> String? {
    guard let id = payload["agent_id"]?.string else { return nil }
    guard JSCheck.matches(id, all: JSCheck.alnum(or: "_-"), min: 1, max: 128) else { return nil }
    return id.jsStarts(with: "acompact-") ? nil : id
  }

  /// A Claude model id as the CLI names it (`claude-opus-5-5` → `Opus 5.5`); anything else as written, cleaned.
  public static func claudeModelLabel(_ raw: String?) -> String? {
    guard let raw else { return nil }
    guard idShape.test(raw), let m = label.exec(raw), let family = m[1], let major = m[2] else {
      return AgentTitle.clean(raw)
    }
    // `[a-z]+`: the first letter's capital is ASCII.
    let capital = JSText.string([family.utf16.first! - 0x20]) + family.jsDropFirst(1)
    return "\(capital) \(major)" + (m[3].map { ".\($0)" } ?? "")
  }

  private static let idShape = JSRegex("^claude-[a-z]+-\\d")
  /// terminal-settings.ts `claudeModelLabel`.
  private static let label = JSRegex("claude-([a-z]+)-(\\d+)(?:-(\\d{1,2})(?!\\d))?")

  /// The meta file: the task is `description`, else the agent's `name`, else its type. Nil when it is not an object.
  public static func parseMeta(_ text: String) -> SubagentMeta? {
    guard let value = OrderedJSON.parse(text)?.object else { return nil }
    let title =
      AgentTitle.clean(value["description"]) ?? AgentTitle.clean(value["name"]) ?? AgentTitle.clean(value["agentType"])
    return SubagentMeta(
      title: title, model: claudeModelLabel(value["model"]?.string),
      foreground: value["requestShape"] == .string("foreground"),
      teammate: value["taskKind"] == .string("in_process_teammate"))
  }

  /// The model in a subagent's transcript head: its `model` attachment's display name (`identity.marketingName`),
  /// else the model of the first assistant line. The listings before them are skipped unparsed.
  public static func transcriptModel(_ text: String) -> String? {
    for line in text.jsSplit("\n") {
      let named = line.utf8Contains("\"marketingName\"")
      if !named && !line.utf8Contains("\"type\":\"assistant\"") { continue }
      // A line cut at the end of the head does not parse.
      guard let entry = OrderedJSON.parse(line)?.object else { continue }
      if named, let attachment = entry["attachment"]?.object, attachment["type"] == .string("model"),
        let identity = attachment["identity"]?.object,
        let name = AgentTitle.clean(identity["marketingName"]) ?? claudeModelLabel(identity["modelId"]?.string)
      {
        return name
      }
      if entry["type"] == .string("assistant"), let message = entry["message"]?.object,
        let model = claudeModelLabel(message["model"]?.string)
      {
        return model
      }
    }
    return nil
  }
}
