// Editing an earlier message of a Claude GUI session (PRD F23 编辑, Figma 54C): Claude is restarted with
// `--resume <session> --resume-session-at <uuid>`, which keeps the conversation up to that message and appends the new
// one under it in the same JSONL (measured on 2.1.318: the cut turns stay in the file, the new prompt's `parentUuid`
// points back at the kept message). So the transcript is a tree, and only its current branch is the conversation.
// Port of src/main/gui/claude-rewind.ts; pure. Replayed against Vectors/claude-rewind.json.

/// Where to resume to edit a prompt (`resumePointOf`).
public enum ClaudeResumePoint: Hashable, Sendable {
  /// The last message before the prompt on its branch (`--resume-session-at`).
  case message(String)
  /// The prompt is the conversation's first message: a new conversation (the TS `null`).
  case newConversation
  /// Not a prompt here, or its chain runs into lines that were not read: never a new conversation by mistake (the TS
  /// `undefined`).
  case unknown
}

/// An edited message's earlier versions (Figma 90G′): each the lines an edit cut, in file order.
public struct ClaudeBranchVersions: Hashable, Sendable {
  /// The message on the current branch these are earlier versions of; nil when that line has no uuid (the TS leaves
  /// the field undefined).
  public var current: String?
  /// Line indexes of each earlier version, oldest first.
  public var older: [[Int]]

  public init(current: String?, older: [[Int]]) {
    self.current = current
    self.older = older
  }
}

public enum ClaudeRewind {
  private static func str(_ value: OrderedJSON?) -> String? { value?.string }

  /// A prompt the user typed: a `user` line whose content is text, not a tool result or a line Claude added itself.
  static func isPrompt(_ row: JSONObject?) -> Bool {
    guard let row, row["type"] == .string("user"), row["isMeta"] != .bool(true), row["isSidechain"] != .bool(true)
    else { return false }
    let content = row["message"]?.object?["content"]
    if content?.string != nil { return true }
    guard let list = content?.array else { return false }
    return !list.contains { $0.object?["type"] == .string("tool_result") }
  }

  /// One edit found while walking the rows: the prompt at `prompt` under `parent` cut what hangs under its earlier
  /// sibling; `lines` are the cut lines not cut before.
  private struct Edit {
    let parent: String
    let prompt: Int
    let lines: [Int]
  }

  /// The walk shared by currentBranch and branchVersions: a prompt whose parent already had a child starts a new
  /// branch there, and what hangs under the earlier child (written before this prompt) is cut.
  private static func walk(_ rows: [JSONObject?]) -> (keep: [Bool], edits: [Edit]) {
    var keep = rows.map { _ in true }
    var firstChild: [String: Int] = [:]
    var edits: [Edit] = []
    for (i, row) in rows.enumerated() {
      guard let parent = str(row?["parentUuid"]) else { continue }
      guard let earlier = firstChild[parent] else {
        firstChild[parent] = i
        continue
      }
      guard isPrompt(row) else { continue }
      // Drop the earlier child and everything below it, up to this prompt.
      var cut: Set<String> = []
      if let id = str(rows[earlier]?["uuid"]) { cut.insert(id) }
      var lines: [Int] = []
      for j in earlier..<i {
        guard let id = str(rows[j]?["uuid"]) else { continue }
        if j == earlier || cut.contains(str(rows[j]?["parentUuid"]) ?? "") {
          cut.insert(id)
          if keep[j] { lines.append(j) }
          keep[j] = false
          firstChild[id] = nil
        }
      }
      firstChild[parent] = i
      edits.append(Edit(parent: parent, prompt: i, lines: lines))
    }
    return (keep, edits)
  }

  /// Which lines are on the current branch. A prompt whose parent already had a child starts a new branch there: what
  /// hangs under the earlier child (written before this prompt) was cut by an edit and is left out. Lines without a
  /// uuid stay.
  public static func currentBranch(_ rows: [JSONObject?]) -> [Bool] { walk(rows).keep }

  /// Where to resume to edit the prompt `messageId`.
  public static func resumePointOf(_ rows: [JSONObject?], _ messageId: String) -> ClaudeResumePoint {
    let keep = currentBranch(rows)
    var byId: [String: JSONObject] = [:]
    for (i, row) in rows.enumerated() {
      if let row, let id = str(row["uuid"]), keep[i] { byId[id] = row }
    }
    guard let target = byId[messageId], isPrompt(target) else { return .unknown }
    var at = str(target["parentUuid"])
    // A chain longer than the lines read is a cycle (the TS would not end): not a place to resume.
    var steps = 0
    while let id = at, steps <= byId.count {
      guard let row = byId[id] else { return .unknown }
      if row["type"] == .string("user") || row["type"] == .string("assistant") { return .message(id) }
      at = str(row["parentUuid"])
      steps += 1
    }
    return at == nil ? .newConversation : .unknown
  }

  /// The edited messages of the current branch and what each edit cut (the same walk as currentBranch): a prompt whose
  /// parent already had a child makes the lines under that earlier child an older version of it. Lines an earlier edit
  /// had already cut are not part of a later version.
  public static func branchVersions(_ rows: [JSONObject?]) -> [ClaudeBranchVersions] {
    let (keep, edits) = walk(rows)
    var order: [String] = []
    var groups: [String: (current: Int, older: [[Int]])] = [:]
    for edit in edits {
      var group = groups[edit.parent] ?? (edit.prompt, [])
      if groups[edit.parent] == nil { order.append(edit.parent) }
      if !edit.lines.isEmpty { group.older.append(edit.lines) }
      group.current = edit.prompt
      groups[edit.parent] = group
    }
    return order.compactMap { parent in
      let group = groups[parent]!
      guard keep[group.current], !group.older.isEmpty else { return nil }
      return ClaudeBranchVersions(current: str(rows[group.current]?["uuid"]), older: group.older)
    }
  }
}
