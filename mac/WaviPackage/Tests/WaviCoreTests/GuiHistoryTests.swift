// Reading a GUI session's earlier conversation back from the agent's own files (src/main/gui/history.ts): Claude
// transcripts with an edit, Codex rollouts, Pi session files, in a temporary folder that stands in for ~/.claude,
// ~/.codex and ~/.pi (never the real ones). Line shapes from claude-rewind.vectors.test.ts, transcript-chat.test.ts and
// pi-rpc.test.ts.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

/// A fresh folder for one test (resolved, so paths compare with what realpath gives), removed when it ends.
private final class Scratch: Sendable {
  let path: String

  init() throws {
    let made = FileManager.default.temporaryDirectory.appendingPathComponent("wavi-history-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
    guard let real = Darwin.realpath(made, nil) else { throw POSIXError(.ENOENT) }
    defer { free(real) }
    path = String(cString: real)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  func at(_ name: String) -> String { path + "/" + name }

  @discardableResult func dir(_ name: String) throws -> String {
    try FileManager.default.createDirectory(atPath: at(name), withIntermediateDirectories: true)
    return at(name)
  }

  @discardableResult func file(_ name: String, _ lines: [String]) throws -> String {
    try dir((name as NSString).deletingLastPathComponent)
    try Data(lines.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: at(name)))
    return at(name)
  }

  func link(_ name: String, to target: String) throws {
    try FileManager.default.createSymbolicLink(atPath: at(name), withDestinationPath: target)
  }
}

/// `kind text` of each item: a tool row as `name arg output`.
private func summary(_ items: [ChatItem]?) -> [String] {
  (items ?? []).map { item in
    switch item {
    case .user(let u): "user \(u.text)"
    case .text(let t): "text \(t.text)"
    case .thinking(let t): "thinking \(t.text)"
    case .tool(let t): "tool \(t.name) \(t.arg) \(t.output ?? "")"
    case .system(let s): "system \(s.text)"
    case .unknown: "unknown"
    }
  }
}

// What Claude 2.1.318 wrote when a message was edited: APPLE, BANANA, then a resume at the reply to APPLE and CHERRY.
private let claudeLines = [
  #"{"type":"user","uuid":"u1","parentUuid":null,"timestamp":"2026-11-01T10:00:00Z","message":{"role":"user","content":"APPLE"}}"#,
  #"{"type":"attachment","uuid":"a1","parentUuid":"u1"}"#,
  #"{"type":"assistant","uuid":"r1","parentUuid":"a1","timestamp":"2026-11-01T10:00:01Z","message":{"id":"m1","content":[{"type":"text","text":"red"}]}}"#,
  #"{"type":"attachment","uuid":"a2","parentUuid":"r1"}"#,
  #"{"type":"user","uuid":"u2","parentUuid":"a2","timestamp":"2026-11-01T10:00:02Z","message":{"role":"user","content":"BANANA"}}"#,
  #"{"type":"attachment","uuid":"a3","parentUuid":"u2"}"#,
  #"{"type":"assistant","uuid":"r2","parentUuid":"a3","timestamp":"2026-11-01T10:00:03Z","message":{"id":"m2","content":[{"type":"text","text":"yellow"}]}}"#,
  #"{"type":"queue-operation"}"#,
  #"{"type":"user","uuid":"u3","parentUuid":"r1","timestamp":"2026-11-01T10:00:04Z","message":{"role":"user","content":"CHERRY"}}"#,
  #"{"type":"assistant","uuid":"r3","parentUuid":"u3","timestamp":"2026-11-01T10:00:05Z","message":{"id":"m3","content":[{"type":"text","text":"dark red"}]}}"#,
  "",
]

private func codexLine(_ type: String, _ payload: String) -> String {
  #"{"timestamp":"2026-11-08T10:00:00.000Z","type":"\#(type)","payload":\#(payload)}"#
}

private let codexLines = [
  codexLine("session_meta", #"{"cwd":"/w"}"#),
  codexLine(
    "response_item", #"{"type":"message","role":"developer","content":[{"type":"input_text","text":"You are Codex"}]}"#),
  codexLine(
    "response_item",
    #"{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>\n<cwd>x</cwd>"}]}"#),
  codexLine(
    "response_item", #"{"type":"message","id":"q","role":"user","content":[{"type":"input_text","text":"加个测试"}]}"#),
  codexLine(
    "response_item",
    #"{"type":"function_call","name":"exec_command","call_id":"c1","arguments":"{\"cmd\":\"npm test\"}"}"#),
  codexLine("response_item", #"{"type":"function_call_output","call_id":"c1","output":"ok 3 passed"}"#),
  codexLine(
    "response_item",
    #"{"type":"message","id":"a","role":"assistant","content":[{"type":"output_text","text":"DONE"}]}"#),
  codexLine("event_msg", #"{"type":"agent_message","message":"DONE"}"#),
  codexLine("event_msg", #"{"type":"turn_aborted","reason":"interrupted"}"#),
]

// Pi 0.84.1's session file (version 3) with a branch from the model change: the active one is the last.
private let piLines = [
  #"{"type":"session","version":3,"id":"f28a","cwd":"/w"}"#,
  #"{"type":"model_change","id":"m","parentId":null,"provider":"deepseek","modelId":"deepseek-v4-flash"}"#,
  #"{"type":"message","id":"u1","parentId":"m","message":{"role":"user","content":[{"type":"text","text":"first try"}],"timestamp":1}}"#,
  #"{"type":"message","id":"a1","parentId":"u1","message":{"role":"assistant","content":[{"type":"text","text":"dropped"}]}}"#,
  #"{"type":"message","id":"u2","parentId":"m","message":{"role":"user","content":[{"type":"text","text":"read it"}],"timestamp":2}}"#,
  #"{"type":"message","id":"a2","parentId":"u2","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hmm"},{"type":"toolCall","id":"c","name":"read","arguments":{"path":"/w/a.txt"}}]}}"#,
  #"{"type":"message","id":"r","parentId":"a2","message":{"role":"toolResult","toolCallId":"c","toolName":"read","content":[{"type":"text","text":"hello"}],"isError":false}}"#,
  "not json",
  #"{"type":"message","id":"a3","parentId":"r","message":{"role":"assistant","content":[{"type":"text","text":"It says hello."}]}}"#,
]

// MARK: - Claude

@Test func claudeTranscriptIsFoundForTheFolderAsGivenAndAsResolved() throws {
  let s = try Scratch()
  let projects = try s.dir("claude/projects")
  let dirs = AgentDataDirs(claudeProjects: [s.at("other/projects"), projects], codexHome: s.at("codex"))
  try s.dir("work/proj")
  try s.link("link", to: "work")
  let real = s.at("work/proj")
  let folder = GuiHistory.claudeProjectFolder(real)
  let transcript = try s.file("claude/projects/\(folder)/abc.jsonl", claudeLines)

  #expect(GuiHistory.claudeTranscriptFor(real, agentSessionId: "abc", dirs: dirs) == transcript)
  // Through a symlink: Claude names the folder after the resolved path.
  #expect(GuiHistory.claudeTranscriptFor(s.at("link/proj"), agentSessionId: "abc", dirs: dirs) == transcript)
  #expect(GuiHistory.claudeTranscriptFor(real, agentSessionId: "nope", dirs: dirs) == nil)
  // A folder that is gone: only its name as given.
  #expect(GuiHistory.claudeTranscriptFor(s.at("gone"), agentSessionId: "abc", dirs: dirs) == nil)
  // An id that climbs out of the projects folder is never read.
  try s.file("claude/x.jsonl", ["{}"])
  #expect(GuiHistory.claudeTranscriptFor(real, agentSessionId: "../../x", dirs: dirs) == nil)
}

@Test func claudeProjectFolderCountsUTF16Units() {
  #expect(GuiHistory.claudeProjectFolder("/w/中文😀.a_b") == "-w-" + "--" + "--" + "-a-b")
}

@Test func claudeTranscriptKeepsOnlyTheCurrentBranch() async throws {
  let s = try Scratch()
  let path = try s.file("t.jsonl", claudeLines)
  let items = await GuiHistory.readTranscript(TranscriptSource(agent: .claude, path: path), lang: .en)
  #expect(summary(items) == ["user APPLE", "text red", "user CHERRY", "text dark red"])
  #expect(
    await GuiHistory.readTranscript(TranscriptSource(agent: .claude, path: s.at("missing.jsonl")), lang: .en) == nil)
}

@Test func claudeBranchesGiveTheEarlierVersionsAsChat() async throws {
  let s = try Scratch()
  let path = try s.file("t.jsonl", claudeLines)
  let branches = await GuiHistory.claudeBranches(path, lang: .en)
  #expect(branches.map(\.messageId) == ["u3"])
  #expect(branches.first.map { $0.older.map(summary) } == [["user BANANA", "text yellow"]])
  #expect(await GuiHistory.claudeBranches(s.at("missing.jsonl"), lang: .en) == [])
}

@Test func claudeResumePoints() async throws {
  let s = try Scratch()
  let path = try s.file("t.jsonl", claudeLines)
  #expect(await GuiHistory.claudeResumePoint(path, messageId: "u3") == .message("r1"))
  #expect(await GuiHistory.claudeResumePoint(path, messageId: "u1") == .newConversation)
  #expect(await GuiHistory.claudeResumePoint(path, messageId: "nope") == .unknown)
  #expect(await GuiHistory.claudeResumePoint(s.at("missing.jsonl"), messageId: "u3") == .unknown)
}

// MARK: - Codex

@Test func codexRolloutIsTheNewestDayFolderThatHoldsTheThread() async throws {
  let s = try Scratch()
  let thread = "01a14f0b-cdfa-7870-bb4c-f75f727cb4ae"
  let sessions = "codex/sessions"
  try s.file("\(sessions)/2026/9/30/rollout-2026-09-30T10-00-00-\(thread).jsonl", codexLines)
  // Month 10 sorts above 9 as a number, not as text.
  let newest = try s.file("\(sessions)/2026/10/01/rollout-2026-10-01T10-00-00-\(thread).jsonl", codexLines)
  try s.file("\(sessions)/2026/10/02/rollout-2026-10-02T10-00-00-other.jsonl", [])
  try s.file("\(sessions)/2026/10/03/notes-\(thread).jsonl", [])
  try s.dir("\(sessions)/2026/x")
  try s.file("\(sessions)/2026/11", [])
  #expect(await GuiHistory.codexRolloutFor(thread, codexHome: s.at("codex")) == newest)
  #expect(await GuiHistory.codexRolloutFor("nope", codexHome: s.at("codex")) == nil)
  #expect(await GuiHistory.codexRolloutFor(thread, codexHome: s.at("no-codex")) == nil)

  let items = await GuiHistory.readTranscript(TranscriptSource(agent: .codex, path: newest), lang: .en)
  #expect(items?.map(\.kind) == ["user", "tool", "text", "system"])
  #expect(summary(items).prefix(3) == ["user 加个测试", "tool Bash npm test ok 3 passed", "text DONE"])
}

@Test func codexSearchStopsAfterFourHundredDayFolders() async throws {
  let s = try Scratch()
  let thread = "t1"
  for day in 1...400 { try s.dir("codex/sessions/2026/12/\(day + 100)") }
  try s.file("codex/sessions/2026/12/100/rollout-x-\(thread).jsonl", [])
  #expect(await GuiHistory.codexRolloutFor(thread, codexHome: s.at("codex")) == nil)
  try FileManager.default.removeItem(atPath: s.at("codex/sessions/2026/12/101"))
  #expect(
    await GuiHistory.codexRolloutFor(thread, codexHome: s.at("codex"))
      == s.at("codex/sessions/2026/12/100/rollout-x-\(thread).jsonl"))
}

// MARK: - Pi

@Test func piSessionFileIsInTheFolderOfTheWorkingFolderFirst() async throws {
  let s = try Scratch()
  let root = try s.dir("pi/sessions")
  #expect(GuiHistoryPaths.piSessionFolder("/Users/m/a:b") == "--Users-m-a-b--")
  let own = try s.file("pi/sessions/\(GuiHistoryPaths.piSessionFolder("/w/p"))/2026-11-08T14-14-42-627Z_abc.jsonl", [])
  let elsewhere = try s.file("pi/sessions/--elsewhere--/2026-11-08T00-00-00-000Z_def.jsonl", [])
  #expect(await GuiHistory.piSessionFileFor("abc", sessionsDir: root, cwd: "/w/p") == own)
  #expect(await GuiHistory.piSessionFileFor("def", sessionsDir: root, cwd: "/w/p") == elsewhere)
  #expect(await GuiHistory.piSessionFileFor("nope", sessionsDir: root) == nil)
  #expect(await GuiHistory.piSessionFileFor("abc", sessionsDir: s.at("no-pi")) == nil)

  // The working folder through a symlink: Pi names the folder after the resolved one.
  try s.dir("work/proj")
  try s.link("link", to: s.at("work"))
  let resolved = try s.file("pi/sessions/\(GuiHistoryPaths.piSessionFolder(s.at("work/proj")))/t_ghi.jsonl", [])
  #expect(await GuiHistory.piSessionFileFor("ghi", sessionsDir: root, cwd: s.at("link/proj")) == resolved)

  // A symlinked folder in the sessions folder is not a directory entry (Node's Dirent.isDirectory).
  try s.file("pi-other/x_jkl.jsonl", [])
  try s.link("pi/sessions/--linked--", to: s.at("pi-other"))
  #expect(await GuiHistory.piSessionFileFor("jkl", sessionsDir: root) == nil)
}

@Test func piHistoryIsTheActiveBranch() async throws {
  let s = try Scratch()
  let path = try s.file("s.jsonl", piLines)
  let items = await GuiHistory.readPiHistory(path, cwd: "/w", lang: .en)
  #expect(summary(items) == ["user read it", "thinking hmm", "tool Read a.txt hello", "text It says hello."])
  #expect(await GuiHistory.readPiHistory(s.at("missing.jsonl"), cwd: "/w", lang: .en) == nil)
}

// MARK: - Files as Node reads them

@Test func readLinesKeepsTheNewestPartFromALineStart() throws {
  let s = try Scratch()
  let path = try s.file("a.jsonl", ["aaa", "bbb", "ccc"])
  #expect(GuiHistory.readLines(path, maxBytes: 6) == ["ccc"])
  #expect(GuiHistory.readLines(path) == ["aaa", "bbb", "ccc"])
  // No line break in the part read: all of it.
  #expect(GuiHistory.readLines(path, maxBytes: 2) == ["cc"])
  // Split on the byte, so a CRLF line keeps its CR; a final newline leaves an empty line.
  let crlf = try s.file("b.jsonl", ["x\r", "y", ""])
  #expect(GuiHistory.readLines(crlf) == ["x\r", "y", ""])
  let empty = try s.file("c.jsonl", [])
  #expect(GuiHistory.readLines(empty) == [""])
  #expect(GuiHistory.readLines(s.at("missing")) == nil)
  #expect(GuiHistory.readLines(try s.dir("folder")) == nil)
}

@Test func realpathKeepsTheCaseAndFollowsLinks() throws {
  let s = try Scratch()
  try s.dir("a/b")
  try s.link("rel", to: "a/b")
  try s.link("abs", to: s.at("a"))
  try s.link("loop1", to: "loop2")
  try s.link("loop2", to: "loop1")
  #expect(GuiHistory.realpath(s.at("rel")) == s.at("a/b"))
  #expect(GuiHistory.realpath(s.at("abs/b/.")) == s.at("a/b"))
  // `..` goes up by the name, before any link is resolved (path.resolve first).
  #expect(GuiHistory.realpath(s.at("rel/..")) == s.path)
  #expect(GuiHistory.realpath(s.at("loop1")) == nil)
  #expect(GuiHistory.realpath(s.at("missing")) == nil)
  #expect(GuiHistory.realpath("/") == "/")
}
