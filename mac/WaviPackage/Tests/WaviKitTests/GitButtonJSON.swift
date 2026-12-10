// The TS shapes of the PR, ship, git-failure and git-button types, for replaying pull-requests.json,
// git-failures.json and git-button.json: each Swift value is written as the JSON the TS `JSON.stringify` gives, and
// the inputs (a preflight, a PR poll, the button's facts, a state) are read back from it. Where the TS has both null
// and absent for one Swift nil, the vectors write null.
import Testing

@testable import WaviKit

private func int(_ n: Int) -> JSONValue { .number(Double(n)) }
private func int(_ n: Int?) -> JSONValue { n.map(int) ?? .null }
private func str(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
private func strs(_ list: [String]) -> JSONValue { .array(list.map(JSONValue.string)) }

extension JSONValue {
  /// null and absent alike: nil.
  var orNil: JSONValue? { self == .null ? nil : self }
}

// MARK: - pull requests

extension ChecksSummary {
  var json: JSONValue {
    .object([
      "state": .string(state.rawValue), "total": int(total), "passed": int(passed), "pending": int(pending),
      "failing": .array(failing.map { .object(["name": .string($0.name)]) }),
    ])
  }

  init(json: JSONValue) {
    self.init(
      state: ChecksState(rawValue: json["state"]!.string!)!, total: json["total"]!.int!,
      passed: json["passed"]!.int!, pending: json["pending"]!.int!,
      failing: json["failing"]!.array!.map { FailingCheck(name: $0["name"]!.string!) })
  }
}

extension CheckEntry {
  var json: JSONValue {
    .object([
      "name": .string(name), "verdict": .string(verdict.rawValue),
      "startedAt": startedAt.map(JSONValue.number) ?? .null, "completedAt": completedAt.map(JSONValue.number) ?? .null,
    ])
  }
}

extension PrDetails {
  var json: JSONValue {
    .object([
      "headOid": .string(headOid), "reviewDecision": str(reviewDecision?.rawValue),
      "mergeState": .string(mergeState.rawValue), "inMergeQueue": .bool(inMergeQueue),
      "autoMerge": str(autoMerge?.rawValue),
      "required": .object([
        "total": int(required.total), "failing": strs(required.failing), "pending": int(required.pending),
      ]),
      "threads": int(threads),
      "repo": .object([
        "autoMergeAllowed": .bool(repo.autoMergeAllowed), "deleteBranchOnMerge": .bool(repo.deleteBranchOnMerge),
        "methods": strs(repo.methods.map(\.rawValue)), "defaultMethod": .string(repo.defaultMethod.rawValue),
      ]),
      "viewer": .string(viewer),
    ])
  }

  /// The fields the vectors set; the TS tests' partial details (`{ headOid } as never`) read the rest as unset.
  init(json: JSONValue) {
    let required = json["required"]
    let repo = json["repo"]
    self.init(
      headOid: json["headOid"]?.string ?? "",
      reviewDecision: json["reviewDecision"]?.string.flatMap(ReviewDecision.init(rawValue:)),
      mergeState: json["mergeState"]?.string.flatMap(MergeStateStatus.init(rawValue:)) ?? .unknown,
      inMergeQueue: json["inMergeQueue"]?.bool ?? false,
      autoMerge: json["autoMerge"]?.string.flatMap(MergeMethod.init(rawValue:)),
      required: .init(
        total: required?["total"]?.int ?? 0, failing: required?["failing"]?.strings ?? [],
        pending: required?["pending"]?.int ?? 0),
      threads: json["threads"]?.int ?? 0,
      repo: .init(
        methods: (repo?["methods"]?.strings ?? []).compactMap(MergeMethod.init(rawValue:)),
        defaultMethod: repo?["defaultMethod"]?.string.flatMap(MergeMethod.init(rawValue:)) ?? .merge,
        autoMergeAllowed: repo?["autoMergeAllowed"]?.bool ?? false,
        deleteBranchOnMerge: repo?["deleteBranchOnMerge"]?.bool ?? false),
      viewer: json["viewer"]?.string ?? "")
  }
}

extension PullRequestInfo {
  var json: JSONValue {
    .fields([
      ("number", int(number)), ("state", .string(state.rawValue)), ("url", .string(url)), ("checks", checks.json),
      ("headOid", headOid.map(JSONValue.string)), ("details", details?.json),
    ])
  }

  init(json: JSONValue) {
    self.init(
      number: json["number"]!.int!, state: PrState(rawValue: json["state"]!.string!)!, url: json["url"]!.string!,
      checks: ChecksSummary(json: json["checks"]!), headOid: json["headOid"]?.string,
      details: json["details"]?.orNil.map(PrDetails.init(json:)))
  }
}

extension PrStatus {
  init(json: JSONValue) {
    self.init(
      worktree: json["worktree"]!.string!, branch: json["branch"]?.string,
      pr: json["pr"]?.orNil.map(PullRequestInfo.init(json:)),
      local: json["local"]?.orNil.map { Local(head: $0["head"]!.string!, remoteAhead: $0["remoteAhead"]!.bool!) },
      error: json["error"]?.orNil.map { PollError(message: $0["message"]!.string!, since: $0["since"]!.number!) })
  }
}

extension GitHubRepo {
  var json: JSONValue { .object(["host": .string(host), "owner": .string(owner), "name": .string(name)]) }

  init(json: JSONValue) {
    self.init(host: json["host"]!.string!, owner: json["owner"]!.string!, name: json["name"]!.string!)
  }
}

extension PrTarget {
  var json: JSONValue { .object(["root": .string(root), "worktree": .string(worktree)]) }
}

extension PrCreateRequest {
  var json: JSONValue {
    .object([
      "root": .string(root), "worktree": .string(worktree), "title": .string(title), "body": str(body),
      "draft": .bool(draft), "pushApproved": .bool(pushApproved),
    ])
  }
}

extension PrCloseRequest {
  var json: JSONValue {
    .object([
      "root": .string(root), "worktree": .string(worktree), "number": int(number), "branch": .string(branch),
      "head": .string(head), "deleteRemoteBranch": .bool(deleteRemoteBranch),
    ])
  }
}

extension PrMergeRequest {
  var json: JSONValue {
    .object([
      "root": .string(root), "worktree": .string(worktree), "method": .string(method.rawValue),
      "when": .string(when.rawValue), "deleteRemoteBranch": .bool(deleteRemoteBranch),
    ])
  }
}

extension PrCommitRequest {
  var json: JSONValue {
    .object(["root": .string(root), "worktree": .string(worktree), "message": .string(message), "paths": strs(paths)])
  }
}

extension ShipFile {
  var json: JSONValue {
    .object([
      "path": .string(path), "status": .string(status.rawValue), "oldPath": str(oldPath), "untracked": .bool(untracked),
    ])
  }
}

// MARK: - ship

extension ShipOperation {
  init(json: JSONValue) {
    self.init(kind: GitOperation(rawValue: json["kind"]!.string!)!, unresolved: json["unresolved"]!.strings!)
  }
}

extension ShipPreflight {
  init(json: JSONValue) {
    let operation = json["operation"]?.orNil.map(ShipOperation.init(json:))
    guard json["ok"]!.bool! else {
      self = .failed(message: json["message"]!.string!, operation: operation)
      return
    }
    self = .ready(
      ShipReady(
        branch: json["branch"]!.string!, base: json["base"]!.string!, remote: json["remote"]?.string,
        baseProtected: json["baseProtected"]?.bool, suggested: ShipExitKind(rawValue: json["suggested"]!.string!)!,
        uncommitted: json["uncommitted"]!.int!, ahead: json["ahead"]!.int!, merged: json["merged"]!.bool!,
        baseBehindUpstream: json["baseBehindUpstream"]!.int!, baseUnpushed: json["baseUnpushed"]?.int,
        openPr: json["openPr"]?.int, head: json["head"]!.string!, gh: GhState(rawValue: json["gh"]!.string!)!,
        remoteOnGitHub: json["remoteOnGitHub"]?.bool, operation: operation, behindBase: json["behindBase"]!.int!,
        baseConflicts: json["baseConflicts"]?.orNil?.strings, pushed: json["pushed"]!.bool!,
        upstream: json["upstream"]?.orNil.map { ShipUpstream(ahead: $0["ahead"]!.int!, behind: $0["behind"]!.int!) },
        baseRemote: json["baseRemote"]?.string, pullFrom: json["pullFrom"]?.string))
  }
}

// MARK: - git failures

extension GitFailure {
  /// The language-independent part; the message is compared on its own.
  var json: JSONValue { .object(["kind": .string(kind.rawValue), "next": str(next?.rawValue), "tail": .string(tail)]) }
}

// MARK: - git button

extension GitFacts {
  init(json: JSONValue) {
    let local = json["local"]!
    self.init(
      preflight: json["preflight"]?.orNil.map(ShipPreflight.init(json:)),
      remembered: json["remembered"]?.string.flatMap(ShipExitKind.init(rawValue:)),
      local: GitLocal(
        branch: local["branch"]?.string, base: local["base"]?.string, ahead: local["ahead"]!.int!,
        uncommitted: local["uncommitted"]!.int!, trackedUncommitted: local["trackedUncommitted"]!.int!,
        head: local["head"]?.string, baseRef: local["baseRef"]?.string),
      pr: json["pr"]?.orNil.map {
        GitPr(
          number: $0["number"]!.int!, draft: $0["draft"]!.bool!, unpushed: $0["unpushed"]!.bool!,
          remoteAhead: $0["remoteAhead"]!.bool!, details: $0["details"]!.bool!, conflicting: $0["conflicting"]!.bool!,
          autoMerge: $0["autoMerge"]!.bool!, error: $0["error"]?.string)
      },
      prMerged: json["prMerged"]!.bool!, prClosed: json["prClosed"]?.int, isMain: json["isMain"]!.bool!,
      projectRoot: json["projectRoot"]?.string, gh: json["gh"]?.string.flatMap(GhState.init(rawValue:)),
      agent: json["agent"]?.string,
      sessions: json["sessions"]!.array!.map { SessionStatus(rawValue: $0["status"]!.string!)! },
      radarConflicts: json["radarConflicts"]?.orNil?.strings, ticked: json["ticked"]?.int)
  }
}

extension GitChangeList {
  init(json: JSONValue) {
    self.init(
      branch: json["branch"]?.string, base: json["base"]?.string, ahead: json["ahead"]!.int!,
      uncommitted: json["uncommitted"]!.array!.map {
        GitFileChange(
          path: $0["path"]!.string!, status: GitChangeStatus(rawValue: $0["status"]!.string!)!,
          added: $0["added"]?.int, removed: $0["removed"]?.int, untracked: $0["untracked"]?.bool)
      },
      untrackedOmitted: json["untrackedOmitted"]!.int!, head: json["head"]?.string, baseRef: json["baseRef"]?.string)
  }
}

extension GitStep {
  var json: JSONValue {
    .object([
      "id": .string(id.rawValue), "label": .string(label),
      "count": count.map { .object(["way": .string($0.way.rawValue), "n": int($0.n)]) } ?? .null,
      "blocker": str(blocker),
    ])
  }

  init(json: JSONValue) {
    self.init(
      id: GitStepId(rawValue: json["id"]!.string!)!, label: json["label"]!.string!,
      count: json["count"]?.orNil.map {
        GitCount(way: GitCount.Way(rawValue: $0["way"]!.string!)!, n: $0["n"]!.int!)
      }, blocker: json["blocker"]?.string)
  }
}

extension GitPrimary {
  var json: JSONValue {
    var object = step.json.object!
    object["hint"] = .string(hint)
    object["alert"] = .bool(alert)
    return .object(object)
  }

  init(json: JSONValue) {
    self.init(GitStep(json: json), hint: json["hint"]!.string!, alert: json["alert"]!.bool!)
  }
}

extension GitButtonState {
  /// As the vectors hold it: the menu's and baseSteps' steps by their index in the file's `steps`.
  func packed(_ steps: [JSONValue]) -> JSONValue {
    func index(_ step: GitStep) -> JSONValue { int(steps.firstIndex(of: step.json) ?? -1) }
    return .object([
      "primary": primary.json, "idle": .bool(idle), "menu": .array(menu.map { .array($0.map(index)) }),
      "baseSteps": .array(baseSteps.map(index)), "checking": .bool(checking), "base": .string(base),
      "openPr": int(openPr), "done": .bool(done),
    ])
  }

  init(packed json: JSONValue, steps: [JSONValue]) {
    func step(_ i: JSONValue) -> GitStep { GitStep(json: steps[i.int!]) }
    self.init(
      primary: GitPrimary(json: json["primary"]!), idle: json["idle"]!.bool!,
      menu: json["menu"]!.array!.map { $0.array!.map(step) }, baseSteps: json["baseSteps"]!.array!.map(step),
      checking: json["checking"]!.bool!, base: json["base"]!.string!, openPr: json["openPr"]?.int,
      done: json["done"]!.bool!)
  }
}

extension ConflictFile {
  init(json: JSONValue) {
    if let path = json.string {
      self = .path(path)
    } else {
      self = .conflict(MergeConflict(path: json["path"]!.string!, type: json["type"]!.string!))
    }
  }
}

extension AgentHandoff {
  init(json: JSONValue) {
    let kind = json["kind"]!.string!
    if kind == "operation" {
      self = .operation(GitOperation(rawValue: json["operation"]!.string!)!, files: json["files"]!.strings!)
      return
    }
    let base = json["base"]!.string!
    let baseRef = json["baseRef"]?.string
    let branch = json["branch"]!.string!
    let behind = json["behind"]?.int
    let conflicts = json["conflicts"]!.array!.map(ConflictFile.init(json:))
    self =
      kind == "sync-rebase"
      ? .syncRebase(base: base, baseRef: baseRef, branch: branch, behind: behind, conflicts: conflicts)
      : .syncMerge(base: base, baseRef: baseRef, branch: branch, behind: behind, conflicts: conflicts)
  }
}
