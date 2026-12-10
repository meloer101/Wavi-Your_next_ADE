// What the window sends to the ship steps (PRD F16, src/shared/ship.ts) and its validation, the port of
// src/shared/ship-requests.ts: main trusts none of it. Tests/WaviKitTests/Vectors/ship-requests.json holds the TS
// outputs.

/// 合并 (exit A, local only): fast-forward the base to its upstream, merge the branch into it; push the base only when
/// `push` asks (自动修复 of the base).
public struct ShipMainRequest: Hashable, Sendable {
  public var root: String
  public var worktree: String
  /// The squash commit's message, subject first. '': the squash message is `title` and the branch's commit subjects.
  public var message: String
  public var method: MergeMethod
  /// Push the base after the merge (自动修复's fix of the base). false: the merge stays local (合并).
  public var push: Bool
  /// The session's title: the squash commit's subject when `message` is ''. nil when empty.
  public var title: String?
  /// PRD F26: the issue this merge finishes.
  public var closes: Int?
  /// The branch tip the caller checked: the merge refuses (`stale`) when the branch moved since. nil: wherever it is.
  public var head: String?

  public init(
    root: String, worktree: String, message: String, method: MergeMethod, push: Bool = false, title: String? = nil,
    closes: Int? = nil, head: String? = nil
  ) {
    self.root = root
    self.worktree = worktree
    self.message = message
    self.method = method
    self.push = push
    self.title = title
    self.closes = closes
    self.head = head
  }

  public var target: PrTarget { PrTarget(root: root, worktree: worktree) }
}

/// 继续 / 中止 the merge, rebase or cherry-pick stopped in the worktree.
public struct ShipOperationRequest: Hashable, Sendable {
  public enum Action: String, Hashable, Sendable {
    case `continue`, abort
  }

  public var root: String
  public var worktree: String
  public var action: Action
  /// 中止 after the user said yes to losing the files of a `confirm` answer.
  public var force: Bool
  /// With `force`: the files the user was shown; main asks again when the abort would now lose another. nil: an older
  /// window, nothing is compared.
  public var confirmed: [String]?

  public init(root: String, worktree: String, action: Action, force: Bool = false, confirmed: [String]? = nil) {
    self.root = root
    self.worktree = worktree
    self.action = action
    self.force = force
    self.confirmed = confirmed
  }

  public var target: PrTarget { PrTarget(root: root, worktree: worktree) }
}

/// 撤销 of a commit the git button just made: the worktree and the commit's full id.
public struct ShipUncommitRequest: Hashable, Sendable {
  public var root: String
  public var worktree: String
  public var commit: String

  public init(root: String, worktree: String, commit: String) {
    self.root = root
    self.worktree = worktree
    self.commit = commit
  }

  public var target: PrTarget { PrTarget(root: root, worktree: worktree) }
}

public enum ShipRequests {
  /// The squash commit's subject (the session's title), as the merge sheet's request caps it.
  static let maxTitle = 200

  /// 撤销 of a commit: a worktree and the commit's full id, never a prefix.
  public static func parseUncommitRequest(_ raw: JSONValue?) -> ShipUncommitRequest? {
    guard let target = PullRequests.parsePrTarget(raw), let r = raw?.object, let commit = r["commit"]?.string,
      PullRequests.isFullSha(commit)
    else { return nil }
    return ShipUncommitRequest(root: target.root, worktree: target.worktree, commit: commit)
  }

  public static func parseShipMainRequest(_ raw: JSONValue?) -> ShipMainRequest? {
    guard let target = PullRequests.parsePrTarget(raw), let r = raw?.object else { return nil }
    guard let text = r["message"]?.string, text.utf16.count <= GitMerge.maxMergeMessage else { return nil }
    guard let method = r["method"]?.string.flatMap(MergeMethod.init(rawValue:)) else { return nil }
    // A key that is there must have its type (JSON null included: the TS compares with undefined).
    if let push = r["push"], push.bool == nil { return nil }
    if let title = r["title"], title.string == nil { return nil }
    if let head = r["head"], !(head.string.map(PullRequests.isFullSha) ?? false) { return nil }
    if let closes = r["closes"] {
      guard let n = closes.number, JSCheck.isInteger(n), n >= 1, n <= 1e9 else { return nil }
    }
    let title = r["title"]?.string.map { GitMerge.oneLine($0).jsSlice(0, maxTitle) } ?? ""
    return ShipMainRequest(
      root: target.root, worktree: target.worktree, message: GitMerge.multiLine(text), method: method,
      push: r["push"]?.bool == true, title: title.isEmpty ? nil : title, closes: r["closes"]?.number.map { Int($0) },
      head: r["head"]?.string)
  }

  /// 继续 / 中止: a worktree and one of the two actions.
  public static func parseShipOperationRequest(_ raw: JSONValue?) -> ShipOperationRequest? {
    guard let target = PullRequests.parsePrTarget(raw), let r = raw?.object,
      let action = r["action"]?.string.flatMap(ShipOperationRequest.Action.init(rawValue:))
    else { return nil }
    if r["force"]?.bool != true {
      return ShipOperationRequest(root: target.root, worktree: target.worktree, action: action)
    }
    guard let raw = r["confirmed"] else {
      return ShipOperationRequest(root: target.root, worktree: target.worktree, action: action, force: true)
    }
    guard let items = raw.array, items.count <= PullRequests.maxShipFiles, items.allSatisfy(PullRequests.isRelativePath)
    else { return nil }
    return ShipOperationRequest(
      root: target.root, worktree: target.worktree, action: action, force: true,
      confirmed: items.compactMap(\.string))
  }
}
