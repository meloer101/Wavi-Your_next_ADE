// The Swift protocol types against the Mac's: src/shared/remote-wire-samples.json is written from the Mac's own types
// (src/main/remote/wire-samples.test.ts). Commands must come out exactly as the Mac's samples; events and answers must
// decode with the type the app reads them with and keep every field through a round trip, except the ones listed below
// that the app deliberately does not read. A field the Mac renames or adds to a command, or renames in what it sends,
// fails here.
import Foundation
import Testing
@testable import Wavi

private final class Marker {}

private struct Samples {
  let commands: [String: JSONValue]
  let shipActions: [String: JSONValue]
  let events: [String: JSONValue]
  let results: [String: JSONValue]

  static func load() throws -> Samples {
    let url = try #require(Bundle(for: Marker.self).url(forResource: "remote-wire-samples", withExtension: "json"))
    let root = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
    func section(_ key: String) throws -> [String: JSONValue] {
      guard case .object(let o)? = root[key] else { throw Missing(what: key) }
      return o
    }
    return Samples(commands: try section("commands"), shipActions: try section("shipActions"), events: try section("events"), results: try section("results"))
  }
}

private struct Missing: Error, CustomStringConvertible {
  let what: String
  var description: String { "missing \(what)" }
}

private func text(_ v: JSONValue, _ key: String) throws -> String {
  guard let s = v[key]?.string else { throw Missing(what: key) }
  return s
}

private func number(_ v: JSONValue, _ key: String) throws -> Double {
  guard case .number(let n)? = v[key] else { throw Missing(what: key) }
  return n
}

private func decoded<T: Decodable>(_ v: JSONValue?, _ type: T.Type, _ key: String) throws -> T {
  guard let value = v?.decode(T.self) else { throw Missing(what: key) }
  return value
}

// MARK: - Fields the app does not read

// Key paths relative to the sample's payload; `[]` stands for any array element. Each entry is a field the Mac sends
// that the phone deliberately leaves alone. The test also fails when an entry is no longer in the samples or the app
// starts reading it, so this list stays true.
private let chatItemUnread: [String] = []

private func items(_ prefix: String) -> [String] { chatItemUnread.map { "\(prefix)[].\($0)" } }

private let promptUnread = [
  // Directories 总是允许 would add to the session: the phone's prompt sheet shows the rules only.
  "allowAlways.directories",
  // A question's short header: the phone shows the question itself.
  "questions[].header",
]

private let helloUnread = [
  // The Mac app's version: the phone checks `protocol` only.
  "version",
]

private let sessionsUnread = [
  // Whether the turn edited files: the phone's checks line does not show it. The Mac still sends it for older phones.
  "sessions[].checks.edited",
]

private let githubBoardUnread = [
  // A row's link: the phone opens a row's detail, which has its own `url`. The Mac still sends it for older phones.
  "projects[].board.issues[].url",
  "projects[].board.prs[].url",
  // The passed count: the phone's 看板 shows the failing checks and the state only.
  "projects[].board.prs[].checks.passed",
]

private let gitChangesUnread = [
  // The base's full ref is for main's fileDiff; the phone asks for a diff by scope.
  "baseRef",
  // Untracked files past the cap: the phone lists what it gets.
  "untrackedOmitted",
]

private let newSessionInfoUnread = [
  // Where the Mac puts worktrees, folder names taken there, the .worktreeinclude list and the setup script: the Mac's
  // worktree creation reads them, the phone only picks base, branch and agent.
  "info.worktreesDir",
  "info.takenFolders",
  "info.includeFiles",
  "info.includeCount",
  "info.hasSetup",
  // Which worktree has a branch out: the phone checks a new branch name against the branch names only.
  "info.branches[].worktreePath",
  "info.branches[].inMainCheckout",
]

// MARK: - Key paths

/// Leaf values by key path (`a.b[2].c`); an empty object or array is a leaf of its own.
private func leaves(_ v: JSONValue, _ path: String = "", into out: inout [String: JSONValue]) {
  switch v {
  case .object(let o) where !o.isEmpty:
    for (k, child) in o { leaves(child, path.isEmpty ? k : "\(path).\(k)", into: &out) }
  case .array(let a) where !a.isEmpty:
    for (i, child) in a.enumerated() { leaves(child, "\(path)[\(i)]", into: &out) }
  default:
    out[path] = v
  }
}

private func pattern(of path: String) -> String { path.replacing(/\[\d+\]/, with: "[]") }

private func isIgnored(_ path: String, _ ignored: [String]) -> Bool {
  let p = pattern(of: path)
  return ignored.contains { p == $0 || p.hasPrefix("\($0).") || p.hasPrefix("\($0)[") }
}

/// `sample` decoded as `T` and encoded again keeps every value the sample has, the ignored paths aside.
private func expectRoundTrip<T: Codable>(_ type: T.Type, _ sample: JSONValue?, ignoring ignored: [String] = [], _ name: String) throws {
  let sample = try #require(sample, "\(name): no payload")
  let value: T
  do {
    value = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(sample))
  } catch {
    Issue.record("\(name): does not decode as \(T.self): \(error)")
    return
  }
  let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
  var want: [String: JSONValue] = [:]
  var got: [String: JSONValue] = [:]
  leaves(sample, into: &want)
  leaves(back, into: &got)
  var lost: [String] = []
  for (path, expected) in want.sorted(by: { $0.key < $1.key }) where !isIgnored(path, ignored) {
    let have = got[path]
    // A null the Mac sends is an absent optional to Swift.
    if expected == .null, have == nil || have == .null { continue }
    if have != expected { lost.append("\(path): \(expected) → \(have.map { "\($0)" } ?? "missing")") }
  }
  #expect(lost.isEmpty, "\(name) (\(T.self)) loses fields the Mac sends:\n\(lost.joined(separator: "\n"))")
  for entry in ignored {
    #expect(want.keys.contains { isIgnored($0, [entry]) }, "\(name): ignored \(entry) is not in the sample any more")
    #expect(!got.keys.contains { isIgnored($0, [entry]) }, "\(name): the app reads \(entry) now; drop it from the ignore list")
  }
}

// MARK: - Commands

private func shipAction(_ v: JSONValue?) throws -> ShipAction {
  let a = try #require(v, "ship action")
  switch try text(a, "do") {
  case "start": return .start(exit: try text(a, "exit"))
  case "edit": return .edit(try decoded(a["texts"], RemoteShip.Texts.self, "texts"))
  case "submit": return .submit
  case "retry": return .retry
  case "cancel": return .cancel
  case "conflicts": return .conflicts
  case "switch-pr": return .switchPr
  case let other: throw Missing(what: "a ShipAction for \(other)")
  }
}

/// The app's command built from the sample's values; its `fields` must then be the sample itself.
private func command(_ type: String, _ v: JSONValue) throws -> PhoneCommand {
  switch type {
  case "snapshot": return .snapshot
  case "terminal": return .terminal(session: try text(v, "session"), cols: Int(try number(v, "cols")), rows: Int(try number(v, "rows")))
  case "terminal-key": return .terminalKey(session: try text(v, "session"), key: try text(v, "key"))
  case "terminal-scroll": return .terminalScroll(session: try text(v, "session"), rows: Int(try number(v, "rows")))
  case "restart": return .restart(session: try text(v, "session"))
  case "watch": return .watch(session: v["session"]?.string)
  case "feed": return .feed(session: try text(v, "session"), before: Int(try number(v, "before")))
  case "send": return .send(session: try text(v, "session"), text: try text(v, "text"), photos: try decoded(v["photos"], [RemotePhoto].self, "photos"))
  case "interrupt": return .interrupt(session: try text(v, "session"))
  case "permission": return .permission(prompt: try text(v, "prompt"), decision: try text(v, "decision"), message: v["message"]?.string)
  case "plan": return .plan(prompt: try text(v, "prompt"), decision: try text(v, "decision"))
  case "answer": return .answer(prompt: try text(v, "prompt"), answers: try decoded(v["answers"], [String: String].self, "answers"))
  case "new-session-info": return .newSessionInfo(project: try text(v, "project"))
  case "agent-models": return .agentModels(agent: try text(v, "agent"))
  case "new-session":
    return .newSession(
      project: try text(v, "project"),
      workdir: try text(v, "workdir"),
      agent: try text(v, "agent"),
      base: try text(v, "base"),
      branch: try text(v, "branch"),
      prompt: try text(v, "prompt"),
      model: try text(v, "model"),
      task: try decoded(v["task"], GitHubTask.self, "task"),
      effort: try text(v, "effort"),
      permission: try text(v, "permission"),
      photos: try decoded(v["photos"], [RemotePhoto].self, "photos")
    )
  case "changes": return .changes(session: try text(v, "session"))
  case "diff":
    return .diff(session: try text(v, "session"), path: try text(v, "path"), scope: try text(v, "scope"), oldPath: try text(v, "oldPath"), untracked: v["untracked"] == .bool(true))
  case "file": return .file(session: try text(v, "session"), path: try text(v, "path"))
  case "exits": return .exits(session: try text(v, "session"))
  case "ship": return .ship(session: try text(v, "session"), action: try shipAction(v["action"]))
  case "archive": return .archive(session: try text(v, "session"))
  case "set-setting": return .setSetting(session: try text(v, "session"), kind: try text(v, "kind"), value: try text(v, "value"))
  case "github-board": return .githubBoard(scope: try text(v, "scope"), force: v["force"] == .bool(true))
  case "github-detail": return .githubDetail(project: try text(v, "project"), kind: try text(v, "kind"), number: Int(try number(v, "number")))
  case "github-start": return .githubStart(project: try text(v, "project"), kind: try text(v, "kind"), number: Int(try number(v, "number")))
  case "mark-read": return .markRead(session: try text(v, "session"))
  case "rename": return .rename(session: try text(v, "session"), title: try text(v, "title"))
  case "show-on-mac": return .showOnMac(session: try text(v, "session"))
  case "archived": return .archived
  case "restore": return .restore(worktree: try text(v, "worktree"))
  case "commands": return .commands(session: try text(v, "session"))
  case "schedules": return .schedules
  case "schedule-save": return .scheduleSave(schedule: v["schedule"]?.string, draft: try decoded(v["draft"], ScheduleDraft.self, "draft"))
  case "schedule-act": return .scheduleAct(schedule: try text(v, "schedule"), act: try text(v, "act"))
  case "mac-settings": return .macSettings
  case "mac-setting": return .macSetting(key: try text(v, "key"), value: v["value"] == .bool(true))
  case "instructions": return .instructions
  case "port-base": return .portBase(Int(try number(v, "value")))
  case "agents": return .agents
  case "issue-rules": return .issueRules
  case "files": return .files(session: try text(v, "session"), dir: try text(v, "dir"))
  case "review": return .review(session: try text(v, "session"), agent: try text(v, "agent"))
  case "issue-project": return .issueProject(project: try text(v, "project"), draft: try decoded(v["draft"], IssueWatchDraft.self, "draft"))
  case "issue-settings": return .issueSettings(try decoded(v["settings"], IssueWatchBounds.self, "settings"))
  case "instruction-read": return .instructionRead(agent: try text(v, "agent"))
  case "instruction-write": return .instructionWrite(agent: try text(v, "agent"), text: try text(v, "text"), previous: try text(v, "previous"))
  default: throw Missing(what: "a PhoneCommand for \(type)")
  }
}

@Suite struct WireTests {
  @Test func commandsAreWhatTheMacParses() throws {
    let samples = try Samples.load().commands
    #expect(!samples.isEmpty)
    for (type, sample) in samples.sorted(by: { $0.key < $1.key }) {
      let built: PhoneCommand
      do {
        built = try command(type, sample)
      } catch {
        Issue.record("command \(type): \(error)")
        continue
      }
      #expect(JSONValue.object(built.fields) == sample, "command \(type)")
    }
  }

  @Test func shipActionsAreWhatTheMacParses() throws {
    let samples = try Samples.load().shipActions
    #expect(!samples.isEmpty)
    for (name, sample) in samples.sorted(by: { $0.key < $1.key }) {
      #expect(try shipAction(sample).json == sample, "ship action \(name)")
    }
  }

  /// As RemoteClient.receive reads each event's `data`.
  @Test func eventsDecodeAsTheAppReadsThem() throws {
    let samples = try Samples.load().events
    #expect(!samples.isEmpty)
    for (name, sample) in samples.sorted(by: { $0.key < $1.key }) {
      #expect(sample["event"] == .string(name))
      let data = sample["data"]
      switch name {
      case "hello": try expectRoundTrip(Hello.self, data, ignoring: helloUnread, "event hello")
      case "sessions": try expectRoundTrip(RemoteSessionList.self, data, ignoring: sessionsUnread, "event sessions")
      case "prompts": try expectRoundTrip([RemotePrompt].self, data, ignoring: promptUnread.map { "[].\($0)" }, "event prompts")
      case "feed": try expectRoundTrip(FeedUpdate.self, data, ignoring: items("items"), "event feed")
      case "terminal": try expectRoundTrip(TerminalUpdate.self, data, "event terminal")
      default: Issue.record("event \(name): RemoteClient.receive does not read it")
      }
    }
  }

  /// PRD F22 v1.230 ④: the context ring's figures and the vendors' plan windows, read by value (the round trip above
  /// only says no field is lost).
  @Test func contextAndUsageDecodeWithTheMacsValues() throws {
    let list = try decoded(try Samples.load().events["sessions"]?["data"], RemoteSessionList.self, "event sessions")
    let context = try #require(list.sessions.first?.context)
    #expect(context == RemoteContext(percent: 86, usedTokens: 172_000, windowTokens: 200_000, markPercent: 92, high: true))
    #expect(list.sessions.last?.context == nil)
    #expect(list.sessions.first?.usageVendor == "claude" && list.sessions.last?.usageVendor == nil)
    let claude = try #require(list.usage?.first { $0.vendor == "claude" })
    #expect(claude.plan == "Max")
    #expect(claude.windows.map(\.id) == ["300", "10080:Sonnet"])
    #expect(claude.windows.first?.resetsAt == 1_730_000_900_000)
    // Every new field is optional: an older Mac's list still decodes.
    let old = Data(#"{"projects":[],"sessions":[{"id":"s","projectId":"p","title":"t","agent":"claude","status":"idle","activity":1}]}"#.utf8)
    let decodedOld = try JSONDecoder().decode(RemoteSessionList.self, from: old)
    #expect(decodedOld.usage == nil && decodedOld.sessions.first?.context == nil)
  }

  /// PRD v1.243: the group, read by value; an older Mac sends neither, a kind this phone does not know is a subagent line.
  @Test func collaborationGroupsDecodeWithTheMacsValues() throws {
    let list = try decoded(try Samples.load().events["sessions"]?["data"], RemoteSessionList.self, "event sessions")
    let first = try #require(list.sessions.first)
    let group = try #require(first.group)
    #expect(group.total == 5)
    #expect(group.counts.map(\.status) == [.needsYou, .running, .doneUnread] && group.counts.map(\.count) == [1, 3, 1])
    #expect(group.members.map(\.kind) == [.session, .subagent, .teammate, .workflow])
    #expect(group.members[1].meta == "Opus 5.5" && group.members[0].meta == nil)
    #expect(list.sessions.last?.group == nil)
    // A group this phone cannot read is dropped for that session; the list still decodes.
    let bad = Data(#"{"projects":[],"sessions":[{"id":"a","projectId":"p","title":"t","agent":"claude","status":"idle","activity":1,"group":{"total":"many","members":7}},{"id":"b","projectId":"p","title":"u","agent":"claude","status":"idle","activity":2}]}"#.utf8)
    let lenient = try JSONDecoder().decode(RemoteSessionList.self, from: bad)
    #expect(lenient.sessions.map(\.id) == ["a", "b"] && lenient.sessions[0].group == nil)
    let odd = Data(#"{"id":"x","kind":"robot","title":"t","status":"running"}"#.utf8)
    #expect(try JSONDecoder().decode(RemoteMember.self, from: odd).kind == .subagent)
  }

  /// As the screens that ask decode each answer's `data`.
  @Test func answersDecodeAsTheAppReadsThem() throws {
    let samples = try Samples.load().results
    #expect(!samples.isEmpty)
    for (name, data) in samples.sorted(by: { $0.key < $1.key }) {
      let label = "answer to \(name)"
      switch name {
      case "snapshot": try expectRoundTrip(AppModel.Snapshot.self, data, ignoring: sessionsUnread + promptUnread.map { "prompts[].\($0)" }, label)
      case "watch", "feed": try expectRoundTrip(AppModel.Page.self, data, ignoring: items("items"), label)
      case "new-session-info": try expectRoundTrip(NewSessionView.Info.self, data, ignoring: newSessionInfoUnread, label)
      case "agent-models": try expectRoundTrip(NewSessionView.AgentModels.self, data, label)
      case "new-session": try expectRoundTrip(NewSessionView.Created.self, data, label)
      case "changes": try expectRoundTrip(GitChanges.self, data, ignoring: gitChangesUnread, label)
      case "diff": try expectRoundTrip(FileDiffView.Text_.self, data, label)
      case "file": try expectRoundTrip(RemoteFilePreview.self, data, label)
      case "exits": try expectRoundTrip(RemoteExits.self, data, label)
      case "github-board": try expectRoundTrip(GitHubBoard.self, data, ignoring: githubBoardUnread, label)
      case "github-detail": try expectRoundTrip(BoardDetailResult.self, data, label)
      case "github-start": try expectRoundTrip(GitHubStart.self, data, label)
      case "archived": try expectRoundTrip(ArchivedList.self, data, label)
      case "restore": try expectRoundTrip(Restored.self, data, label)
      case "commands": try expectRoundTrip(CommandList.self, data, label)
      case "schedules": try expectRoundTrip(ScheduleList.self, data, label)
      case "schedule-save": try expectRoundTrip(ScheduleSaved.self, data, label)
      case "mac-settings": try expectRoundTrip(MacSwitches.self, data, label)
      case "instructions": try expectRoundTrip(InstructionFileList.self, data, label)
      case "agents": try expectRoundTrip(AgentInfoList.self, data, label)
      case "issue-rules": try expectRoundTrip(RemoteIssueRules.self, data, label)
      case "files": try expectRoundTrip(DirListing.self, data, label)
      case "review": try expectRoundTrip(NewSessionView.Created.self, data, label)
      case "issue-project": try expectRoundTrip(IssueProjectSaved.self, data, label)
      case "instruction-read": try expectRoundTrip(InstructionFileText.self, data, label)
      default: Issue.record("\(label): no screen decodes it")
      }
    }
  }
}
