// Validation for every GUI payload the interface sends the session host (PRD F23). Port of src/main/gui/validate.ts:
// the sender is not trusted to send well-formed data; each parser returns nil for anything off shape or too long.
// Replayed against Vectors/gui-validate.json.

public enum GuiLimits {
  public static let path = 4096
  public static let text = 200_000
  public static let attachments = 32
  public static let id = 128
  public static let message = 20_000
  public static let answers = 32
  public static let question = 4_000
  public static let value = 256
}

/// A message to send: its text and attachment paths.
public struct GuiMessage: Hashable, Sendable {
  public var text: String
  public var attachments: [String]

  public init(text: String, attachments: [String]) {
    self.text = text
    self.attachments = attachments
  }
}

public enum GuiValidate {
  private static func text(_ v: OrderedJSON?, _ max: Int) -> String? { JSCheck.text(v, max: max) }

  private static func id(_ v: OrderedJSON?) -> String? {
    guard let s = v?.string, !s.isEmpty, s.jsLength <= GuiLimits.id else { return nil }
    return s
  }

  /// `^[A-Za-z0-9._:-]{1,128}$`.
  public static func parseGuiSessionId(_ value: OrderedJSON?) -> String? {
    guard let s = value?.string, JSCheck.matches(s, all: JSCheck.alnum(or: "._:-"), min: 1, max: 128) else {
      return nil
    }
    return s
  }

  public static func parseGuiLaunch(_ raw: OrderedJSON?) -> GuiLaunch? {
    guard let r = raw?.object, let sessionId = parseGuiSessionId(r["sessionId"]),
      let cwd = text(r["cwd"], GuiLimits.path), cwd.jsStarts(with: "/"),
      let agent = r["agent"]?.string.flatMap(CliAgent.init(rawValue:)), agent.gui != nil
    else { return nil }
    var launch = GuiLaunch(sessionId: sessionId, cwd: cwd, agent: agent)
    if let v = r["resumeAgentSessionId"] {
      guard AgentLaunch.isSafeAgentSessionId(v.string) else { return nil }
      launch.resumeAgentSessionId = v.string
    }
    if let v = r["model"] {
      guard let model = v.string, GuiChat.isModelId(model) else { return nil }
      launch.model = model
    }
    if let v = r["initialPrompt"] {
      guard let prompt = text(v, GuiLimits.text) else { return nil }
      if !JSText.trim(prompt).isEmpty { launch.initialPrompt = prompt }
    }
    if let v = r["permission"] {
      guard let permission = v.string.flatMap(GuiPermission.init(rawValue:)) else { return nil }
      launch.permission = permission
    }
    if let v = r["plan"] {
      guard let plan = v.bool else { return nil }
      if plan { launch.plan = true }
    }
    if let v = r["effort"] {
      guard let effort = v.string, GuiChat.isModelId(effort) else { return nil }
      launch.effort = effort
    }
    if let v = r["fast"] {
      guard let fast = v.bool else { return nil }
      launch.fast = fast
    }
    if let v = r["dispatched"] {
      guard let dispatched = v.bool else { return nil }
      if dispatched { launch.dispatched = true }
    }
    return launch
  }

  public static func parseGuiMessage(_ raw: OrderedJSON?) -> GuiMessage? {
    guard let r = raw?.object, let message = text(r["text"], GuiLimits.text), let list = r["attachments"]?.array,
      list.count <= GuiLimits.attachments
    else { return nil }
    var attachments: [String] = []
    for entry in list {
      guard let path = text(entry, GuiLimits.path), path.jsStarts(with: "/"), !path.utf16.contains(0x0A) else {
        return nil
      }
      attachments.append(path)
    }
    if JSText.trim(message).isEmpty && attachments.isEmpty { return nil }
    return GuiMessage(text: message, attachments: attachments)
  }

  public static func parseGuiAnswer(_ raw: OrderedJSON?) -> GuiAnswer? {
    guard let r = raw?.object, let answerId = id(r["id"]) else { return nil }
    var message: String?
    if let v = r["message"] {
      guard let m = text(v, GuiLimits.message) else { return nil }
      message = m
    }
    switch r["kind"]?.string {
    case "permission":
      guard let optionId = id(r["optionId"]) else { return nil }
      return .permission(id: answerId, optionId: optionId, message: message)
    case "plan":
      guard let decision = r["decision"]?.string.flatMap(GuiPlanDecision.init(rawValue:)) else { return nil }
      return .plan(id: answerId, decision: decision, message: message)
    case "question":
      guard let entries = r["answers"]?.object?.entries, entries.count <= GuiLimits.answers else { return nil }
      var answers = JSRecord<String>()
      for (question, value) in entries {
        guard question.jsLength <= GuiLimits.question, let answer = text(value, GuiLimits.message) else { return nil }
        answers[question] = answer
      }
      return .question(id: answerId, answers: answers)
    default:
      return nil
    }
  }

  /// A picker's id or value.
  public static func parseGuiValue(_ v: OrderedJSON?) -> String? {
    guard let s = v?.string, !s.isEmpty, s.jsLength <= GuiLimits.value else { return nil }
    return s
  }

  /// A queued message's new text (empty removes it).
  public static func parseGuiText(_ v: OrderedJSON?) -> String? { text(v, GuiLimits.text) }
}
