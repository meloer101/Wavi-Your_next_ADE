// A session's title from its first prompt, then from the agent's own name for the conversation (PRD F2): the port of
// workspace-model.ts `isDefaultSessionTitle`, `titleFromFirstPrompt` and `titleFromAgent`. Precedence user > agent >
// prompt. Vectors/session-title.json holds the TS outputs.

public enum SessionTitles {
  /// At most this many code points of the first prompt's line, then `…`.
  static let promptMaxChars = 40

  /// Whether a title is still the session's default, in either language (a saved file may hold the other one).
  public static func isDefault(_ kind: AgentKind, _ title: String) -> Bool {
    switch kind {
    case .agent(let agent): title == agent.spec.label
    case .shell: title == "终端" || title == "Terminal"
    }
  }

  /// Title for a session still carrying its default name, taken from the first prompt: the first line that is not
  /// blank and not a `/` command, its runs of white space as one space, cut at 40 code points. Only a placeholder
  /// until the agent names the conversation; nil when the session already has a title or the prompt has nothing usable.
  public static func fromFirstPrompt(kind: AgentKind, title: String, source: TitleSource?, prompt: String) -> String? {
    guard source == nil, isDefault(kind, title) else { return nil }
    // By scalar, as JS splits: a Character would keep "\r\n" whole.
    let lines = prompt.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
      .map { trimJS(String(String.UnicodeScalarView($0))) }
    guard let line = lines.first(where: { !$0.isEmpty && !$0.hasPrefix("/") }) else { return nil }
    let scalars = Array(collapseJS(line).unicodeScalars)
    guard scalars.count > promptMaxChars else { return String(String.UnicodeScalarView(scalars)) }
    return String(String.UnicodeScalarView(scalars.prefix(promptMaxChars))) + "…"
  }

  /// The agent's own name for the conversation replaces the prompt placeholder and follows later renames made inside
  /// the agent. A rename in Wavi always wins; nil when nothing changes. Titles saved before `titleSource` existed may
  /// be replaced: they were almost all cut from the first prompt.
  public static func fromAgent(kind: AgentKind, title: String, source: TitleSource?, agentTitle: String) -> String? {
    if kind == .shell || source == .user { return nil }
    if source == .agent && title == agentTitle { return nil }
    return agentTitle
  }

  /// JavaScript's `\s` and `String.prototype.trim` white space.
  private static func isJSSpace(_ s: Unicode.Scalar) -> Bool {
    switch s.value {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
    default: false
    }
  }

  private static func trimJS(_ s: String) -> String {
    let scalars = Array(s.unicodeScalars)
    guard let start = scalars.firstIndex(where: { !isJSSpace($0) }),
      let end = scalars.lastIndex(where: { !isJSSpace($0) })
    else { return "" }
    return String(String.UnicodeScalarView(scalars[start...end]))
  }

  /// `s.replace(/\s+/g, ' ')`.
  private static func collapseJS(_ s: String) -> String {
    var out = String.UnicodeScalarView()
    var inSpace = false
    for scalar in s.unicodeScalars {
      if isJSSpace(scalar) {
        if !inSpace { out.append(" ") }
        inSpace = true
      } else {
        out.append(scalar)
        inSpace = false
      }
    }
    return String(out)
  }
}
