// Replays Vectors/issue-watch.json (src/shared/issue-watch.vectors.test.ts): 自动领取's claim rules, queue and day cap,
// state machine, words, branch names, validation and file bytes (PRD F26), plus the captured script's shell helpers.
import Foundation
import Testing

@testable import WaviKit

private struct IssueWatchVectors: Decodable, Sendable {
  struct Claim: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let issue: String
    let settings: String
    let handled: Bool
    let linked: Bool
    let viewer: String?
    let authorCanWrite: Bool?
    let labelAt: Double?
    let claim: Bool
    var testDescription: String { name }
  }
  struct NeedsLabelActor: Decodable, Sendable {
    let issue: String
    let settings: String
    let authorCanWrite: Bool?
    let out: Bool
  }
  struct Running: Decodable, Sendable {
    let records: String
    let projectId: String
    let out: [String]
  }
  struct LocalDay: Decodable, Sendable {
    let zone: String
    let t: Double
    let out: String
  }
  struct Settings: Decodable, Sendable {
    let intervalMinutes: Int
    let concurrent: Int
    let daily: Int
    var value: IssueWatchSettings {
      IssueWatchSettings(intervalMinutes: intervalMinutes, concurrent: concurrent, daily: daily)
    }
  }
  struct Claims: Decodable, Sendable {
    struct Result: Decodable, Sendable {
      let now: Double
      let settings: Settings
      let today: Int
      let budget: Int
      let capReached: Bool
    }
    let zone: String
    let records: String
    let projectId: String
    let results: [Result]
  }
  struct Trim: Decodable, Sendable {
    let records: String
    let max: Int
    let out: [String]
  }
  struct Sort: Decodable, Sendable {
    let issues: String
    let out: [Int]
  }
  struct Saved: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let current: String?
    let projectId: String
    let draft: String
    let now: Double
    let out: String
    var testDescription: String { name }
  }
  struct Capped: Decodable, Sendable {
    let mode: String
    let authorCanWrite: Bool?
    let chosen: String?
    let out: String?
  }
  struct CanReport: Decodable, Sendable {
    let agent: String
    let ui: String
    let out: Bool
  }
  struct CanTransition: Decodable, Sendable {
    let from: String
    let to: String
    let out: Bool
  }
  struct Transition: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let record: String
    let to: String
    let patch: String
    let out: String?
    var testDescription: String { name }
  }
  struct After: Decodable, Sendable {
    let record: String
    let acceptance: String
    let to: String
  }
  struct Words: Decodable, Sendable {
    let zh: String
    let en: String
  }
  struct Title: Decodable, Sendable {
    let number: Int
    let title: String
    let out: String
  }
  struct Notice: Decodable, Sendable {
    let record: String
    let zh: String
    let en: String
  }
  struct Tail: Decodable, Sendable {
    let output: String
    let max: Int
    let out: String
  }
  struct Prompt: Decodable, Sendable {
    let number: Int
    let title: String
    let command: String
    let output: String
    let zh: String
    let en: String
  }
  struct Branch: Decodable, Sendable {
    let prefix: String
    let number: Int
    let title: String
    let taken: [String]
    let now: Double
    let out: String
  }
  struct Key: Decodable, Sendable {
    let repo: String
    let number: Int
    let out: String
  }
  struct Keys: Decodable, Sendable {
    let input: String
    let repo: Bool
    let key: Bool
  }
  struct Parse: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let fn: String?
    let input: String?
    let out: String?
    var testDescription: String { name }
  }
  struct Append: Decodable, Sendable {
    let current: String
    let chunk: String
    let out: String
  }
  struct Shell: Decodable, Sendable {
    let script: String
    let out: [String]
  }

  let claimDecision: [Claim]
  let needsLabelActor: [NeedsLabelActor]
  let runningIssues: [Running]
  let localDay: [LocalDay]
  let claims: [Claims]
  let trimRecords: [Trim]
  let byCreatedAt: [Sort]
  let savedProject: [Saved]
  let cappedPermission: [Capped]
  let agentCanReportTurn: [CanReport]
  let canTransition: [CanTransition]
  let transition: [Transition]
  let afterAcceptance: [After]
  let issueQueuedLabel: Words
  let issueTitle: [Title]
  let issueNotice: [Notice]
  let tailOutput: [Tail]
  let fixPrompt: [Prompt]
  let issueBranch: [Branch]
  let issueKey: [Key]
  let keys: [Keys]
  let parseDiscoveredIssues: [Parse]
  let parse: [Parse]
  let parseFile: [Parse]
  let appendScriptOutput: [Append]
  let runShellArgs: [Shell]
}

private let vectors = Vectors.load("issue-watch", as: IssueWatchVectors.self)

/// A packed vector string (`⟦<count>×<unit>⟧`) as the TS test had it.
private func x(_ s: String) -> String { JSONValue.expand(s) }

private func json(_ text: String) -> OrderedJSON { OrderedJSON.parse(x(text))! }

private func zone(_ name: String) -> TimeZone { TimeZone(identifier: name)! }

/// A DiscoveredIssue as the TS test builds it (not gh's shape).
private func issue(_ text: String) -> DiscoveredIssue {
  let o = json(text)
  return DiscoveredIssue(
    number: Int(o["number"]!.number!), title: o["title"]!.string!, url: o["url"]!.string!,
    author: o["author"]!.string!, labels: o["labels"]!.array!.map { $0.string! },
    assignees: o["assignees"]!.array!.map { $0.string! }, createdAt: o["createdAt"]!.number!,
    updatedAt: o["updatedAt"]!.number!)
}

private func project(_ text: String) -> IssueWatchProjectSettings { IssueWatch.parseProject(json(text))! }

private func record(_ text: String) -> IssueRecord { IssueWatch.parseIssueRecord(json(text))! }

private func records(_ text: String) -> [IssueRecord] { json(text).array!.map { IssueWatch.parseIssueRecord($0)! } }

@Test(arguments: vectors.claimDecision)
private func issueWatchClaimDecision(_ v: IssueWatchVectors.Claim) {
  let input = IssueClaimInput(
    issue: issue(v.issue), settings: project(v.settings), handled: v.handled, linked: v.linked, viewer: v.viewer,
    authorCanWrite: v.authorCanWrite, labelAt: v.labelAt)
  #expect(IssueWatch.claimDecision(input) == v.claim)
}

@Test private func issueWatchNeedsLabelActor() {
  for v in vectors.needsLabelActor {
    #expect(
      IssueWatch.needsLabelActor(issue(v.issue), project(v.settings), authorCanWrite: v.authorCanWrite) == v.out,
      "\(v.issue) \(v.settings) \(String(describing: v.authorCanWrite))")
  }
}

@Test private func issueWatchRunningIssues() {
  for v in vectors.runningIssues {
    #expect(IssueWatch.runningIssues(records(v.records), projectId: v.projectId).map(\.key) == v.out)
  }
}

@Test private func issueWatchLocalDay() {
  for v in vectors.localDay {
    #expect(IssueWatch.localDay(v.t, timeZone: zone(v.zone)) == v.out, "\(v.zone) \(v.t)")
  }
}

@Test private func issueWatchClaimsAndTheDaysCap() {
  for v in vectors.claims {
    let list = records(v.records)
    let tz = zone(v.zone)
    for r in v.results {
      let label = "\(v.zone) \(v.projectId) \(r.now)"
      #expect(IssueWatch.claimsToday(list, projectId: v.projectId, now: r.now, timeZone: tz) == r.today, "\(label)")
      #expect(
        IssueWatch.claimBudget(list, settings: r.settings.value, projectId: v.projectId, now: r.now, timeZone: tz)
          == r.budget, "\(label)")
      #expect(
        IssueWatch.dailyCapReached(list, settings: r.settings.value, projectId: v.projectId, now: r.now, timeZone: tz)
          == r.capReached, "\(label)")
    }
  }
}

@Test private func issueWatchTrimRecords() {
  for v in vectors.trimRecords {
    #expect(IssueWatch.trimRecords(records(v.records), max: v.max).map(\.key) == v.out)
  }
}

@Test private func issueWatchTrimRecordsDefaultsToMaxIssues() {
  let many = (1...(IssueWatch.maxIssues + 3)).map { n in
    IssueRecord(
      key: "h/o/r#\(n)", projectId: "p", repo: "h/o/r", number: n, title: "t", url: "https://x", author: "a",
      createdAt: 0, claimedAt: 0, state: n % 7 == 0 ? .queued : .merged, rounds: 0)
  }
  let kept = IssueWatch.trimRecords(many)
  #expect(kept.count == IssueWatch.maxIssues)
  #expect(kept.filter { $0.state == .queued }.count == many.filter { $0.state == .queued }.count)
}

@Test private func issueWatchByCreatedAt() {
  for v in vectors.byCreatedAt {
    let issues = json(v.issues).array!.map { issue($0.stringify()) }
    #expect(IssueWatch.byCreatedAt(issues).map(\.number) == v.out)
  }
}

@Test(arguments: vectors.savedProject)
private func issueWatchSavedProject(_ v: IssueWatchVectors.Saved) {
  let current = v.current.map(project)
  let draft = IssueWatch.parseProjectDraft(json(v.draft))!
  #expect(IssueWatch.savedProject(current, projectId: v.projectId, draft: draft, now: v.now).json.stringify() == v.out)
}

@Test private func issueWatchCappedPermission() {
  for v in vectors.cappedPermission {
    let out = IssueWatch.cappedPermission(
      IssueWatchMode(rawValue: v.mode)!, authorCanWrite: v.authorCanWrite,
      chosen: v.chosen.map { GuiPermission(rawValue: $0)! })
    #expect(out?.rawValue == v.out, "\(v.mode) \(String(describing: v.authorCanWrite)) \(String(describing: v.chosen))")
  }
}

@Test private func issueWatchAgentCanReportTurn() {
  #expect(Set(vectors.agentCanReportTurn.map(\.agent)) == Set(CliAgent.allCases.map(\.rawValue)))
  for v in vectors.agentCanReportTurn {
    #expect(
      IssueWatch.agentCanReportTurn(CliAgent(rawValue: v.agent)!, ui: SessionUi(rawValue: v.ui)!) == v.out,
      "\(v.agent) \(v.ui)")
  }
}

@Test private func issueWatchCanTransition() {
  #expect(vectors.canTransition.count == IssueState.allCases.count * IssueState.allCases.count)
  for v in vectors.canTransition {
    #expect(IssueWatch.canTransition(IssueState(rawValue: v.from)!, IssueState(rawValue: v.to)!) == v.out)
  }
}

@Test(arguments: vectors.transition)
private func issueWatchTransition(_ v: IssueWatchVectors.Transition) {
  let patch = json(v.patch)
  let next = IssueWatch.transition(
    record(v.record), to: IssueState(rawValue: v.to)!, rounds: patch["rounds"]?.number.map { Int($0) }
  ) { r in
    if let sessionId = patch["sessionId"]?.string { r.sessionId = sessionId }
    if let worktree = patch["worktree"]?.string { r.worktree = worktree }
    if let acceptance = patch["acceptance"] { r.acceptance = IssueWatch.parseAcceptance(acceptance)! }
  }
  #expect(next?.json.stringify() == v.out)
}

@Test private func issueWatchAfterAcceptance() {
  for v in vectors.afterAcceptance {
    let acceptance = IssueWatch.parseAcceptance(json(v.acceptance))!
    #expect(IssueWatch.afterAcceptance(record(v.record), acceptance).rawValue == v.to)
  }
}

@Test private func issueWatchWords() {
  #expect(IssueWatch.issueQueuedLabel(.zh) == vectors.issueQueuedLabel.zh)
  #expect(IssueWatch.issueQueuedLabel(.en) == vectors.issueQueuedLabel.en)
  for v in vectors.issueTitle {
    #expect(IssueWatch.issueTitle(number: v.number, title: v.title) == v.out)
  }
  for v in vectors.issueNotice {
    #expect(IssueWatch.issueNotice(record(v.record), .zh) == v.zh)
    #expect(IssueWatch.issueNotice(record(v.record), .en) == v.en)
  }
}

@Test private func issueWatchTailOutput() {
  for v in vectors.tailOutput {
    #expect(IssueWatch.tailOutput(x(v.output), max: v.max) == x(v.out), "\(v.max) \(v.output.prefix(40))")
  }
}

@Test private func issueWatchFixPrompt() {
  for v in vectors.fixPrompt {
    for (lang, expected) in [(Lang.zh, v.zh), (.en, v.en)] {
      #expect(
        IssueWatch.fixPrompt(number: v.number, title: v.title, command: v.command, output: x(v.output), lang: lang)
          == x(expected))
    }
  }
}

@Test private func issueWatchIssueBranch() {
  for v in vectors.issueBranch {
    #expect(
      IssueWatch.issueBranch(prefix: v.prefix, number: v.number, title: v.title, taken: Set(v.taken), now: v.now)
        == v.out, "\(v.title)")
  }
}

@Test private func issueWatchKeys() {
  for v in vectors.issueKey { #expect(IssueWatch.issueKey(v.repo, v.number) == v.out) }
  for v in vectors.keys {
    let value = json(v.input)
    #expect(IssueWatch.isIssueRepo(value) == v.repo, "\(v.input)")
    #expect(IssueWatch.isIssueKey(value) == v.key, "\(v.input)")
  }
}

@Test(arguments: vectors.parseDiscoveredIssues)
private func issueWatchParseDiscoveredIssues(_ v: IssueWatchVectors.Parse) {
  let out = OrderedJSON.array(IssueWatch.parseDiscoveredIssues(json(v.input!)).map(\.json))
  #expect(out.stringify() == v.out.map(x))
}

@Test private func issueWatchParseDiscoveredIssuesKeepsTheFirst500() {
  let item = #"{"number":1,"title":"t","author":{"login":"a"},"createdAt":"2026-11-10T12:00:00Z"}"#
  let list = OrderedJSON.parse("[" + Array(repeating: item, count: 503).joined(separator: ",") + "]")
  #expect(IssueWatch.parseDiscoveredIssues(list).count == 500)
}

@Test(arguments: vectors.parse)
private func issueWatchParse(_ v: IssueWatchVectors.Parse) {
  let input = json(v.input!)
  #expect(
    ["settings", "project", "draft", "acceptance", "approval", "record", "report", "acceptRequest"].contains(v.fn))
  let out: OrderedJSON? =
    switch v.fn {
    case "settings": IssueWatch.parseSettings(input).json
    case "project": IssueWatch.parseProject(input)?.json
    case "draft": IssueWatch.parseProjectDraft(input)?.json
    case "acceptance": IssueWatch.parseAcceptance(input)?.json
    case "approval": IssueWatch.parseApproval(input)?.json
    case "record": IssueWatch.parseIssueRecord(input)?.json
    case "report": IssueWatch.parseReport(input)?.json
    case "acceptRequest": IssueWatch.parseAcceptRequest(input)?.json
    default: nil
    }
  #expect(out?.stringify() == v.out.map(x))
}

@Test(arguments: vectors.parseFile)
private func issueWatchParseFile(_ v: IssueWatchVectors.Parse) {
  #expect(IssueWatch.parseFile(v.input.map(json)).fileText == v.out.map(x))
}

@Test private func issueWatchParseFileKeepsMaxIssues() {
  let items = (1...(IssueWatch.maxIssues + 5)).map { n in
    #"{"key":"h/o/r#\#(n)","projectId":"p","repo":"h/o/r","number":\#(n),"title":"t","url":"https://x","#
      + #""author":"a","createdAt":0,"claimedAt":0,"state":"queued","rounds":0}"#
  }
  let file = OrderedJSON.parse(#"{"issues":["# + items.joined(separator: ",") + "]}")
  let data = IssueWatch.parseFile(file)
  #expect(data.issues.count == IssueWatch.maxIssues)
  #expect(data.issues.first?.number == 1)
}

@Test private func issueWatchScriptShell() {
  for v in vectors.appendScriptOutput {
    #expect(IssueWatchScriptText.appendScriptOutput(x(v.current), x(v.chunk)) == x(v.out))
  }
  for v in vectors.runShellArgs {
    #expect(IssueWatchScriptText.runShellArgs(v.script) == v.out)
  }
}

@Test private func issueWatchMainMessagesInBothLanguages() {
  #expect(IssueWatchMessage.signedOut(.zh) == "gh 还没有登录：在终端运行 gh auth login")
  #expect(IssueWatchMessage.signedOut(.en) == "gh is not signed in: run gh auth login in a terminal")
  #expect(IssueWatchMessage.ghExit(3, .en) == "gh exit code 3")
  #expect(IssueWatchMessage.acceptCrashed("boom", .en) == "The acceptance command could not run: boom")
  #expect(IssueWatchMessage.acceptCrashed("boom", .zh) == "验收命令没能运行：boom")
  #expect(IssueWatchMessage.eyesFailed("x", .en) == "Couldn't add 👀: x")
  #expect(IssueWatchMessage.worktreeGone(.en) == "The worktree is gone")
}
