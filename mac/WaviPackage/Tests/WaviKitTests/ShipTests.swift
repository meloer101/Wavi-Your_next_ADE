// Replays Vectors/ship-requests.json (src/shared/ship-requests.vectors.test.ts) and Vectors/ship-main.json
// (src/main/ship.vectors.test.ts): the request parsers, every text of ship.ts in both languages, blockerMessage,
// pushFailure and encodeURIComponent. The steps' git and gh calls are GhScenarioTests' (WaviCore).
import Testing

@testable import WaviKit

private func int(_ n: Int) -> JSONValue { .number(Double(n)) }

extension ShipMainRequest {
  /// The TS object: optional keys only when set (`push` only when true).
  var json: JSONValue {
    var o: [String: JSONValue] = [
      "root": .string(root), "worktree": .string(worktree), "message": .string(message),
      "method": .string(method.rawValue),
    ]
    if push { o["push"] = .bool(true) }
    if let title { o["title"] = .string(title) }
    if let head { o["head"] = .string(head) }
    if let closes { o["closes"] = int(closes) }
    return .object(o)
  }
}

extension ShipOperationRequest {
  var json: JSONValue {
    var o: [String: JSONValue] = [
      "root": .string(root), "worktree": .string(worktree), "action": .string(action.rawValue),
    ]
    if force { o["force"] = .bool(true) }
    if let confirmed { o["confirmed"] = .array(confirmed.map(JSONValue.string)) }
    return .object(o)
  }
}

extension ShipUncommitRequest {
  var json: JSONValue { .object(["root": .string(root), "worktree": .string(worktree), "commit": .string(commit)]) }
}

extension MergeBlocker {
  init(json: JSONValue) {
    switch json["kind"]!.string! {
    case "detached": self = .detached
    case "no-base": self = .noBase
    case "base-missing": self = .baseMissing(base: json["base"]!.string!)
    case "busy":
      self = .busy(
        where: MergeBusyPlace(rawValue: json["where"]!.string!)!,
        operation: GitOperation(rawValue: json["operation"]!.string!)!)
    case "nothing": self = .nothing(merged: json["merged"]!.bool!)
    case "old-git": self = .oldGit
    case "base-dirty": self = .baseDirty(files: json["files"]!.strings!)
    case "main": self = .main
    case "worktree-dirty": self = .worktreeDirty
    default: self = .unverified(message: json["message"]!.string!)
    }
  }
}

extension ShipMainResult {
  /// The TS object (`ok: true` with the push's failure, as pushFailure gives it).
  var json: JSONValue {
    func failureJSON(_ f: GitFailure) -> JSONValue {
      .object([
        "kind": .string(f.kind.rawValue), "message": .string(f.message),
        "next": f.next.map { .string($0.rawValue) } ?? .null,
        "tail": .string(f.tail),
      ])
    }
    switch self {
    case .done(let commit, let pushed, let pushError, let pushRefused, let failure, let behind):
      var o: [String: JSONValue] = ["ok": .bool(true), "commit": .string(commit), "pushed": .bool(pushed)]
      if let pushError { o["pushError"] = .string(pushError) }
      if pushRefused { o["pushRefused"] = .bool(true) }
      if let failure { o["failure"] = failureJSON(failure) }
      if let behind { o["behind"] = int(behind) }
      return .object(o)
    case .refused(let reason, let message, let conflicts, let failure, let stale):
      var o: [String: JSONValue] = [
        "ok": .bool(false), "reason": .string(reason.rawValue), "message": .string(message),
      ]
      if let conflicts { o["conflicts"] = .array(conflicts.map(JSONValue.string)) }
      if let failure { o["failure"] = failureJSON(failure) }
      if stale { o["stale"] = .bool(true) }
      return .object(o)
    }
  }
}

@Suite struct ShipTests {
  static let requests = "ship-requests"
  static let main = Vectors.load("ship-main", as: JSONValue.self)
  static func cases(_ section: String) -> [VectorCase] {
    VectorCase.list(requests, section) { _, i in "\(section) \(i)" }
  }
  static func mainCases(_ section: String) -> [VectorCase] {
    VectorCase.list("ship-main", section) { _, i in "\(section) \(i)" }
  }

  @Test(arguments: cases("parseShipMainRequest")) func parseShipMainRequest(_ c: VectorCase) {
    #expect(ShipRequests.parseShipMainRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parseShipOperationRequest")) func parseShipOperationRequest(_ c: VectorCase) {
    #expect(ShipRequests.parseShipOperationRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  @Test(arguments: cases("parseUncommitRequest")) func parseUncommitRequest(_ c: VectorCase) {
    #expect(ShipRequests.parseUncommitRequest(c.value["raw"]!)?.json ?? .null == c.value["out"]!)
  }

  /// A text of `key` with `args` in `lang`, as ShipText words it.
  static func text(_ key: String, _ args: [JSONValue], _ lang: Lang) -> String? {
    let t = ShipText(lang)
    func s(_ i: Int) -> String { args[i].string! }
    func n(_ i: Int) -> Int { args[i].int! }
    switch key {
    case "invalid": return t.invalid
    case "notWorktree": return t.notWorktree
    case "detachedMerge": return t.detachedMerge
    case "isBaseMerge": return t.isBaseMerge
    case "noBase": return t.noBase(s(0))
    case "countFailed": return t.countFailed(s(0))
    case "noBaseToMerge": return t.noBaseToMerge
    case "baseNotLocal": return t.baseNotLocal(s(0))
    case "busyIn": return t.busyIn(s(0), s(1))
    case "thisWorktree": return t.thisWorktree
    case "baseTree": return t.baseTree(s(0))
    case "allMerged": return t.allMerged(s(0))
    case "nothingAhead": return t.nothingAhead(s(0))
    case "oldGit": return t.oldGit
    case "baseDirty": return t.baseDirty(s(0), args[1].strings!)
    case "mainCheckout": return t.mainCheckout
    case "worktreeDirty": return t.worktreeDirty
    case "checkFailed": return t.checkFailed(s(0))
    case "rebaseGaveUp": return t.rebaseGaveUp
    case "staleMerge": return t.staleMerge(s(0))
    case "conflicts": return t.conflicts(n(0), s(1))
    case "cantMerge": return t.cantMerge
    case "mergeFailed": return t.mergeFailed(args[0].string, s(1))
    case "gitError": return t.gitError
    case "protectedPush": return t.protectedPush(s(0), s(1), s(2))
    case "pushFailed": return t.pushFailed(s(0), s(1), s(2))
    case "merging": return t.merging
    case "staleBranch": return t.staleBranch
    case "noTarget": return t.noTarget
    case "pushError": return t.pushError(s(0))
    case "handling": return t.handling
    case "detachedSync": return t.detachedSync
    case "isBaseSync": return t.isBaseSync
    case "cantRead": return t.cantRead(s(0), s(1))
    case "detachedPull": return t.detachedPull
    case "gone": return t.gone(s(0), s(1))
    case "baseBehindDirty": return t.baseBehindDirty(s(0), s(1), n(2))
    case "rebaseConflict": return t.rebaseConflict(s(0), s(1), args[2].strings!, s(3))
    case "movedDuringRebase": return t.movedDuringRebase(s(0))
    case "headMoved": return t.headMoved
    case "alreadyPushed": return t.alreadyPushed
    case "noOperation": return t.noOperation
    case "base": return t.base
    default: return nil
    }
  }

  static func check(_ section: String, _ words: (String, [JSONValue], Lang) -> String?) {
    for text in main[section]!.array! {
      let key = text["key"]!.string!
      let outputs = text["outputs"]?.array ?? [text]
      for output in outputs {
        let args = output["args"]?.array ?? []
        for (lang, name) in [(Lang.zh, "zh"), (.en, "en")] {
          #expect(words(key, args, lang) == output[name]!.string!, "\(section).\(key) \(args) \(name)")
        }
      }
    }
  }

  @Test func texts() { Self.check("texts", Self.text) }

  @Test func operations() {
    Self.check("operations") { key, _, lang in GitOperation(rawValue: key).map { ShipText(lang).operation($0) } }
  }

  @Test(arguments: mainCases("blockerMessage")) func blockerMessage(_ c: VectorCase) {
    let blocker = MergeBlocker(json: c.value["blocker"]!)
    #expect(ShipRules.blockerMessage(blocker, base: "main", lang: .zh) == c.value["zh"]!.string!)
    #expect(ShipRules.blockerMessage(blocker, base: "main", lang: .en) == c.value["en"]!.string!)
  }

  @Test(arguments: mainCases("pushFailure")) func pushFailure(_ c: VectorCase) {
    for (lang, name) in [(Lang.zh, "zh"), (.en, "en")] {
      let result = ShipRules.pushFailure(
        commit: c.value["commit"]!.string!, base: c.value["base"]!.string!, push: c.value["push"]!.string!,
        remote: c.value["remote"]?.string ?? "origin", lang: lang)
      #expect(result.json == c.value[name]!, "\(name)")
    }
  }

  @Test(arguments: mainCases("encodeURIComponent")) func encodeURIComponent(_ c: VectorCase) {
    #expect(c.value["part"]!.string!.jsEncodedURIComponent == c.value["out"]!.string!)
  }
}
