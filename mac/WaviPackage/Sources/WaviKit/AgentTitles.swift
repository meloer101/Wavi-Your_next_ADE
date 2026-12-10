// The agent's own session title (PRD F2, §6.6, §6.7): the pure half of src/main/hooks/agent-title.ts (`cleanTitle` is
// AgentTitle.clean in GuiLaunch.swift; `AgentDataDirs` and `claudeTranscriptPath` are in GuiHistoryPaths.swift). Claude
// and Codex name every conversation with a small model on the user's own plan; Wavi only reads that name back.
// - Claude writes `{"type":"ai-title","aiTitle"}` (and `{"type":"custom-title","customTitle"}` for /rename) into the
//   transcript, re-appended near the tail every turn.
// - Codex (TUI ≥ 0.163) appends `{"id":<session_id>,"thread_name"}` to $CODEX_HOME/session_index.jsonl after the first
//   turn ends.
// The other agents (Gemini, Qwen, OpenCode, Pi) have no such file the TS reads. WaviCore's AgentTitleWatcher reads the
// files after hooks; Vectors/agent-title.json holds the parsers' outputs.

extension AgentTitle {
  /// Transcripts can be large; the title entries sit within the last turn, so the tail is enough.
  public static let claudeTailBytes = 4 * 1024 * 1024
  public static let codexTailBytes = 1024 * 1024

  /// When to look again after a hook. Claude names the session ~4 s after the first prompt, in parallel with the reply;
  /// Codex names it after the first turn ends, as long as its title request takes. A Claude session without a title
  /// shows the first prompt in its place, so it is looked at more often, and its Stop keeps looking.
  public static let claudeAfterPromptMs = [3_000, 8_000, 20_000]
  public static let claudeUnnamedAfterPromptMs = [1_500, 3_000, 4_500, 6_000, 8_000, 12_000, 20_000]
  public static let claudeUnnamedAfterStopMs = [0, 3_000, 8_000]
  public static let codexAfterStopMs = [0, 2_000, 6_000, 15_000, 30_000]

  /// `cleanTitle(raw)` of a value read out of JSON: nil for anything but a string.
  static func clean(_ raw: OrderedJSON?) -> String? {
    guard case .string(let s)? = raw else { return nil }
    return clean(s)
  }

  /// Claude's display rule: the latest /rename wins over the latest generated title.
  public static func parseClaudeTitle(_ text: String) -> String? {
    var ai: String?
    var custom: String?
    for line in text.jsSplit("\n") where line.utf8Contains("-title\"") {
      guard let entry = OrderedJSON.parse(line)?.object else { continue }
      if entry["type"] == .string("custom-title") {
        custom = clean(entry["customTitle"]) ?? custom
      } else if entry["type"] == .string("ai-title") {
        ai = clean(entry["aiTitle"]) ?? ai
      }
    }
    return custom ?? ai
  }

  /// The latest `thread_name` recorded for `threadId` (a rename appends another line).
  public static func parseCodexTitle(_ text: String, threadId: String) -> String? {
    var title: String?
    for line in text.jsSplit("\n") where line.utf8Contains(threadId) {
      guard let entry = OrderedJSON.parse(line)?.object, entry["id"]?.string?.jsEquals(threadId) == true else {
        continue
      }
      title = clean(entry["thread_name"]) ?? title
    }
    return title
  }
}

extension String {
  /// `includes(part)` by bytes: for well-formed strings the same answer as JavaScript's UTF-16 search, without copying
  /// a long line into an array.
  func utf8Contains(_ part: String) -> Bool {
    part.isEmpty || utf8.firstRange(of: part.utf8) != nil
  }
}
